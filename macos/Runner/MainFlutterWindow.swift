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

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?
  private var popupDismissChannel: FlutterMethodChannel?
  private weak var flutterViewController: FlutterViewController?
  private var backdropView: PassiveVisualEffectView?
  private var mouseDownMonitor: Any?
  private var hasOpenDismissiblePopup: Bool = false

  deinit {
    if let monitor = mouseDownMonitor {
      NSEvent.removeMonitor(monitor)
      mouseDownMonitor = nil
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = .clear
    self.flutterViewController = flutterViewController

    let windowFrame = self.frame
    self.isOpaque = false
    self.backgroundColor = .clear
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
    installOutsideClickMonitor()

    super.awakeFromNib()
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
    let showVibrancy = enabled && !isOled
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
      self.backgroundColor = .black
    } else if showVibrancy {
      flutterViewController?.backgroundColor = .clear
      self.isOpaque = false
      self.backgroundColor = .clear
    } else {
      flutterViewController?.backgroundColor = .clear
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
}
