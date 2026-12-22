import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:webview_all/webview_all.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:rhttp/rhttp.dart';
import 'package:anymex_extension_runtime_bridge/AnymeXBridge.dart';
import 'package:anymex_extension_runtime_bridge/ExtensionBridge.dart';
import 'package:anymex_extension_runtime_bridge/Runtime/Bridge/BridgeDispatcher.dart';

import 'package:anymex/database/data_keys/keys.dart';

import 'anilist_interceptor.dart';
import 'cookie_manager.dart';
import 'dns_manager.dart';
import 'log_interceptor.dart';

class DelegatingHttpClient extends http.BaseClient {
  final NetworkManager _manager;
  DelegatingHttpClient(this._manager);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    Future<http.StreamedResponse> execute() async {
      try {
        return await _manager._compatibleClient.send(request);
      } on RhttpClientDisposedException {
        return await _manager._compatibleClient.send(request);
      }
    }

    if (kDebugMode && request.url.host.contains('anilist.co')) {
      return AnilistDebugLogger.trace(request, execute);
    }
    return execute();
  }

  @override
  void close() {}
}

class NetworkManager extends GetxController {
  static NetworkManager get instance => Get.find<NetworkManager>();

  late RhttpClient _client;
  late RhttpCompatibleClient _compatibleClient;
  late final http.Client _delegatingClient = DelegatingHttpClient(this);

  RhttpClient get client => _client;

  http.Client get compatibleClient => _delegatingClient;
  RhttpCompatibleClient get rawCompatibleClient => _compatibleClient;

  String get userAgent {
    final custom = NetworkKeys.customUserAgent.get<String>('');
    return custom.isNotEmpty ? custom : defaultUserAgent;
  }

  String get defaultUserAgent {
    final fetched = NetworkKeys.fetchedUserAgent.get<String>('');
    return fetched.isNotEmpty ? fetched : _buildUserAgent();
  }

  bool get enableDoh => NetworkKeys.enableDoh.get<bool>(false);

  String get dnsUrl {
    final custom = NetworkKeys.customDnsUrl.get<String>('');
    return custom.isNotEmpty ? custom : DohProvider.cloudflare.url;
  }

  String? get proxyUrl {
    final v = NetworkKeys.proxyUrl.get<String>('');
    return v.isEmpty ? null : v;
  }

  bool get verifyTls => NetworkKeys.verifyTls.get<bool>(false);

  @override
  void onInit() {
    _initClient();
    _captureWebViewUserAgent();
    super.onInit();
  }

  Future<void> _captureWebViewUserAgent() async {
    if (NetworkKeys.fetchedUserAgent.get<String>('').isNotEmpty) return;
    try {
      final ua = await WebViewController().getUserAgent();
      if (ua != null && ua.isNotEmpty) {
        NetworkKeys.fetchedUserAgent.set(ua);
        reinitialize();
        try {
          if (Platform.isAndroid ||
              Platform.isIOS ||
              BridgeDispatcher().isInitialized) {
            await AnymeXRuntimeBridge.setUserAgent('', ua);
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Failed to extract default WebView user-agent: $e');
    }
  }

  static const _hostUserAgentsKey = 'webview_host_user_agents';
  static const Duration _webViewSyncTtl = Duration(seconds: 60);
  final Set<String> _webViewSyncedHosts = <String>{};
  final Map<String, DateTime> _webViewSyncTimestamps = <String, DateTime>{};
  final Map<String, Future<void>> _inFlightWebViewSyncs =
      <String, Future<void>>{};

  final cookieManager = CookieManager();

  Map<String, String> _loadSavedHostUserAgents() {
    final raw = KvHelper.get<String>(_hostUserAgentsKey, defaultVal: '');
    if (raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return <String, String>{};
  }

  void saveHostUserAgent(String host, String ua) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty || ua.trim().isEmpty) return;
    final map = _loadSavedHostUserAgents();
    if (map[normalized] == ua) return;
    map[normalized] = ua;
    KvHelper.set<String>(_hostUserAgentsKey, jsonEncode(map));
  }

  void removeSavedHostUserAgent(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return;
    final map = _loadSavedHostUserAgents();
    final changed = map.remove(normalized) != null ||
        map.remove(normalized.replaceFirst('www.', '')) != null;
    if (changed) {
      KvHelper.set<String>(_hostUserAgentsKey, jsonEncode(map));
    }
    markHostUnsynced(normalized);
  }

  void markHostSynced(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isNotEmpty) {
      _webViewSyncedHosts.add('$normalized|/');
      _webViewSyncTimestamps['$normalized|/'] = DateTime.now();
    }
  }

  void markHostUnsynced(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized.isEmpty) return;
    final bare = normalized.replaceFirst('www.', '');
    bool matches(String k) =>
        k == normalized ||
        k == bare ||
        k.startsWith('$normalized|') ||
        k.startsWith('$bare|');
    _webViewSyncedHosts.removeWhere(matches);
    _webViewSyncTimestamps.removeWhere((k, _) => matches(k));
  }

