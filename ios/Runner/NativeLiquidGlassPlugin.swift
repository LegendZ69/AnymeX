import Flutter
import UIKit

// MARK: - Plugin Entrypoint

final class NativeLiquidGlassPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private var accessibilityObservers: [NSObjectProtocol] = []

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    installAccessibilityObservers()
  }

  deinit {
    for observer in accessibilityObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    accessibilityObservers.removeAll()
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let viewFactory = NativeLiquidGlassViewFactory(messenger: registrar.messenger())
    registrar.register(viewFactory, withId: "anymex/native_glass_view")

    let containerFactory = NativeLiquidGlassContainerViewFactory(
      messenger: registrar.messenger()
    )
    registrar.register(containerFactory, withId: "anymex/native_glass_container")

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass",
      binaryMessenger: registrar.messenger()
    )
    let instance = NativeLiquidGlassPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private func installAccessibilityObservers() {
    let names: [Notification.Name] = [
      UIAccessibility.reduceTransparencyStatusDidChangeNotification,
      UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
      UIAccessibility.reduceMotionStatusDidChangeNotification,
    ]
    for name in names {
      let token = NotificationCenter.default.addObserver(
        forName: name,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        guard let self = self else { return }
        self.channel.invokeMethod(
          "accessibilityChanged",
          arguments: Self.currentAccessibilityPayload()
        )
      }
      accessibilityObservers.append(token)
    }
  }

  private static func currentAccessibilityPayload() -> [String: Any] {
    return [
      "reduceTransparency": UIAccessibility.isReduceTransparencyEnabled,
      "increaseContrast": UIAccessibility.isDarkerSystemColorsEnabled,
      "reduceMotion": UIAccessibility.isReduceMotionEnabled,
    ]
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
      var payload: [String: Any] = [
        "nativeGlass": hasNativeGlass,
        "interactive": hasNativeGlass,
        "cornerConfiguration": hasNativeGlass,
        "glassContainer": hasNativeGlass,
        "backgroundExtension": hasNativeGlass,
        "scrollEdgeEffect": hasNativeGlass,
        "platform": "ios",
        "osMajor": osVersion.majorVersion,
        "osMinor": osVersion.minorVersion,
        "osPatch": osVersion.patchVersion,
        "osBuild": "",
      ]
      for (key, value) in Self.currentAccessibilityPayload() {
        payload[key] = value
      }
      result(payload)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

// MARK: - Shared Corner & Color Helpers

private struct UIGlassShapeSpec {
  var uniformRadius: CGFloat = 20
  var topLeft: CGFloat?
  var topRight: CGFloat?
  var bottomLeft: CGFloat?
  var bottomRight: CGFloat?
  var isCapsule: Bool = false

  var hasAsymmetricCorners: Bool {
    guard let tl = topLeft, let tr = topRight, let bl = bottomLeft, let br = bottomRight else {
      return false
    }
    return abs(tl - tr) > 0.25 || abs(tl - bl) > 0.25 || abs(tl - br) > 0.25
  }

  func resolvedUniformRadius(for bounds: CGRect) -> CGFloat {
    let minSide = min(bounds.width, bounds.height)
    let raw: CGFloat
    if isCapsule {
      raw = minSide > 0 ? minSide * 0.5 : uniformRadius
    } else if let tl = topLeft, let tr = topRight, let bl = bottomLeft, let br = bottomRight {
      raw = max(tl, max(tr, max(bl, br)))
    } else {
      raw = uniformRadius
    }
    if minSide > 0 {
      return min(max(raw, 0), minSide * 0.5)
    }
    return max(raw, 0)
  }

  mutating func update(from args: [String: Any]) {
    if let radius = args["cornerRadius"] as? NSNumber {
      uniformRadius = CGFloat(radius.doubleValue)
    }
    if let capsule = args["isCapsule"] as? Bool {
      isCapsule = capsule
    }
    if args.keys.contains("topLeft") {
      topLeft = (args["topLeft"] as? NSNumber).map { CGFloat($0.doubleValue) }
    }
    if args.keys.contains("topRight") {
      topRight = (args["topRight"] as? NSNumber).map { CGFloat($0.doubleValue) }
    }
    if args.keys.contains("bottomLeft") {
      bottomLeft = (args["bottomLeft"] as? NSNumber).map { CGFloat($0.doubleValue) }
    }
    if args.keys.contains("bottomRight") {
      bottomRight = (args["bottomRight"] as? NSNumber).map { CGFloat($0.doubleValue) }
    }
  }

  func applyCorners(to effectView: UIVisualEffectView) {
    let bounds = effectView.bounds
    let clamped = resolvedUniformRadius(for: bounds)

    if #available(iOS 26.0, *) {
      if isCapsule {
        effectView.cornerConfiguration = .capsule()
      } else if hasAsymmetricCorners,
                let tl = topLeft,
                let tr = topRight,
                let bl = bottomLeft,
                let br = bottomRight {
        let maxAllowed = min(bounds.width, bounds.height) > 0
          ? min(bounds.width, bounds.height) * 0.5
          : CGFloat.greatestFiniteMagnitude
        effectView.cornerConfiguration = .corners(
          topLeftRadius: .fixed(min(max(tl, 0), maxAllowed)),
          topRightRadius: .fixed(min(max(tr, 0), maxAllowed)),
          bottomLeftRadius: .fixed(min(max(bl, 0), maxAllowed)),
          bottomRightRadius: .fixed(min(max(br, 0), maxAllowed))
        )
      } else {
        effectView.cornerConfiguration = .uniformCorners(radius: .fixed(clamped))
      }
    } else {
      if #available(iOS 13.0, *) {
        effectView.layer.cornerCurve = .continuous
      }
      effectView.layer.cornerRadius = clamped
      effectView.clipsToBounds = true
    }
  }
}

