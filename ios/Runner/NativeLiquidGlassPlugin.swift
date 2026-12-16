import Flutter
import UIKit

final class NativeLiquidGlassPlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let factory = NativeLiquidGlassViewFactory(messenger: registrar.messenger())
    registrar.register(factory, withId: "anymex/native_glass_view")

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass",
      binaryMessenger: registrar.messenger()
    )
    let instance = NativeLiquidGlassPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      if #available(iOS 26.0, *) {
        result(true)
      } else {
        result(false)
      }
    case "capabilities":
      let osVersion = ProcessInfo.processInfo.operatingSystemVersion
      let hasNativeGlass: Bool
      if #available(iOS 26.0, *) {
        hasNativeGlass = true
      } else {
        hasNativeGlass = false
      }
      result([
        "nativeGlass": hasNativeGlass,
        "interactive": hasNativeGlass,
        "platform": "ios",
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

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return NativeLiquidGlassPlatformView(
      frame: frame,
      viewId: viewId,
      arguments: args as? [String: Any],
      messenger: messenger
    )
  }
}

final class NativeLiquidGlassUIView: UIView {
  private let channel: FlutterMethodChannel
  private let effectView: UIVisualEffectView
  private var requestedCornerRadius: CGFloat = 20
  private var styleName: String = "regular"
  private var tintColorValue: UIColor?
  private var isDark: Bool = true
  private var isInteractive: Bool = false

  init(
    frame: CGRect,
    viewId: Int64,
    arguments: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.channel = FlutterMethodChannel(
      name: "anymex/native_glass_view_\(viewId)",
      binaryMessenger: messenger
    )
    self.effectView = UIVisualEffectView(effect: nil)
    super.init(frame: frame)

    backgroundColor = .clear
    isOpaque = false
    isUserInteractionEnabled = false

    effectView.frame = bounds
    effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    effectView.isUserInteractionEnabled = false
    effectView.clipsToBounds = true
    effectView.layer.cornerCurve = .continuous
    addSubview(effectView)

    if let args = arguments {
      applyConfig(args)
    } else {
      applyEffect()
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

    applyEffect()
    updateCornerRadius()
  }

  private func applyEffect() {
    effectView.overrideUserInterfaceStyle = isDark ? .dark : .light

    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: (styleName == "clear") ? .clear : .regular)
      glass.isInteractive = isInteractive
      glass.tintColor = tintColorValue
      effectView.effect = glass
      effectView.contentView.backgroundColor = .clear
    } else {
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemUltraThinMaterialDark
        : .systemUltraThinMaterialLight
      effectView.effect = UIBlurEffect(style: blurStyle)
      effectView.contentView.backgroundColor = tintColorValue ?? .clear
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    effectView.frame = bounds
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
    effectView.layer.cornerRadius = clampedRadius
  }

  private static func colorFromARGB(_ argb: UInt64) -> UIColor {
    let a = CGFloat((argb >> 24) & 0xFF) / 255.0
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    return UIColor(red: r, green: g, blue: b, alpha: a)
  }
}

final class NativeLiquidGlassPlatformView: NSObject, FlutterPlatformView {
  private let containerView: NativeLiquidGlassUIView

  init(
    frame: CGRect,
    viewId: Int64,
    arguments: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.containerView = NativeLiquidGlassUIView(
      frame: frame,
      viewId: viewId,
      arguments: arguments,
      messenger: messenger
    )
    super.init()
  }

  func view() -> UIView {
    return containerView
  }
}
