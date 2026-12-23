import Cocoa
import FlutterMacOS

// MARK: - Plugin Entrypoint

final class NativeLiquidGlassPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private var accessibilityObserver: NSObjectProtocol?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    installAccessibilityObserver()
  }

  deinit {
    if let observer = accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      accessibilityObserver = nil
    }
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let viewFactory = NativeLiquidGlassViewFactory(messenger: registrar.messenger)
    registrar.register(viewFactory, withId: "anymex/native_glass_view")

    let containerFactory = NativeLiquidGlassContainerViewFactory(
      messenger: registrar.messenger
    )
    registrar.register(containerFactory, withId: "anymex/native_glass_container")

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass",
      binaryMessenger: registrar.messenger
    )
    let instance = NativeLiquidGlassPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  private func installAccessibilityObserver() {
    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.channel.invokeMethod(
        "accessibilityChanged",
        arguments: Self.currentAccessibilityPayload()
      )
    }
  }

  private static func currentAccessibilityPayload() -> [String: Any] {
    let workspace = NSWorkspace.shared
    return [
      "reduceTransparency": workspace.accessibilityDisplayShouldReduceTransparency,
      "increaseContrast": workspace.accessibilityDisplayShouldIncreaseContrast,
      "reduceMotion": workspace.accessibilityDisplayShouldReduceMotion,
    ]
  }

  private static func parseBuildIdentifier(from versionString: String) -> String {
    guard let start = versionString.range(of: "(Build "),
          let end = versionString.range(of: ")", range: start.upperBound..<versionString.endIndex)
    else {
      return ""
    }
    return String(versionString[start.upperBound..<end.lowerBound])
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
      let processInfo = ProcessInfo.processInfo
      let osVersion = processInfo.operatingSystemVersion
      let hasNativeGlass: Bool
      let hasScrollEdgeEffect: Bool
      let hasMac27Apis: Bool

      if #available(macOS 26.0, *) {
        hasNativeGlass = true
      } else {
        hasNativeGlass = false
      }
      if #available(macOS 26.1, *) {
        hasScrollEdgeEffect = true
      } else {
        hasScrollEdgeEffect = false
      }
      if #available(macOS 27.0, *) {
        hasMac27Apis = true
      } else {
        hasMac27Apis = false
      }

      var payload: [String: Any] = [
        "nativeGlass": hasNativeGlass,
        "interactive": hasMac27Apis,
        "cornerConfiguration": hasMac27Apis,
        "glassContainer": hasNativeGlass,
        "backgroundExtension": hasNativeGlass,
        "scrollEdgeEffect": hasScrollEdgeEffect,
        "platform": "macos",
        "osMajor": osVersion.majorVersion,
        "osMinor": osVersion.minorVersion,
        "osPatch": osVersion.patchVersion,
        "osBuild": Self.parseBuildIdentifier(from: processInfo.operatingSystemVersionString),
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

// MARK: - Shared Corner & Glass Configuration Helpers

private struct GlassShapeSpec: Equatable {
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

  func resolvedUniformRadius(for bounds: NSRect) -> CGFloat {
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

  @available(macOS 27.0, *)
  func makeCornerConfiguration(for bounds: NSRect) -> NSViewCornerConfiguration? {
    if isCapsule {
      return .capsule
    }
    if hasAsymmetricCorners,
       let tl = topLeft,
       let tr = topRight,
       let bl = bottomLeft,
       let br = bottomRight {
      let maxAllowed = min(bounds.width, bounds.height) > 0
        ? min(bounds.width, bounds.height) * 0.5
        : CGFloat.greatestFiniteMagnitude
      return .corners(
        topLeftRadius: .fixed(min(max(tl, 0), maxAllowed)),
        topRightRadius: .fixed(min(max(tr, 0), maxAllowed)),
        bottomLeftRadius: .fixed(min(max(bl, 0), maxAllowed)),
        bottomRightRadius: .fixed(min(max(br, 0), maxAllowed))
      )
    }
    return nil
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
}

private enum GlassAppearanceHelper {
  static func resolveAppearance(from args: [String: Any], fallbackDark: Bool) -> (NSAppearance?, Bool) {
    if let mode = args["appearance"] as? String {
      switch mode {
      case "dark":
        return (NSAppearance(named: .darkAqua), true)
      case "light":
        return (NSAppearance(named: .aqua), false)
      case "system":
        return (nil, fallbackDark)
      default:
        break
      }
    }
    if let dark = args["isDark"] as? Bool {
      return (NSAppearance(named: dark ? .darkAqua : .aqua), dark)
    }
    return (NSAppearance(named: fallbackDark ? .darkAqua : .aqua), fallbackDark)
  }

  static func colorFromARGB(_ argb: UInt64) -> NSColor {
    let a = CGFloat((argb >> 24) & 0xFF) / 255.0
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
  }
}

/// `NSGlassEffectView` subclass adopting macOS 27.0 `NSViewCornerConfiguration`
/// for true capsule and per-corner continuous Liquid Glass shapes while keeping
/// full `hitTest` pass-through to Flutter.
@available(macOS 27.0, *)
private final class ConfigurableGlassEffectView: NSGlassEffectView {
  var customCornerConfiguration: NSViewCornerConfiguration? {
    didSet {
      invalidateCornerConfiguration()
    }
  }

  override var cornerConfiguration: NSViewCornerConfiguration? {
    return customCornerConfiguration ?? super.cornerConfiguration
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

@available(macOS 26.0, *)
private final class PassiveGlassEffectView: NSGlassEffectView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

private final class PassiveFallbackEffectView: NSVisualEffectView {
  let tintLayerView = NSView()

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    blendingMode = .withinWindow
    material = .hudWindow
    state = .active
    wantsLayer = true
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true

    tintLayerView.frame = bounds
    tintLayerView.autoresizingMask = [.width, .height]
    tintLayerView.wantsLayer = true
    tintLayerView.layer?.backgroundColor = NSColor.clear.cgColor
    addSubview(tintLayerView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

// MARK: - Single Native Glass Platform View (`anymex/native_glass_view`)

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
  private var shape = GlassShapeSpec()
  private var styleName: String = "regular"
  private var tintColorValue: NSColor?
  private var isDark: Bool = true
  private var targetAppearance: NSAppearance?
  private var isInteractive: Bool = false
  private var targetOpacity: CGFloat = 1.0

  private var effectHostView: NSView?
  private var accessibilityObserver: NSObjectProtocol?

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
      applyConfig(args, animateDuration: 0)
    }

    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.refreshEffectAppearance()
    }

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "update", let args = call.arguments as? [String: Any] {
        let durationMs = (args["animateDurationMs"] as? NSNumber)?.doubleValue ?? 0
        self.applyConfig(args, animateDuration: durationMs / 1000.0)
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
    if let observer = accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
      accessibilityObserver = nil
    }
  }

  override var isOpaque: Bool {
    return false
  }

  // Always let pointer, hover, drag, and scroll events pass directly to Flutter.
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }

  private func setupEffectView() {
    if #available(macOS 27.0, *) {
      let glassView = ConfigurableGlassEffectView(frame: bounds)
      glassView.autoresizingMask = [.width, .height]
      let content = NSView(frame: glassView.bounds)
      content.autoresizingMask = [.width, .height]
      glassView.contentView = content
      addSubview(glassView)
      self.effectHostView = glassView
    } else if #available(macOS 26.0, *) {
      let glassView = PassiveGlassEffectView(frame: bounds)
      glassView.autoresizingMask = [.width, .height]
      let content = NSView(frame: glassView.bounds)
      content.autoresizingMask = [.width, .height]
      glassView.contentView = content
      addSubview(glassView)
      self.effectHostView = glassView
    } else {
      let visualEffect = PassiveFallbackEffectView(frame: bounds)
      visualEffect.autoresizingMask = [.width, .height]
      addSubview(visualEffect)
      self.effectHostView = visualEffect
    }
  }

  private func applyConfig(_ args: [String: Any], animateDuration: TimeInterval) {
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
        tintColorValue = GlassAppearanceHelper.colorFromARGB(argb.uint64Value)
      } else {
        tintColorValue = nil
      }
    }

    let resolved = GlassAppearanceHelper.resolveAppearance(
      from: args,
      fallbackDark: isDark
    )
    targetAppearance = resolved.0
    isDark = resolved.1

    let effectiveDuration: TimeInterval =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : animateDuration

    let applyBlock = {
      self.refreshEffectAppearance()
      self.updateCornerGeometry()
    }

    if effectiveDuration > 0.001 {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = effectiveDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        context.allowsImplicitAnimation = true
        applyBlock()
      }
    } else {
      applyBlock()
    }
  }

  private func refreshEffectAppearance() {
    self.appearance = targetAppearance
    self.alphaValue = targetOpacity

    if #available(macOS 26.0, *), let glassView = effectHostView as? NSGlassEffectView {
      glassView.appearance = targetAppearance
      glassView.style = (styleName == "clear") ? .clear : .regular
      glassView.tintColor = tintColorValue
      if #available(macOS 27.0, *) {
        glassView.effectIsInteractive = isInteractive
      }
    } else if let visualEffect = effectHostView as? PassiveFallbackEffectView {
      visualEffect.appearance = targetAppearance
      let reduceTransparency =
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      visualEffect.material = reduceTransparency
        ? .windowBackground
        : ((styleName == "clear") ? .popover : .hudWindow)
      visualEffect.tintLayerView.layer?.backgroundColor =
        (tintColorValue ?? NSColor.clear).cgColor
    }
  }

  override func layout() {
    super.layout()
    effectHostView?.frame = bounds
    updateCornerGeometry()
  }

  private func updateCornerGeometry() {
    let clampedUniform = shape.resolvedUniformRadius(for: bounds)

    if #available(macOS 27.0, *),
       let configurable = effectHostView as? ConfigurableGlassEffectView {
      configurable.cornerRadius = clampedUniform
      configurable.customCornerConfiguration =
        shape.makeCornerConfiguration(for: bounds)
    } else if #available(macOS 26.0, *),
              let glassView = effectHostView as? NSGlassEffectView {
      glassView.cornerRadius = clampedUniform
    } else if let visualEffect = effectHostView as? PassiveFallbackEffectView {
      visualEffect.layer?.cornerRadius = clampedUniform
    }
  }
}