private enum UIGlassHelper {
  static func resolveInterfaceStyle(from args: [String: Any], fallbackDark: Bool) -> (UIUserInterfaceStyle, Bool) {
    if let mode = args["appearance"] as? String {
      switch mode {
      case "dark":
        return (.dark, true)
      case "light":
        return (.light, false)
      case "system":
        return (.unspecified, fallbackDark)
      default:
        break
      }
    }
    if let dark = args["isDark"] as? Bool {
      return (dark ? .dark : .light, dark)
    }
    return (fallbackDark ? .dark : .light, fallbackDark)
  }

  static func colorFromARGB(_ argb: UInt64) -> UIColor {
    let a = CGFloat((argb >> 24) & 0xFF) / 255.0
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    return UIColor(red: r, green: g, blue: b, alpha: a)
  }
}

// MARK: - Single Native Glass Platform View (`anymex/native_glass_view`)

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
  private var shape = UIGlassShapeSpec()
  private var styleName: String = "regular"
  private var tintColorValue: UIColor?
  private var isDark: Bool = true
  private var interfaceStyle: UIUserInterfaceStyle = .unspecified
  private var isInteractive: Bool = false
  private var targetOpacity: CGFloat = 1.0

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
    addSubview(effectView)

    if let args = arguments {
      applyConfig(args)
    } else {
      applyEffect()
      shape.applyCorners(to: effectView)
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
    shape.update(from: args)

    if let style = args["style"] as? String {
      styleName = style
    }
    if let interactive = args["isInteractive"] as? Bool {
      isInteractive = interactive
    }
    if let opacity = args["opacity"] as? NSNumber {
      targetOpacity = CGFloat(max(0.0, min(1.0, opacity.doubleValue)))
    }
    if args.keys.contains("tintColor") {
      if let argb = args["tintColor"] as? NSNumber {
        tintColorValue = UIGlassHelper.colorFromARGB(argb.uint64Value)
      } else {
        tintColorValue = nil
      }
    }

    let resolved = UIGlassHelper.resolveInterfaceStyle(
      from: args,
      fallbackDark: isDark
    )
    interfaceStyle = resolved.0
    isDark = resolved.1

    let durationMs = (args["animateDurationMs"] as? NSNumber)?.doubleValue ?? 0
    let duration = UIAccessibility.isReduceMotionEnabled ? 0 : (durationMs / 1000.0)

    let work = {
      self.applyEffect()
      self.shape.applyCorners(to: self.effectView)
    }

    if duration > 0.001 {
      UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
        work()
      }
    } else {
      work()
    }
  }

  private func applyEffect() {
    if #available(iOS 13.0, *) {
      effectView.overrideUserInterfaceStyle = interfaceStyle
    }
    effectView.alpha = targetOpacity

    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: (styleName == "clear") ? .clear : .regular)
      glass.isInteractive = isInteractive
      glass.tintColor = tintColorValue
      effectView.effect = glass
      effectView.contentView.backgroundColor = .clear
    } else if #available(iOS 13.0, *) {
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemUltraThinMaterialDark
        : .systemUltraThinMaterialLight
      effectView.effect = UIBlurEffect(style: blurStyle)
      effectView.contentView.backgroundColor = tintColorValue ?? .clear
    } else {
      effectView.effect = UIBlurEffect(style: isDark ? .dark : .light)
      effectView.contentView.backgroundColor = tintColorValue ?? .clear
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    effectView.frame = bounds
    shape.applyCorners(to: effectView)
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

// MARK: - Grouped Native Glass Container (`anymex/native_glass_container`)

final class NativeLiquidGlassContainerViewFactory: NSObject, FlutterPlatformViewFactory {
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
    return NativeLiquidGlassContainerPlatformView(
      frame: frame,
      viewId: viewId,
      arguments: args as? [String: Any],
      messenger: messenger
    )
  }
}

