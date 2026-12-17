import Cocoa
import FlutterMacOS
import WebKit
import webview_all_wkwebview

/// Native macOS WebKit content-blocker and privacy-hardening bridge for
/// AnymeX's built-in Privacy Browser.
///
/// Uses `WebviewAllWKWebViewExternalAPI` to look up `WKWebView` instances
/// managed by `webview_all` and attaches compiled `WKContentRuleList` bundles
/// (supporting up to 150,000 WebKit rules per filter list with persistent
/// compiled-bytecode caching in `WKContentRuleListStore`), native popup
/// suppression, fraud protection, page zoom, and trackpad navigation gestures.
final class NativeBrowserPrivacyPlugin: NSObject, FlutterPlugin {
  private static var sharedInstance: NativeBrowserPrivacyPlugin?
  private weak var pluginRegistry: FlutterPluginRegistry?

  // Attached rule lists per WKWebView identifier (for clean detach / reattach).
  private var attachedLists: [Int64: [WKContentRuleList]] = [:]
  // In-memory cache of compiled WKContentRuleLists keyed by store identifier.
  private var compiledCache: [String: WKContentRuleList] = [:]

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anymex/native_browser_privacy",
      binaryMessenger: registrar.messenger
    )
    let instance = sharedInstance ?? NativeBrowserPrivacyPlugin()
    sharedInstance = instance
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  static func register(
    with registrar: FlutterPluginRegistrar,
    pluginRegistry: FlutterPluginRegistry
  ) {
    let instance = sharedInstance ?? NativeBrowserPrivacyPlugin()
    instance.pluginRegistry = pluginRegistry
    sharedInstance = instance
    register(with: registrar)
  }

  private func applyOledAppearance(to webView: WKWebView, enabled: Bool) {
    if enabled {
      webView.underPageBackgroundColor = .black
      webView.appearance = NSAppearance(named: .darkAqua)
    } else {
      webView.underPageBackgroundColor = nil
      webView.appearance = nil
    }
  }

  private func resolveWebView(_ webViewId: Int64) -> WKWebView? {
    guard let registry = pluginRegistry else { return nil }
    return WebviewAllWKWebViewExternalAPI.webView(
      forIdentifier: webViewId,
      withPluginRegistry: registry
    )
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    switch call.method {
    case "isSupported":
      result(true)

    case "configureWebView":
      guard let webViewId = (args["webViewId"] as? NSNumber)?.int64Value else {
        result(false)
        return
      }
      let blockPopups = args["blockPopups"] as? Bool ?? true
      let fraudWarning = args["fraudWarning"] as? Bool ?? true
      let backForwardGestures = args["backForwardGestures"] as? Bool ?? true
      let pageZoom = (args["pageZoom"] as? NSNumber)?.doubleValue
      let pureOledBlack = args["pureOledBlack"] as? Bool

      DispatchQueue.main.async { [weak self] in
        guard let self, let webView = self.resolveWebView(webViewId) else {
          result(false)
          return
        }
        webView.allowsBackForwardNavigationGestures = backForwardGestures
        webView.allowsLinkPreview = true
        webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically = !blockPopups
        webView.configuration.preferences.isFraudulentWebsiteWarningEnabled = fraudWarning
        if let zoom = pageZoom, zoom >= 0.25, zoom <= 3.0 {
          webView.pageZoom = CGFloat(zoom)
        }
        if let oled = pureOledBlack {
          self.applyOledAppearance(to: webView, enabled: oled)
        }
        result(true)
      }

    case "setOledDarkAppearance":
      guard let webViewId = (args["webViewId"] as? NSNumber)?.int64Value else {
        result(false)
        return
      }
      let enabled = args["enabled"] as? Bool ?? false
      DispatchQueue.main.async { [weak self] in
        guard let self, let webView = self.resolveWebView(webViewId) else {
          result(false)
          return
        }
        self.applyOledAppearance(to: webView, enabled: enabled)
        result(true)
      }

    case "setPageZoom":
      guard
        let webViewId = (args["webViewId"] as? NSNumber)?.int64Value,
        let zoom = (args["zoom"] as? NSNumber)?.doubleValue
      else {
        result(false)
        return
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, let webView = self.resolveWebView(webViewId) else {
          result(false)
          return
        }
        webView.pageZoom = CGFloat(max(0.25, min(3.0, zoom)))
        result(true)
      }

    case "detachRuleLists":
      guard let webViewId = (args["webViewId"] as? NSNumber)?.int64Value else {
        result(false)
        return
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else {
          result(false)
          return
        }
        if let webView = self.resolveWebView(webViewId),
           let existing = self.attachedLists[webViewId] {
          let ucc = webView.configuration.userContentController
          for list in existing {
            ucc.remove(list)
          }
        }
        self.attachedLists.removeValue(forKey: webViewId)
        result(true)
      }

    case "attachRuleLists":
      guard
        let webViewId = (args["webViewId"] as? NSNumber)?.int64Value,
        let rawLists = args["lists"] as? [[String: Any]]
      else {
        result(["attached": 0, "failed": 0, "errors": ["Invalid arguments"]])
        return
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, let webView = self.resolveWebView(webViewId) else {
          result(["attached": 0, "failed": rawLists.count, "errors": ["WKWebView not found"]])
          return
        }
        self.attachRuleLists(to: webView, webViewId: webViewId, rawLists: rawLists, result: result)
      }

    case "clearRuleCache":
      DispatchQueue.main.async { [weak self] in
        guard let self else {
          result(false)
          return
        }
        self.compiledCache.removeAll()
        guard let store = WKContentRuleListStore.default() else {
          result(true)
          return
        }
        store.getAvailableContentRuleListIdentifiers { identifiers in
          let owned = (identifiers ?? []).filter { $0.hasPrefix("anymex_ubo_") }
          if owned.isEmpty {
            result(true)
            return
          }
          let group = DispatchGroup()
          for id in owned {
            group.enter()
            store.removeContentRuleList(forIdentifier: id) { _ in
              group.leave()
            }
          }
          group.notify(queue: .main) {
            result(true)
          }
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func attachRuleLists(
    to webView: WKWebView,
    webViewId: Int64,
    rawLists: [[String: Any]],
    result: @escaping FlutterResult
  ) {
    let ucc = webView.configuration.userContentController
    if let existing = attachedLists[webViewId] {
      for list in existing {
        ucc.remove(list)
      }
      attachedLists.removeValue(forKey: webViewId)
    }

    if rawLists.isEmpty {
      result(["attached": 0, "failed": 0, "errors": []])
      return
    }

    guard let store = WKContentRuleListStore.default() else {
      result(["attached": 0, "failed": rawLists.count, "errors": ["Rule store unavailable"]])
      return
    }

    let group = DispatchGroup()
    var compiled: [(Int, WKContentRuleList)] = []
    var errors: [String] = []
    var activeIds = Set<String>()

    for (index, item) in rawLists.enumerated() {
      guard
        let listId = item["id"] as? String,
        let hash = item["hash"] as? String,
        let rulesJson = item["rulesJson"] as? String,
        !listId.isEmpty,
        !rulesJson.isEmpty
      else {
        continue
      }

      let identifier = "anymex_ubo_\(listId)_\(hash)"
      activeIds.insert(identifier)

      if let cached = compiledCache[identifier] {
        compiled.append((index, cached))
        continue
      }

      group.enter()
      store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] found, _ in
        DispatchQueue.main.async {
          guard let self else {
            group.leave()
            return
          }
          if let found {
            self.compiledCache[identifier] = found
            compiled.append((index, found))
            group.leave()
            return
          }
          store.compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: rulesJson
          ) { [weak self] list, error in
            DispatchQueue.main.async {
              if let list {
                self?.compiledCache[identifier] = list
                compiled.append((index, list))
              } else {
                errors.append("\(listId): \(error?.localizedDescription ?? "compile failed")")
              }
              group.leave()
            }
          }
        }
      }
    }

    group.notify(queue: .main) { [weak self, weak webView] in
      guard let self, let webView else {
        result(["attached": 0, "failed": rawLists.count, "errors": errors])
        return
      }
      let ordered = compiled.sorted { $0.0 < $1.0 }.map { $0.1 }
      let controller = webView.configuration.userContentController
      for list in ordered {
        controller.add(list)
      }
      self.attachedLists[webViewId] = ordered

      // Prune stale hashes asynchronously so the store stays compact.
      store.getAvailableContentRuleListIdentifiers { allIds in
        let stale = (allIds ?? []).filter {
          $0.hasPrefix("anymex_ubo_") && !activeIds.contains($0)
        }
        for staleId in stale {
          store.removeContentRuleList(forIdentifier: staleId) { _ in }
        }
      }

      result([
        "attached": ordered.count,
        "failed": errors.count,
        "errors": errors,
      ])
    }
  }
}
