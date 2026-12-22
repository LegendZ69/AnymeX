import Cocoa
import FlutterMacOS
import WebKit

/// Weak script-message proxy so `WKUserContentController` never creates a
/// strong retain cycle with a headless WebView session.
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(target: WKScriptMessageHandler) {
    self.target = target
  }
  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

private final class HeadlessSession: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  let sessionId: String
  let webView: WKWebView
  let userContentController: WKUserContentController
  weak var plugin: NativeHeadlessWebViewPlugin?
  var lastBaseUrl: String?
  var registeredInterfaces: [String: [String]] = [:]
  var cleanupTimer: Timer?
  var isDestroyed = false

  init(sessionId: String, userAgent: String?, plugin: NativeHeadlessWebViewPlugin) {
    self.sessionId = sessionId
    self.plugin = plugin

    let config = WKWebViewConfiguration()
    config.websiteDataStore = WKWebsiteDataStore.default()
    config.defaultWebpagePreferences.allowsContentJavaScript = true
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    let ucc = WKUserContentController()
    config.userContentController = ucc
    self.userContentController = ucc

    self.webView = WKWebView(
      frame: NSRect(x: 0, y: 0, width: 1280, height: 800),
      configuration: config
    )
    super.init()

    let proxy = WeakScriptMessageProxy(target: self)
    ucc.add(proxy, name: "anymexWebViewBridge")
    self.webView.navigationDelegate = self
    if let ua = userAgent, !ua.isEmpty {
      self.webView.customUserAgent = ua
    }

    // Safety TTL so leaked extension WebViews never accumulate indefinitely.
    self.cleanupTimer = Timer.scheduledTimer(withTimeInterval: 90.0, repeats: false) { [weak self] _ in
      guard let self else { return }
      self.plugin?.destroySession(self.sessionId)
    }
  }

  private func buildShimScript(name: String, methods: [String]) -> String {
    let escapedSession = HeadlessSession.jsQuote(sessionId)
    let escapedName = HeadlessSession.jsQuote(name)
    let methodEntries = methods.map { method -> String in
      let escapedMethod = HeadlessSession.jsQuote(method)
      return """
      \(escapedMethod): function() {
        var out = [];
        for (var i = 0; i < arguments.length; i++) {
          var a = arguments[i];
          out.push(a === undefined || a === null ? null : String(a));
        }
        window.webkit.messageHandlers.anymexWebViewBridge.postMessage({
          sessionId: \(escapedSession),
          interfaceName: \(escapedName),
          methodName: \(escapedMethod),
          args: out
        });
      }
      """
    }.joined(separator: ",\n")
    return """
    (function() {
      try {
        window[\(escapedName)] = {
          \(methodEntries)
        };
      } catch (e) {}
    })();
    """
  }

  func addJavascriptInterface(name: String, methods: [String]) {
    guard !isDestroyed else { return }
    let effectiveMethods = methods.isEmpty ? ["postMessage"] : methods
    registeredInterfaces[name] = effectiveMethods
    let js = buildShimScript(name: name, methods: effectiveMethods)
    let script = WKUserScript(
      source: js,
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false
    )
    userContentController.addUserScript(script)
    webView.evaluateJavaScript(js, completionHandler: nil)
  }

  func removeJavascriptInterface(name: String) {
    guard !isDestroyed else { return }
    registeredInterfaces.removeValue(forKey: name)
    let js = "try { delete window[\(HeadlessSession.jsQuote(name))]; } catch (e) {}"
    webView.evaluateJavaScript(js, completionHandler: nil)
  }

  func evaluateJavascript(evalId: String, script: String) {
    guard !isDestroyed else {
      plugin?.emitEvent([
        "op": "evalResult",
        "sessionId": sessionId,
        "evalId": evalId,
        "result": "null"
      ])
      return
    }
    webView.evaluateJavaScript(script) { [weak self] value, _ in
      guard let self, !self.isDestroyed else { return }
      let encoded = HeadlessSession.encodeAndroidJsResult(value)
      self.plugin?.emitEvent([
        "op": "evalResult",
        "sessionId": self.sessionId,
        "evalId": evalId,
        "result": encoded
      ])
    }
  }

  func destroy() {
    guard !isDestroyed else { return }
    isDestroyed = true
    cleanupTimer?.invalidate()
    cleanupTimer = nil
    webView.stopLoading()
    webView.navigationDelegate = nil
    userContentController.removeAllUserScripts()
    userContentController.removeScriptMessageHandler(forName: "anymexWebViewBridge")
  }

  // MARK: - WKScriptMessageHandler

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    guard !isDestroyed, let body = message.body as? [String: Any] else { return }
    let interfaceName = body["interfaceName"] as? String ?? ""
    let methodName = body["methodName"] as? String ?? ""
    let args = body["args"] as? [Any] ?? []
    plugin?.emitEvent([
      "op": "jsCallback",
      "sessionId": sessionId,
      "interfaceName": interfaceName,
      "methodName": methodName,
      "args": args
    ])
  }

  // MARK: - WKNavigationDelegate

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard !isDestroyed else { return }
    let url = resolvedUrl(webView)
    plugin?.emitEvent([
      "op": "pageStarted",
      "sessionId": sessionId,
      "url": url
    ])
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !isDestroyed else { return }
    let url = resolvedUrl(webView)
    plugin?.emitEvent([
      "op": "pageFinished",
      "sessionId": sessionId,
      "url": url
    ])
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard !isDestroyed else { return }
    let nsErr = error as NSError
    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
    plugin?.emitEvent([
      "op": "pageError",
      "sessionId": sessionId,
      "url": resolvedUrl(webView),
      "errorCode": nsErr.code,
      "description": error.localizedDescription
    ])
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard !isDestroyed else { return }
    let nsErr = error as NSError
    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
    plugin?.emitEvent([
      "op": "pageError",
      "sessionId": sessionId,
      "url": resolvedUrl(webView),
      "errorCode": nsErr.code,
      "description": error.localizedDescription
    ])
  }

  private func resolvedUrl(_ webView: WKWebView) -> String {
    if let current = webView.url?.absoluteString,
       !current.isEmpty,
       current != "about:blank" {
      return current
    }
    return lastBaseUrl ?? "about:blank"
  }

  private static func jsQuote(_ str: String) -> String {
    if let data = try? JSONSerialization.data(withJSONObject: [str], options: []),
       let json = String(data: data, encoding: .utf8),
       json.count >= 2 {
      return String(json.dropFirst().dropLast())
    }
    return "\"\(str.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
  }

  /// Encodes WKWebView's evaluateJavaScript result into the exact JSON string
  /// format Android's `WebView.evaluateJavascript` passes to `ValueCallback`.
  private static func encodeAndroidJsResult(_ value: Any?) -> String {
    guard let value, !(value is NSNull) else {
      return "null"
    }
    if let str = value as? String {
      return jsQuote(str)
    }
    if let num = value as? NSNumber {
      if CFGetTypeID(num) == CFBooleanGetTypeID() {
        return num.boolValue ? "true" : "false"
      }
      return num.stringValue
    }
    if JSONSerialization.isValidJSONObject(value),
       let data = try? JSONSerialization.data(withJSONObject: value, options: []),
       let json = String(data: data, encoding: .utf8) {
      return json
    }
    return jsQuote(String(describing: value))
  }
}