private struct UIContainerGlassItemSpec {
  let id: String
  let frame: CGRect
  let shape: UIGlassShapeSpec
  let styleName: String
  let tintColor: UIColor?
  let isInteractive: Bool
  let opacity: CGFloat

  static func parse(from dict: [String: Any]) -> UIContainerGlassItemSpec? {
    guard let id = dict["id"] as? String else { return nil }
    let x = CGFloat((dict["x"] as? NSNumber)?.doubleValue ?? 0)
    let y = CGFloat((dict["y"] as? NSNumber)?.doubleValue ?? 0)
    let w = CGFloat((dict["width"] as? NSNumber)?.doubleValue ?? 0)
    let h = CGFloat((dict["height"] as? NSNumber)?.doubleValue ?? 0)
    var shape = UIGlassShapeSpec()
    shape.update(from: dict)
    let styleName = (dict["style"] as? String) ?? "regular"
    let tintColor = (dict["tintColor"] as? NSNumber).map {
      UIGlassHelper.colorFromARGB($0.uint64Value)
    }
    let isInteractive = (dict["isInteractive"] as? Bool) ?? false
    let opacity = CGFloat(
      max(0.0, min(1.0, (dict["opacity"] as? NSNumber)?.doubleValue ?? 1.0))
    )
    return UIContainerGlassItemSpec(
      id: id,
      frame: CGRect(x: x, y: y, width: max(0, w), height: max(0, h)),
      shape: shape,
      styleName: styleName,
      tintColor: tintColor,
      isInteractive: isInteractive,
      opacity: opacity
    )
  }
}

final class NativeLiquidGlassContainerUIView: UIView {
  private let channel: FlutterMethodChannel
  private let containerEffectView: UIVisualEffectView
  private var itemViews: [String: UIVisualEffectView] = [:]
  private var spacingValue: CGFloat = 0.0
  private var interfaceStyle: UIUserInterfaceStyle = .unspecified
  private var isDark: Bool = true
  private var containerOpacity: CGFloat = 1.0

  init(
    frame: CGRect,
    viewId: Int64,
    arguments: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.channel = FlutterMethodChannel(
      name: "anymex/native_glass_container_\(viewId)",
      binaryMessenger: messenger
    )
    if #available(iOS 26.0, *) {
      let containerEffect = UIGlassContainerEffect()
      containerEffect.spacing = 0.0
      self.containerEffectView = UIVisualEffectView(effect: containerEffect)
    } else {
      self.containerEffectView = UIVisualEffectView(effect: nil)
    }
    super.init(frame: frame)

    backgroundColor = .clear
    isOpaque = false
    isUserInteractionEnabled = false