// MARK: - Grouped Native Glass Container Platform View (`anymex/native_glass_container`)

final class NativeLiquidGlassContainerViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    return NativeLiquidGlassContainerNSView(
      viewId: viewId,
      arguments: args as? [String: Any],
      messenger: messenger
    )
  }
}

private struct ContainerGlassItemSpec {
  let id: String
  let flutterRect: CGRect
  let shape: GlassShapeSpec
  let styleName: String
  let tintColor: NSColor?
  let isInteractive: Bool
  let opacity: CGFloat

  static func parse(from dict: [String: Any]) -> ContainerGlassItemSpec? {
    guard let id = dict["id"] as? String else { return nil }
    let x = CGFloat((dict["x"] as? NSNumber)?.doubleValue ?? 0)
    let y = CGFloat((dict["y"] as? NSNumber)?.doubleValue ?? 0)
    let w = CGFloat((dict["width"] as? NSNumber)?.doubleValue ?? 0)
    let h = CGFloat((dict["height"] as? NSNumber)?.doubleValue ?? 0)
    var shape = GlassShapeSpec()
    shape.update(from: dict)
    let styleName = (dict["style"] as? String) ?? "regular"
    let tintColor = (dict["tintColor"] as? NSNumber).map {
      GlassAppearanceHelper.colorFromARGB($0.uint64Value)
    }
    let isInteractive = (dict["isInteractive"] as? Bool) ?? false
    let opacity = CGFloat(
      max(0.0, min(1.0, (dict["opacity"] as? NSNumber)?.doubleValue ?? 1.0))
    )
    return ContainerGlassItemSpec(
      id: id,
      flutterRect: CGRect(x: x, y: y, width: max(0, w), height: max(0, h)),
      shape: shape,
      styleName: styleName,
      tintColor: tintColor,
      isInteractive: isInteractive,
      opacity: opacity
    )
  }
}

