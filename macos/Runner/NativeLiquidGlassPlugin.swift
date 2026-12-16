import Cocoa
import FlutterMacOS

final class NativeLiquidGlassPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let factory = NativeLiquidGlassViewFactory(messenger: registrar.messenger)
    registrar.register(factory, withId: "anymex/native_glass_view")

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass",
      binaryMessenger: registrar.messenger
    )
    let instance = NativeLiquidGlassPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      if #available(macOS 26.0, *) {
        result(true)
      } else {
        result(false)
      }
    case "capabilities":
      let osVersion = ProcessInfo.processInfo.operatingSystemVersion
      let hasNativeGlass: Bool
      let hasInteractiveGlass: Bool
      if #available(macOS 26.0, *) {
        hasNativeGlass = true
      } else {
        hasNativeGlass = false
      }
      if #available(macOS 27.0, *) {
        hasInteractiveGlass = true
      } else {
        hasInteractiveGlass = false
      }
      result([
        "nativeGlass": hasNativeGlass,
        "interactive": hasInteractiveGlass,
        "platform": "macos",
        "osMajor": osVersion.majorVersion,
        "osMinor": osVersion.minorVersion,
      ])
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

final class NativeLiquidGlassViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    return NativeLiquidGlassNSView(
      viewId: viewId,
      arguments: args as? [String: Any],
      messenger: messenger
    )
  }
}

final class NativeLiquidGlassNSView: NSView {
  private let channel: FlutterMethodChannel
  private var requestedCornerRadius: CGFloat = 20
  private var styleName: String = "regular"
  private var tintColorValue: NSColor?
  private var isDark: Bool = true
  private var isInteractive: Bool = false

  private var effectHostView: NSView?
  private var fallbackTintView: NSView?

  init(viewId: Int64, arguments: [String: Any]?, messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(
      name: "anymex/native_glass_view_\(viewId)",
      binaryMessenger: messenger
    )
    super.init(frame: .zero)

    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    layer?.masksToBounds = false

    setupEffectView()
    if let args = arguments {
      applyConfig(args)
    }

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let args = call.arguments as? [String: Any] {
        self.applyConfig(args)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    channel.setMethodCallHandler(nil)
  }

  override var isOpaque: Bool {
    return false
  }

  // Always let pointer, hover, drag, and scroll events pass directly to Flutter.
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }

  private func setupEffectView() {
    if #available(macOS 26.0, *) {
      let glassView = NSGlassEffectView(frame: bounds)
      glassView.autoresizingMask = [.width, .height]
      let content = NSView(frame: glassView.bounds)
      content.autoresizingMask = [.width, .height]
      glassView.contentView = content
      addSubview(glassView)
      self.effectHostView = glassView
    } else {
      let visualEffect = NSVisualEffectView(frame: bounds)
      visualEffect.autoresizingMask = [.width, .height]
      visualEffect.blendingMode = .withinWindow
      visualEffect.material = .hudWindow
      visualEffect.state = .active
      visualEffect.wantsLayer = true
      visualEffect.layer?.cornerCurve = .continuous
      visualEffect.layer?.masksToBounds = true

      let tint = NSView(frame: visualEffect.bounds)
      tint.autoresizingMask = [.width, .height]
      tint.wantsLayer = true
      tint.layer?.backgroundColor = NSColor.clear.cgColor
      visualEffect.addSubview(tint)

      addSubview(visualEffect)
      self.effectHostView = visualEffect
      self.fallbackTintView = tint
    }
  }

  private func applyConfig(_ args: [String: Any]) {
    if let radius = args["cornerRadius"] as? NSNumber {
      requestedCornerRadius = CGFloat(radius.doubleValue)
    }
    if let style = args["style"] as? String {
      styleName = style
    }
    if let dark = args["isDark"] as? Bool {
      isDark = dark
    }
    if let interactive = args["isInteractive"] as? Bool {
      isInteractive = interactive
    }
    if args.keys.contains("tintColor") {
      if let argb = args["tintColor"] as? NSNumber {
        tintColorValue = Self.colorFromARGB(argb.uint64Value)
      } else {
        tintColorValue = nil
      }
    }

    let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    self.appearance = targetAppearance

    if #available(macOS 26.0, *), let glassView = effectHostView as? NSGlassEffectView {
      glassView.appearance = targetAppearance
      glassView.style = (styleName == "clear") ? .clear : .regular
      glassView.tintColor = tintColorValue
      if #available(macOS 27.0, *) {
        glassView.effectIsInteractive = isInteractive
      }
    } else if let visualEffect = effectHostView as? NSVisualEffectView {
      visualEffect.appearance = targetAppearance
      visualEffect.material = (styleName == "clear") ? .popover : .hudWindow
      fallbackTintView?.layer?.backgroundColor =
        (tintColorValue ?? NSColor.clear).cgColor
    }

    updateCornerRadius()
  }

  override func layout() {
    super.layout()
    effectHostView?.frame = bounds
    updateCornerRadius()
  }

  private func updateCornerRadius() {
    let minSide = min(bounds.width, bounds.height)
    let clampedRadius: CGFloat
    if minSide > 0 {
      clampedRadius = min(max(requestedCornerRadius, 0), minSide * 0.5)
    } else {
      clampedRadius = max(requestedCornerRadius, 0)
    }

    if #available(macOS 26.0, *), let glassView = effectHostView as? NSGlassEffectView {
      glassView.cornerRadius = clampedRadius
    } else if let visualEffect = effectHostView as? NSVisualEffectView {
      visualEffect.layer?.cornerRadius = clampedRadius
    }
  }

  private static func colorFromARGB(_ argb: UInt64) -> NSColor {
    let a = CGFloat((argb >> 24) & 0xFF) / 255.0
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
  }
}