    containerEffectView.frame = bounds
    containerEffectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    containerEffectView.isUserInteractionEnabled = false
    addSubview(containerEffectView)

    if let args = arguments {
      applyUpdate(args)
    }

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if (call.method == "update" || call.method == "syncItems"),
         let args = call.arguments as? [String: Any] {
        self.applyUpdate(args)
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

  private func applySpec(_ spec: UIContainerGlassItemSpec, to effectView: UIVisualEffectView) {
    effectView.frame = spec.frame
    effectView.alpha = spec.opacity
    if #available(iOS 13.0, *) {
      effectView.overrideUserInterfaceStyle = interfaceStyle
    }

    if #available(iOS 26.0, *) {
      let glass = UIGlassEffect(style: (spec.styleName == "clear") ? .clear : .regular)
      glass.isInteractive = spec.isInteractive
      glass.tintColor = spec.tintColor
      effectView.effect = glass
      effectView.contentView.backgroundColor = .clear
    } else if #available(iOS 13.0, *) {
      let blurStyle: UIBlurEffect.Style = isDark
        ? .systemUltraThinMaterialDark
        : .systemUltraThinMaterialLight
      effectView.effect = UIBlurEffect(style: blurStyle)
      effectView.contentView.backgroundColor = spec.tintColor ?? .clear
    } else {
      effectView.effect = UIBlurEffect(style: isDark ? .dark : .light)
      effectView.contentView.backgroundColor = spec.tintColor ?? .clear
    }
    spec.shape.applyCorners(to: effectView)
  }

  private func applyUpdate(_ args: [String: Any]) {
    if let spacing = args["spacing"] as? NSNumber {
      spacingValue = max(0, CGFloat(spacing.doubleValue))
      if #available(iOS 26.0, *) {
        let containerEffect = UIGlassContainerEffect()
        containerEffect.spacing = spacingValue
        containerEffectView.effect = containerEffect
      }
    }
    if let opacity = args["opacity"] as? NSNumber {
      containerOpacity = CGFloat(max(0.0, min(1.0, opacity.doubleValue)))
    }

    let resolved = UIGlassHelper.resolveInterfaceStyle(
      from: args,
      fallbackDark: isDark
    )
    interfaceStyle = resolved.0
    isDark = resolved.1

    if #available(iOS 13.0, *) {
      containerEffectView.overrideUserInterfaceStyle = interfaceStyle
    }
    containerEffectView.alpha = containerOpacity

    guard let rawItems = args["items"] as? [[String: Any]] else {
      return
    }

    let durationMs = (args["animateDurationMs"] as? NSNumber)?.doubleValue ?? 0
    let duration = UIAccessibility.isReduceMotionEnabled ? 0 : (durationMs / 1000.0)

    var specs: [UIContainerGlassItemSpec] = []
    for raw in rawItems {
      if let parsed = UIContainerGlassItemSpec.parse(from: raw) {
        specs.append(parsed)
      }
    }

    let activeIds = Set(specs.map { $0.id })
    for (id, view) in itemViews where !activeIds.contains(id) {
      view.removeFromSuperview()
      itemViews.removeValue(forKey: id)
    }

    let work = {
      for spec in specs {
        let view: UIVisualEffectView
        if let existing = self.itemViews[spec.id] {
          view = existing
        } else {
          let created = UIVisualEffectView(effect: nil)
          created.isUserInteractionEnabled = false
          self.containerEffectView.contentView.addSubview(created)
          self.itemViews[spec.id] = created
          view = created
        }
        self.applySpec(spec, to: view)
      }
    }

    if duration > 0.001 {
      UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
        work()
      }
    } else {
      work()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    containerEffectView.frame = bounds
  }
}

final class NativeLiquidGlassContainerPlatformView: NSObject, FlutterPlatformView {
  private let containerView: NativeLiquidGlassContainerUIView

  init(
    frame: CGRect,
    viewId: Int64,
    arguments: [String: Any]?,
    messenger: FlutterBinaryMessenger
  ) {
    self.containerView = NativeLiquidGlassContainerUIView(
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