/// Hosts an official `NSGlassEffectContainerView` (`API_AVAILABLE(macos(26.0))`)
/// managing descendant `NSGlassEffectView` items for GPU batching and
/// proximity-based optical merging/morphing.
final class NativeLiquidGlassContainerNSView: NSView {
  private let channel: FlutterMethodChannel
  private var containerHostView: NSView?
  private var itemsContentView: NSView
  private var itemViews: [String: NSView] = [:]
  private var itemSpecs: [String: ContainerGlassItemSpec] = [:]
  private var orderedIds: [String] = []

  private var spacingValue: CGFloat = 0.0
  private var targetAppearance: NSAppearance?
  private var isDark: Bool = true
  private var containerOpacity: CGFloat = 1.0

  init(viewId: Int64, arguments: [String: Any]?, messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(
      name: "anymex/native_glass_container_\(viewId)",
      binaryMessenger: messenger
    )
    self.itemsContentView = NSView(frame: .zero)
    super.init(frame: .zero)

    wantsLayer = true
    layer?.backgroundColor = NSColor.clear.cgColor
    layer?.masksToBounds = false

    setupContainerView()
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

  override var isOpaque: Bool {
    return false
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }

  private func setupContainerView() {
    itemsContentView.frame = bounds
    itemsContentView.autoresizingMask = [.width, .height]
    itemsContentView.wantsLayer = true
    itemsContentView.layer?.backgroundColor = NSColor.clear.cgColor
    itemsContentView.layer?.masksToBounds = false

    if #available(macOS 26.0, *) {
      let container = NSGlassEffectContainerView(frame: bounds)
      container.autoresizingMask = [.width, .height]
      container.spacing = spacingValue
      container.contentView = itemsContentView
      addSubview(container)
      self.containerHostView = container
    } else {
      addSubview(itemsContentView)
      self.containerHostView = itemsContentView
    }
  }