/// Native macOS headless `WKWebView` runner backing `android.webkit.WebView`
/// inside AnymeX's desktop extension sidecar.
final class NativeHeadlessWebViewPlugin: NSObject, FlutterPlugin {
  private static var sharedInstance: NativeHeadlessWebViewPlugin?
  private var channel: FlutterMethodChannel?
  private var sessions: [String: HeadlessSession] = [:]

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "anymex/headless_webview",
      binaryMessenger: registrar.messenger
    )
    let instance = sharedInstance ?? NativeHeadlessWebViewPlugin()
    instance.channel = channel
    sharedInstance = instance
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func emitEvent(_ payload: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onWebViewEvent", arguments: payload)
    }
  }

  private func getOrCreateSession(_ sessionId: String, userAgent: String? = nil) -> HeadlessSession {
    if let existing = sessions[sessionId], !existing.isDestroyed {
      return existing
    }
    let session = HeadlessSession(sessionId: sessionId, userAgent: userAgent, plugin: self)
    sessions[sessionId] = session
    return session
  }

  func destroySession(_ sessionId: String) {
    if let session = sessions.removeValue(forKey: sessionId) {
      session.destroy()
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "handleCommand", let args = call.arguments as? [String: Any] else {
      result(FlutterMethodNotImplemented)
      return
    }
    let op = args["op"] as? String ?? ""
    let sessionId = args["sessionId"] as? String ?? ""
    guard !sessionId.isEmpty else {
      result(false)
      return
    }

    DispatchQueue.main.async { [weak self] in
      guard let self else {
        result(false)
        return
      }
      switch op {
      case "create":
        let ua = args["userAgent"] as? String
        _ = self.getOrCreateSession(sessionId, userAgent: ua)
        result(true)

      case "setUserAgent":
        let ua = args["userAgent"] as? String ?? ""
        let session = self.getOrCreateSession(sessionId, userAgent: ua)
        if !ua.isEmpty {
          session.webView.customUserAgent = ua
        }
        result(true)

      case "addJavascriptInterface":
        let name = args["name"] as? String ?? ""
        let methods = args["methods"] as? [String] ?? ["postMessage"]
        if !name.isEmpty {
          let session = self.getOrCreateSession(sessionId)
          session.addJavascriptInterface(name: name, methods: methods)
        }
        result(true)

      case "removeJavascriptInterface":
        let name = args["name"] as? String ?? ""
        if !name.isEmpty, let session = self.sessions[sessionId] {
          session.removeJavascriptInterface(name: name)
        }
        result(true)

      case "loadUrl":
        let urlStr = args["url"] as? String ?? ""
        if let url = URL(string: urlStr) {
          let session = self.getOrCreateSession(sessionId)
          session.lastBaseUrl = urlStr
          var req = URLRequest(url: url)
          if let headers = args["headers"] as? [String: String] {
            for (k, v) in headers {
              req.setValue(v, forHTTPHeaderField: k)
            }
          }
          session.webView.load(req)
        }
        result(true)

      case "loadDataWithBaseURL":
        let baseUrlStr = args["baseUrl"] as? String
        let html = args["data"] as? String ?? ""
        let mimeType = args["mimeType"] as? String ?? "text/html"
        let encoding = args["encoding"] as? String ?? "UTF-8"
        let session = self.getOrCreateSession(sessionId)
        session.lastBaseUrl = baseUrlStr
        let baseUrl: URL? = {
          guard let raw = baseUrlStr, !raw.isEmpty else { return nil }
          if let parsed = URL(string: raw) { return parsed }
          return URL(string: raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? raw)
        }()
        if mimeType.lowercased().contains("html") {
          session.webView.loadHTMLString(html, baseURL: baseUrl)
        } else if let data = html.data(using: .utf8), let url = baseUrl {
          session.webView.load(
            data,
            mimeType: mimeType,
            characterEncodingName: encoding,
            baseURL: url
          )
        } else {
          session.webView.loadHTMLString(html, baseURL: baseUrl)
        }
        result(true)

      case "evaluateJavascript":
        let evalId = args["evalId"] as? String ?? ""
        let script = args["script"] as? String ?? ""
        let session = self.getOrCreateSession(sessionId)
        session.evaluateJavascript(evalId: evalId, script: script)
        result(true)

      case "stopLoading":
        self.sessions[sessionId]?.webView.stopLoading()
        result(true)

      case "destroy":
        self.destroySession(sessionId)
        result(true)

      default:
        result(false)
      }
    }
  }
}