  /// Pushes all persisted cookies, User-Agents, and DNS config to the runtime bridge.
  Future<void> syncBridgeNetworkState() async {
    try {
      final defaultUa = NetworkKeys.fetchedUserAgent.get<String>('');
      if (defaultUa.isNotEmpty) {
        await AnymeXRuntimeBridge.setUserAgent('', defaultUa);
      }
      final savedUas = _loadSavedHostUserAgents();
      for (final entry in savedUas.entries) {
        if (entry.key.isNotEmpty && entry.value.isNotEmpty) {
          await AnymeXRuntimeBridge.setUserAgent('https://${entry.key}', entry.value);
        }
      }
      await cookieManager.syncAllToRuntimeBridge();
      await syncBridgeDns();
    } catch (e) {
      debugPrint('Failed to sync bridge network state: $e');
    }
  }

  /// Reads cookies directly from the platform WebView cookie store (e.g. macOS
  /// WKHTTPCookieStore) for [url] and pushes them to both [cookieManager] and
  /// [AnymeXRuntimeBridge]. Safe to call before chapter/page fetches so logins
  /// persisted in WKWebView from prior sessions are immediately available.
  Future<void> syncWebViewCookiesForUrl(
    String? url, {
    bool force = false,
  }) async {
    if (url == null || url.trim().isEmpty) return;
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return;
    final host = uri.host.toLowerCase();
    final pathBucket = uri.path.isEmpty || uri.path == '/'
        ? '/'
        : '/${uri.pathSegments.isNotEmpty ? uri.pathSegments.first : ''}';
    final syncKey = '$host|$pathBucket';
    if (!force) {
      final lastSync = _webViewSyncTimestamps[syncKey];
      if (lastSync != null &&
          DateTime.now().difference(lastSync) < _webViewSyncTtl) {
        return;
      }
      final inFlight = _inFlightWebViewSyncs[syncKey];
      if (inFlight != null) {
        return inFlight;
      }
    }

    final syncFuture = _performSyncWebViewCookiesForUrl(uri, syncKey);
    _inFlightWebViewSyncs[syncKey] = syncFuture;
    try {
      await syncFuture;
    } finally {
      if (identical(_inFlightWebViewSyncs[syncKey], syncFuture)) {
        _inFlightWebViewSyncs.remove(syncKey);
      }
    }
  }

  Future<void> _performSyncWebViewCookiesForUrl(Uri uri, String syncKey) async {
    try {
      final webCookieManager = WebViewCookieManager();
      final origin = '${uri.scheme}://${uri.host}';
      final queryUris = <Uri>{
        Uri.parse(origin),
        if (uri.path.isNotEmpty && uri.path != '/') uri,
      };
      final deduped = <String, WebViewCookie>{};
      for (final q in queryUris) {
        try {
          final list = await webCookieManager.getCookies(domain: q);
          for (final c in list) {
            if (c.name.trim().isEmpty) continue;
            final key = '${c.domain.toLowerCase()}|${c.path}|${c.name}';
            deduped[key] = c;
          }
        } catch (_) {}
      }

      if (deduped.isNotEmpty) {
        final cookies = deduped.values.toList();
        cookieManager.saveWebViewCookies(Uri.parse(origin), cookies);
        final cookieString =
            cookies.map((c) => '${c.name}=${c.value}').join('; ');
        final structured = cookies
            .map((c) => <String, dynamic>{
                  'name': c.name,
                  'value': c.value,
                  'domain': c.domain.isNotEmpty ? c.domain : uri.host,
                  'path': c.path.isNotEmpty ? c.path : '/',
                  'isSecure': c.isSecure ?? false,
                  'isHttpOnly': c.isHttpOnly ?? false,
                  if (c.expires != null)
                    'expires': c.expires!.millisecondsSinceEpoch,
                })
            .toList();
        await AnymeXRuntimeBridge.setCookies(
          origin,
          cookieString,
          cookies: structured,
        );
      }
      _webViewSyncedHosts.add(syncKey);
      _webViewSyncTimestamps[syncKey] = DateTime.now();
    } catch (_) {}
  }

