import AVFoundation
import Cocoa
import FlutterMacOS
import WebKit

/// Non-interactive behind-window vibrancy backdrop placed below `FlutterView`
/// inside `FlutterViewController.view`.
///
/// Returning `nil` from `hitTest(_:)` ensures AppKit never targets this view
/// directly and never diverts `NSView.mouseDown:` / `mouseUp:` / `scrollWheel:`
/// sibling fallthrough away from `FlutterViewController`.
private final class PassiveVisualEffectView: NSVisualEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }

  override var mouseDownCanMoveWindow: Bool {
    return false
  }
}

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  private var windowChannel: FlutterMethodChannel?
  private var windowControlsChannel: FlutterMethodChannel?
  private var popupDismissChannel: FlutterMethodChannel?
  private var displayHdrChannel: FlutterMethodChannel?
  private var imageSearchPlugin: NativeImageSearchPlugin?
  private weak var flutterViewController: FlutterViewController?
  private var backdropView: PassiveVisualEffectView?
  private var mouseDownMonitor: Any?
  private var accessibilityObserver: NSObjectProtocol?
  private var screenParametersObserver: NSObjectProtocol?
  private var fullScreenEnterObserver: NSObjectProtocol?
  private var fullScreenExitObserver: NSObjectProtocol?
  private var hasOpenDismissiblePopup: Bool = false
  private var windowControlsVisible: Bool = true

  // Cached last requested configuration so live Accessibility changes
  // (e.g. Reduce Transparency toggled in System Settings) re-apply cleanly.
  private var lastVibrancyEnabled: Bool = true
  private var lastIsOled: Bool = false
  private var lastAppearanceMode: String = "system"
  private var lastMaterialName: String = "underWindowBackground"

  deinit {
    if let monitor = mouseDownMonitor {
      NSEvent.removeMonitor(monitor)
      mouseDownMonitor = nil
    }
    if let observer = accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      accessibilityObserver = nil
    }
    if let observer = screenParametersObserver {
      NotificationCenter.default.removeObserver(observer)
      screenParametersObserver = nil
    }
    if let observer = fullScreenEnterObserver {
      NotificationCenter.default.removeObserver(observer)
      fullScreenEnterObserver = nil
    }
    if let observer = fullScreenExitObserver {
      NotificationCenter.default.removeObserver(observer)
      fullScreenExitObserver = nil
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = .clear
    self.flutterViewController = flutterViewController

    let windowFrame = self.frame
    // Configure native edge-to-edge transparent titlebar up-front so macOS 26/27
    // Liquid Glass launches seamlessly without an initial opaque titlebar flash.
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.isOpaque = false
    self.backgroundColor = .clear
    self.hasShadow = true

    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    installBackdropView(in: flutterViewController.view)

    RegisterGeneratedPlugins(registry: flutterViewController)
    NativeLiquidGlassPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeLiquidGlassPlugin")
    )
    NativeBrowserPrivacyPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeBrowserPrivacyPlugin"),
      pluginRegistry: flutterViewController
    )
    NativeHeadlessWebViewPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeHeadlessWebViewPlugin")
    )
    self.imageSearchPlugin = NativeImageSearchPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeImageSearchPlugin"),
      window: self
    )
    NativeNetworkMonitorPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeNetworkMonitorPlugin")
    )

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass_window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      if call.method == "configure", let args = call.arguments as? [String: Any] {
        let enabled = args["enabled"] as? Bool ?? true
        let isOled = args["isOled"] as? Bool ?? false
        let appearanceMode = args["appearance"] as? String ?? "system"
        let material = args["material"] as? String ?? "underWindowBackground"
        DispatchQueue.main.async {
          self.configureLiquidGlass(
            enabled: enabled,
            isOled: isOled,
            appearanceMode: appearanceMode,
            materialName: material
          )
          result(true)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowChannel = channel

    let dismissChannel = FlutterMethodChannel(
      name: "anymex/popup_dismiss",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    dismissChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      if call.method == "setHasOpenPopup" {
        let args = call.arguments as? [String: Any] ?? [:]
        let open = args["open"] as? Bool ?? false
        DispatchQueue.main.async {
          self.hasOpenDismissiblePopup = open
          result(true)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.popupDismissChannel = dismissChannel

    let hdrChannel = FlutterMethodChannel(
      name: "anymex/display_hdr",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    hdrChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "getCapabilities" {
        DispatchQueue.main.async {
          result(self.currentDisplayHdrPayload())
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.displayHdrChannel = hdrChannel

    let controlsChannel = FlutterMethodChannel(
      name: "anymex/window_controls",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    controlsChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      if call.method == "setVisible" {
        let args = call.arguments as? [String: Any] ?? [:]
        let visible = args["visible"] as? Bool ?? true
        DispatchQueue.main.async {
          self.setWindowControlsVisible(visible)
          result(true)
        }
      } else if call.method == "isFullScreen" {
        DispatchQueue.main.async {
          result(self.styleMask.contains(.fullScreen))
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowControlsChannel = controlsChannel

    installOutsideClickMonitor()
    installAccessibilityObserver()
    installScreenParametersObserver()
    installFullScreenObservers()

    // Apply initial window state respecting current Accessibility settings.
    configureLiquidGlass(
      enabled: lastVibrancyEnabled,
      isOled: lastIsOled,
      appearanceMode: lastAppearanceMode,
      materialName: lastMaterialName
    )

    super.awakeFromNib()
  }

  private func installAccessibilityObserver() {
    if let existing = accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(existing)
    }
    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.configureLiquidGlass(
        enabled: self.lastVibrancyEnabled,
        isOled: self.lastIsOled,
        appearanceMode: self.lastAppearanceMode,
        materialName: self.lastMaterialName
      )
    }
  }

  private func installScreenParametersObserver() {
    if let existing = screenParametersObserver {
      NotificationCenter.default.removeObserver(existing)
    }
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.displayHdrChannel?.invokeMethod(
        "onCapabilitiesChanged",
        arguments: self.currentDisplayHdrPayload()
      )
    }
  }

  private func installFullScreenObservers() {
    if let existing = fullScreenEnterObserver {
      NotificationCenter.default.removeObserver(existing)
    }
    if let existing = fullScreenExitObserver {
      NotificationCenter.default.removeObserver(existing)
    }
    fullScreenEnterObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didEnterFullScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.applyWindowControlsVisibility()
      self.windowControlsChannel?.invokeMethod(
        "onFullScreenChanged",
        arguments: ["isFullScreen": true]
      )
    }
    fullScreenExitObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didExitFullScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.applyWindowControlsVisibility()
      self.windowControlsChannel?.invokeMethod(
        "onFullScreenChanged",
        arguments: ["isFullScreen": false]
      )
    }
  }

  private func setWindowControlsVisible(_ visible: Bool) {
    windowControlsVisible = visible
    applyWindowControlsVisibility()
  }

  private func applyWindowControlsVisibility() {
    // In macOS native fullscreen, AppKit manages the auto-hiding menu bar and
    // traffic light controls itself.
    let hide = !windowControlsVisible && !self.styleMask.contains(.fullScreen)
    for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
      self.standardWindowButton(kind)?.isHidden = hide
    }
  }

  private func currentDisplayHdrPayload() -> [String: Any] {
    let activeScreen = self.screen ?? NSScreen.main
    let maxHeadroom = Double(
      activeScreen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0
    )
    let currentHeadroom = Double(
      activeScreen?.maximumExtendedDynamicRangeColorComponentValue ?? 1.0
    )
    // NSDisplayGamutP3 has rawValue 2 across macOS 10.12..27 SDKs (avoiding enum case rename across Xcode versions).
    let wideGamut = NSDisplayGamut(rawValue: 2).map { activeScreen?.canRepresent($0) ?? false } ?? false
    let hdrSupported = maxHeadroom > 1.01
    let dolbyVisionSupported = hdrSupported && AVPlayer.eligibleForHDRPlayback
    return [
      "hdrSupported": hdrSupported,
      "dolbyVisionSupported": dolbyVisionSupported,
      "wideGamutSupported": wideGamut,
      "currentEdrHeadroom": currentHeadroom,
      "maxPotentialEdrHeadroom": maxHeadroom,
    ]
  }

  private func isInsideWKWebView(_ view: NSView?) -> Bool {
    var cursor = view
    while let current = cursor {
      if current is WKWebView {
        return true
      }
      cursor = current.superview
    }
    return false
  }

  private func installOutsideClickMonitor() {
    if let existing = mouseDownMonitor {
      NSEvent.removeMonitor(existing)
    }
    mouseDownMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    ) { [weak self] event in
      guard let self = self, self.hasOpenDismissiblePopup else {
        return event
      }
      guard event.window === self else {
        return event
      }
      guard let contentView = self.contentView else {
        return event
      }

      let locationInSuperview =
        contentView.superview?.convert(event.locationInWindow, from: nil)
        ?? event.locationInWindow
      let hitView = contentView.hitTest(locationInSuperview)

      // 1) Clicks that hit a native WKWebView (AppKitView) bypass Flutter's
      //    transparent ModalBarrier. Dismiss all open Flutter menus/popups
      //    and consume the click so it does not trigger webpage links underneath.
      if self.isInsideWKWebView(hitView) {
        self.popupDismissChannel?.invokeMethod("dismissAll", arguments: nil)
        return nil
      }

      // 2) Clicks in the native window frame outside contentView (e.g. macOS
      //    titlebar / chrome) never reach Flutter. Dismiss popups while letting
      //    AppKit still handle the window button / drag.
      if hitView == nil {
        self.popupDismissChannel?.invokeMethod("dismissAll", arguments: nil)
        return event
      }

      return event
    }
  }

  private func installBackdropView(in contentView: NSView) {
    let backdrop = PassiveVisualEffectView(frame: contentView.bounds)
    backdrop.autoresizingMask = [.width, .height]
    backdrop.blendingMode = .behindWindow
    backdrop.material = .underWindowBackground
    backdrop.state = .active

    if let firstSubview = contentView.subviews.first {
      contentView.addSubview(backdrop, positioned: .below, relativeTo: firstSubview)
    } else {
      contentView.addSubview(backdrop)
    }
    self.backdropView = backdrop
  }

  private func configureLiquidGlass(
    enabled: Bool,
    isOled: Bool,
    appearanceMode: String,
    materialName: String
  ) {
    lastVibrancyEnabled = enabled
    lastIsOled = isOled
    lastAppearanceMode = appearanceMode
    lastMaterialName = materialName

    // Honor Apple HIG Accessibility: Reduce Transparency disables behind-window
    // desktop translucency and falls back to an opaque window background.
    let reduceTransparency =
      NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let showVibrancy = enabled && !isOled && !reduceTransparency

    if let backdrop = backdropView {
      backdrop.isHidden = !showVibrancy
      backdrop.state = showVibrancy ? .active : .inactive

      switch materialName {
      case "hudWindow":
        backdrop.material = .hudWindow
      case "sidebar":
        backdrop.material = .sidebar
      case "popover":
        backdrop.material = .popover
      case "headerView":
        backdrop.material = .headerView
      default:
        backdrop.material = .underWindowBackground
      }
    }

    if isOled {
      flutterViewController?.backgroundColor = .black
      self.isOpaque = true
      self.backgroundColor = .black
    } else if showVibrancy {
      flutterViewController?.backgroundColor = .clear
      self.isOpaque = false
      self.backgroundColor = .clear
    } else {
      flutterViewController?.backgroundColor = .clear
      self.isOpaque = true
      self.backgroundColor = .windowBackgroundColor
    }

    let appearance: NSAppearance?
    switch appearanceMode {
    case "dark":
      appearance = NSAppearance(named: .darkAqua)
    case "light":
      appearance = NSAppearance(named: .aqua)
    default:
      appearance = nil
    }
    backdropView?.appearance = appearance
    self.appearance = appearance
  }

  // MARK: - NSDraggingDestination

  private func isDraggingOverWKWebView(_ sender: NSDraggingInfo) -> Bool {
    guard let contentView = self.contentView else { return false }
    let locInSuperview =
      contentView.superview?.convert(sender.draggingLocation, from: nil)
      ?? sender.draggingLocation
    return isInsideWKWebView(contentView.hitTest(locInSuperview))
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    if isDraggingOverWKWebView(sender) { return [] }
    return imageSearchPlugin?.draggingEntered(sender, in: self) ?? []
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    if isDraggingOverWKWebView(sender) {
      imageSearchPlugin?.draggingExited(sender)
      return []
    }
    return imageSearchPlugin?.draggingUpdated(sender, in: self) ?? []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    imageSearchPlugin?.draggingExited(sender)
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    imageSearchPlugin?.draggingEnded(sender)
  }

  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    if isDraggingOverWKWebView(sender) { return false }
    return imageSearchPlugin?.prepareForDragOperation(sender) ?? false
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    if isDraggingOverWKWebView(sender) { return false }
    return imageSearchPlugin?.performDragOperation(sender) ?? false
  }

  func concludeDragOperation(_ sender: NSDraggingInfo?) {
    imageSearchPlugin?.concludeDragOperation(sender)
  }
}
