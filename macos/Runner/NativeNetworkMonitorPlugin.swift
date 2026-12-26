import Cocoa
import FlutterMacOS
import Network

/// Monitors macOS network path transitions (Wi-Fi switch, VPN connect/disconnect,
/// gateway/IPv4/IPv6 changes), system sleep/wake, and application termination so
/// Flutter and the desktop JVM sidecar can evict stale connection pools, re-sync
/// cookies, and flush persisted state cleanly.
final class NativeNetworkMonitorPlugin: NSObject, FlutterPlugin {
  private static var sharedInstance: NativeNetworkMonitorPlugin?
  private var channel: FlutterMethodChannel?
  private let monitorQueue = DispatchQueue(label: "com.anymex.network_monitor")
  private var pathMonitor: NWPathMonitor?
  private var lastPathSignature: String?
  private var debounceWorkItem: DispatchWorkItem?
  private var wakeObserver: NSObjectProtocol?
  private var terminateObserver: NSObjectProtocol?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anymex/network_monitor",
      binaryMessenger: registrar.messenger
    )
    let instance = sharedInstance ?? NativeNetworkMonitorPlugin()
    instance.channel = channel
    sharedInstance = instance
    registrar.addMethodCallDelegate(instance, channel: channel)
    instance.startMonitoring()
  }

  deinit {
    stopMonitoring()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getCurrentSignature":
      result(lastPathSignature ?? "")
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startMonitoring() {
    if pathMonitor == nil {
      let monitor = NWPathMonitor()
      monitor.pathUpdateHandler = { [weak self] path in
        self?.handlePathUpdate(path)
      }
      monitor.start(queue: monitorQueue)
      pathMonitor = monitor
    }

    if wakeObserver == nil {
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.emitNetworkChanged(reason: "wake", signature: self?.lastPathSignature ?? "")
      }
    }

    if terminateObserver == nil {
      terminateObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.channel?.invokeMethod("onWillTerminate", arguments: nil)
      }
    }
  }

  private func stopMonitoring() {
    debounceWorkItem?.cancel()
    debounceWorkItem = nil
    pathMonitor?.cancel()
    pathMonitor = nil
    if let obs = wakeObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(obs)
      wakeObserver = nil
    }
    if let obs = terminateObserver {
      NotificationCenter.default.removeObserver(obs)
      terminateObserver = nil
    }
  }

  private func buildSignature(for path: NWPath) -> String {
    let statusStr: String
    switch path.status {
    case .satisfied:
      statusStr = "satisfied"
    case .unsatisfied:
      statusStr = "unsatisfied"
    case .requiresConnection:
      statusStr = "requiresConnection"
    @unknown default:
      statusStr = "unknown"
    }

    let interfaces = path.availableInterfaces
      .map { "\($0.name):\(interfaceTypeLabel($0.type))" }
      .sorted()
      .joined(separator: ",")

    var gateways = ""
    if #available(macOS 10.15, *) {
      gateways = path.gateways
        .map { $0.debugDescription }
        .sorted()
        .joined(separator: ",")
    }

    return "\(statusStr)|if=\(interfaces)|gw=\(gateways)|v4=\(path.supportsIPv4)|v6=\(path.supportsIPv6)|dns=\(path.supportsDNS)|exp=\(path.isExpensive)"
  }

  private func interfaceTypeLabel(_ type: NWInterface.InterfaceType) -> String {
    switch type {
    case .wifi: return "wifi"
    case .wiredEthernet: return "ethernet"
    case .cellular: return "cellular"
    case .loopback: return "loopback"
    case .other: return "other"
    @unknown default: return "unknown"
    }
  }

  private func handlePathUpdate(_ path: NWPath) {
    let signature = buildSignature(for: path)
    let previous = lastPathSignature
    lastPathSignature = signature

    // Ignore initial baseline path delivered immediately on monitor.start().
    guard let prev = previous, prev != signature else { return }

    // Only notify once a usable network path is satisfied (avoid thrashing on brief drops).
    guard path.status == .satisfied else { return }

    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.debounceWorkItem?.cancel()
      let item = DispatchWorkItem { [weak self] in
        self?.emitNetworkChanged(reason: "path_changed", signature: signature)
      }
      self.debounceWorkItem = item
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }
  }

  private func emitNetworkChanged(reason: String, signature: String) {
    channel?.invokeMethod(
      "onNetworkChanged",
      arguments: [
        "reason": reason,
        "signature": signature,
      ]
    )
  }
}