  void reinitialize() {
    try {
      _compatibleClient.close();
      _client.dispose();
    } catch (_) {}
    _initClient();
    try {
      AnymeXExtensionBridge.updateHttpClient(_delegatingClient);
    } catch (_) {}
    unawaited(syncBridgeDns());
  }

  Future<void> syncBridgeDns() async {
    try {
      if (!Platform.isAndroid &&
          !Platform.isIOS &&
          !BridgeDispatcher().isInitialized) {
        return;
      }
      if (!enableDoh) {
        await AnymeXExtensionBridge.setDns(mode: 'system');
        return;
      }

      final dns = dnsUrl.trim();
      if (InternetAddress.tryParse(dns) != null) {
        await AnymeXExtensionBridge.setDns(mode: 'ip', ip: dns);
        return;
      }

      switch (DohProvider.forUrl(dns)) {
        case DohProvider.cloudflare:
          await AnymeXExtensionBridge.setDns(mode: 'cloudflare');
        case DohProvider.google:
          await AnymeXExtensionBridge.setDns(mode: 'google');
        case DohProvider.adguard:
          await AnymeXExtensionBridge.setDns(mode: 'adguard');
        case DohProvider.quad9:
          await AnymeXExtensionBridge.setDns(mode: 'quad9');
        default:
          await AnymeXExtensionBridge.setDns(mode: 'custom', url: dns);
      }
    } catch (_) {}
  }

  RhttpClient _initClient() {
    try {
      final dns = dnsUrl;
      final currentProxy = proxyUrl;

      final interceptors = [
        LogInterceptor(),
        cookieManager,
        AnilistInterceptor(),
      ];

      final clientSettings = ClientSettings(
        userAgent: userAgent,
        throwOnStatusCode: false,
        tlsSettings: TlsSettings(
          verifyCertificates: verifyTls,
        ),
        timeoutSettings: const TimeoutSettings(
          connectTimeout: Duration(seconds: 15),
          timeout: Duration(seconds: 30),
        ),
        dnsSettings: (enableDoh && InternetAddress.tryParse(dns) == null)
            ? DnsSettings.dynamic(
                resolver: (host) async {
                  try {
                    return await DnsManager.resolveWithDoh(
                      host,
                      dns,
                      bootstrapIps:
                          DohProvider.forUrl(dns)?.bootstrapIps ?? const [],
                    );
                  } catch (e) {
                    debugPrint('DoH failed for $host → fallback');

                    try {
                      final res = await InternetAddress.lookup(host);

                      return res.map((e) => e.address).toList();
                    } catch (e) {
                      debugPrint('Fallback DNS failed for $host');
                      return [];
                    }
                  }
                },
              )
            : null,
        proxySettings: currentProxy == null ? null : _buildProxySettings(currentProxy),
      );

      _client = RhttpClient.createSync(
        interceptors: interceptors,
        settings: clientSettings,
      );

      _compatibleClient = RhttpCompatibleClient.of(_client);

      return _client;
    } catch (_) {
      rethrow;
    }
  }

  static ProxySettings _buildProxySettings(String proxy) {
    if (!proxy.contains('://')) {
      return ProxySettings.proxy('http://$proxy');
    }
    return ProxySettings.proxy(proxy);
  }

  static String _buildUserAgent() {
    final platform = Platform.operatingSystem;
    final os = Platform.operatingSystemVersion.split(' ').first;
    final arch = Platform.version.split(' ').first;
    return 'AnymeX ($platform $os; $arch)';
  }

  @override
  void onClose() {
    _compatibleClient.close();
    _client.dispose();
    super.onClose();
  }
}