  private func convertFlutterRectToAppKit(_ rect: CGRect) -> NSRect {
    let hostHeight = bounds.height
    let appKitY = hostHeight - (rect.origin.y + rect.size.height)
    return NSRect(
      x: rect.origin.x,
      y: appKitY,
      width: rect.size.width,
      height: rect.size.height
    )
  }

  private func makeChildGlassView(for spec: ContainerGlassItemSpec, frame: NSRect) -> NSView {
    if #available(macOS 27.0, *) {
      let glassView: NSGlassEffectView
      if spec.shape.hasAsymmetricCorners || spec.shape.isCapsule {
        glassView = ConfigurableGlassEffectView(frame: frame)
      } else {
        glassView = PassiveGlassEffectView(frame: frame)
      }
      let inner = NSView(frame: glassView.bounds)
      inner.autoresizingMask = [.width, .height]
      glassView.contentView = inner
      return glassView
    } else if #available(macOS 26.0, *) {
      let glassView = PassiveGlassEffectView(frame: frame)
      let inner = NSView(frame: glassView.bounds)
      inner.autoresizingMask = [.width, .height]
      glassView.contentView = inner
      return glassView
    } else {
      return PassiveFallbackEffectView(frame: frame)
    }
  }

  private func applySpec(_ spec: ContainerGlassItemSpec, to view: NSView, frame: NSRect) {
    view.frame = frame
    view.alphaValue = spec.opacity
    view.appearance = targetAppearance

    let clampedUniform = spec.shape.resolvedUniformRadius(for: frame)

    if #available(macOS 26.0, *), let glassView = view as? NSGlassEffectView {
      glassView.style = (spec.styleName == "clear") ? .clear : .regular
      glassView.tintColor = spec.tintColor
      glassView.cornerRadius = clampedUniform
      if #available(macOS 27.0, *) {
        glassView.effectIsInteractive = spec.isInteractive
        if let configurable = glassView as? ConfigurableGlassEffectView {
          configurable.customCornerConfiguration =
            spec.shape.makeCornerConfiguration(for: frame)
        }
      }
    } else if let fallback = view as? PassiveFallbackEffectView {
      let reduceTransparency =
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      fallback.material = reduceTransparency
        ? .windowBackground
        : ((spec.styleName == "clear") ? .popover : .hudWindow)
      fallback.layer?.cornerRadius = clampedUniform
      fallback.tintLayerView.layer?.backgroundColor =
        (spec.tintColor ?? NSColor.clear).cgColor
    }
  }

  private func applyUpdate(_ args: [String: Any]) {
    if let spacing = args["spacing"] as? NSNumber {
      spacingValue = max(0, CGFloat(spacing.doubleValue))
      if #available(macOS 26.0, *),
         let container = containerHostView as? NSGlassEffectContainerView {
        container.spacing = spacingValue
      }
    }
    if let opacity = args["opacity"] as? NSNumber {
      containerOpacity = CGFloat(max(0.0, min(1.0, opacity.doubleValue)))
    }

    let resolved = GlassAppearanceHelper.resolveAppearance(
      from: args,
      fallbackDark: isDark
    )
    targetAppearance = resolved.0
    isDark = resolved.1

    self.appearance = targetAppearance
    self.alphaValue = containerOpacity
    containerHostView?.appearance = targetAppearance

    guard let rawItems = args["items"] as? [[String: Any]] else {
      relayoutAllItems()
      return
    }

    let durationMs = (args["animateDurationMs"] as? NSNumber)?.doubleValue ?? 0
    let effectiveDuration: TimeInterval =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      ? 0
      : (durationMs / 1000.0)

    var nextIds: [String] = []
    var nextSpecs: [String: ContainerGlassItemSpec] = [:]
    for raw in rawItems {
      guard let spec = ContainerGlassItemSpec.parse(from: raw) else { continue }
      nextIds.append(spec.id)
      nextSpecs[spec.id] = spec
    }

    let activeIdSet = Set(nextIds)
    for (existingId, existingView) in itemViews where !activeIdSet.contains(existingId) {
      existingView.removeFromSuperview()
      itemViews.removeValue(forKey: existingId)
    }

    orderedIds = nextIds
    itemSpecs = nextSpecs

    let updateItems = {
      for id in self.orderedIds {
        guard let spec = self.itemSpecs[id] else { continue }
        let frame = self.convertFlutterRectToAppKit(spec.flutterRect)
        let view: NSView
        if let existing = self.itemViews[id] {
          view = existing
        } else {
          let created = self.makeChildGlassView(for: spec, frame: frame)
          self.itemsContentView.addSubview(created)
          self.itemViews[id] = created
          view = created
        }
        self.applySpec(spec, to: view, frame: frame)
      }
    }

    if effectiveDuration > 0.001 {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = effectiveDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        context.allowsImplicitAnimation = true
        updateItems()
      }
    } else {
      updateItems()
    }
  }

  private func relayoutAllItems() {
    for id in orderedIds {
      guard let spec = itemSpecs[id], let view = itemViews[id] else { continue }
      let frame = convertFlutterRectToAppKit(spec.flutterRect)
      applySpec(spec, to: view, frame: frame)
    }
  }

  override func layout() {
    super.layout()
    containerHostView?.frame = bounds
    itemsContentView.frame = bounds
    relayoutAllItems()
  }
}
