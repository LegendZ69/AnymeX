import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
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

class NetworkManager extends GetxController with WidgetsBindingObserver {
  static NetworkManager get instance => Get.find<NetworkManager>();
  static const MethodChannel _networkMonitorChannel =
      MethodChannel('anymex/network_monitor');

  late RhttpClient _client;
  late RhttpCompatibleClient _compatibleClient;
  late final http.Client _delegatingClient = DelegatingHttpClient(this);
  bool _networkMonitorBound = false;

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
    WidgetsBinding.instance.addObserver(this);
    _bindNativeNetworkMonitor();
    _captureWebViewUserAgent();
    super.onInit();
  }

  void _bindNativeNetworkMonitor() {
    if (_networkMonitorBound || !Platform.isMacOS) return;
    _networkMonitorBound = true;
    try {
      _networkMonitorChannel.setMethodCallHandler((call) async {
        if (call.method == 'onNetworkChanged') {
          final args = call.arguments is Map
              ? Map<String, dynamic>.from(call.arguments as Map)
              : const <String, dynamic>{};
          final reason = args['reason']?.toString() ?? 'path_changed';
          await handleNetworkChanged(reason: reason);
        } else if (call.method == 'onWillTerminate') {
          flushPersistedStateNow();
        }
        return null;
      });
    } catch (e) {
      debugPrint('Failed to bind native network monitor: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      flushPersistedStateNow();
    } else if (state == AppLifecycleState.resumed) {
      // Allow fresh WebView cookie checks after app resumes from background/sleep.
      _webViewSyncedHosts.clear();
      _webViewSyncTimestamps.clear();
    }
  }

  /// Synchronously flushes pending cookies and host User-Agents to disk so
  /// verified sessions are never lost on app quit / Cmd+Q.
  void flushPersistedStateNow() {
    cookieManager.flushToDiskNow();
  }

  /// Handles macOS network transitions (Wi-Fi switch, VPN toggle, wake from
  /// sleep, IPv4/IPv6 changes) by evicting stale pooled connections across both
  /// Dart Rhttp and the desktop JVM OkHttp sidecar and clearing stale sync TTLs.
  Future<void> handleNetworkChanged({String reason = 'network_change'}) async {
    debugPrint('[NetworkManager] Network changed ($reason); refreshing pools');
    _webViewSyncedHosts.clear();
    _webViewSyncTimestamps.clear();
    reinitialize();
    try {
      await AnymeXRuntimeBridge.resetNetworkConnections();
    } catch (_) {}
    unawaited(syncBridgeDns());
  }

  Future<void> _captureWebViewUserAgent() async {
    final existing = NetworkKeys.fetchedUserAgent.get<String>('');
    if (existing.isNotEmpty) {
      try {
        await AnymeXRuntimeBridge.setUserAgent(
          '',
          existing,
          onlyIfMissing: true,
        );
      } catch (_) {}
      return;
    }
    try {
      final ua = await WebViewController().getUserAgent();
      if (ua != null && ua.isNotEmpty) {
        NetworkKeys.fetchedUserAgent.setSync(ua);
        reinitialize();
        try {
          // Always cache into AnymeXRuntimeBridge (even before sidecar starts)
          // so startup replay immediately delivers the WebView UA to OkHttp.
          await AnymeXRuntimeBridge.setUserAgent('', ua);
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

  String? getSavedHostUserAgent(String host) {
    final normalized = host.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (normalized.isEmpty) return null;
    final map = _loadSavedHostUserAgents();
    final direct = map[normalized];
    if (direct != null && direct.isNotEmpty) return direct;
    final bare = normalized.replaceFirst(RegExp(r'^www\.'), '');
    final bareMatch = map[bare];
    if (bareMatch != null && bareMatch.isNotEmpty) return bareMatch;
    final wwwMatch = map['www.$bare'];
    if (wwwMatch != null && wwwMatch.isNotEmpty) return wwwMatch;
    return null;
  }

  void saveHostUserAgent(String host, String ua) {
    final normalized = host.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    final cleanUa = ua.trim();
    if (normalized.isEmpty || cleanUa.isEmpty) return;
    final map = _loadSavedHostUserAgents();
    var changed = false;
    if (map[normalized] != cleanUa) {
      map[normalized] = cleanUa;
      changed = true;
    }
    final bare = normalized.replaceFirst(RegExp(r'^www\.'), '');
    if (bare != normalized && bare.contains('.') && map[bare] != cleanUa) {
      map[bare] = cleanUa;
      changed = true;
    }
    if (!changed) return;
    KvHelper.setSync<String>(_hostUserAgentsKey, jsonEncode(map));
  }

  void removeSavedHostUserAgent(String host) {
    final normalized = host.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (normalized.isEmpty) return;
    final map = _loadSavedHostUserAgents();
    final bare = normalized.replaceFirst(RegExp(r'^www\.'), '');
    final changed = map.remove(normalized) != null ||
        map.remove(bare) != null ||
        map.remove('www.$bare') != null;
    if (changed) {
      KvHelper.setSync<String>(_hostUserAgentsKey, jsonEncode(map));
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

  /// Bidirectionally syncs persisted cookies, User-Agents, and DNS config with
  /// the runtime bridge so sessions survive app quit/relaunch cleanly.
  Future<void> syncBridgeNetworkState() async {
    try {
      final defaultUa = NetworkKeys.fetchedUserAgent.get<String>('');
      if (defaultUa.isNotEmpty) {
        await AnymeXRuntimeBridge.setUserAgent(
          '',
          defaultUa,
          onlyIfMissing: true,
        );
      }
      final savedUas = _loadSavedHostUserAgents();
      for (final entry in savedUas.entries) {
        if (entry.key.isNotEmpty && entry.value.isNotEmpty) {
          await AnymeXRuntimeBridge.setUserAgent(
            'https://${entry.key}',
            entry.value,
            onlyIfMissing: true,
          );
        }
      }
      // Push persisted Dart cookies without clobbering fresher cookies that
      // OkHttp may have persisted on disk inside the desktop sidecar.
      await cookieManager.syncAllToRuntimeBridge(onlyIfNewer: true);

      // Pull any OkHttp-refreshed cookies and UAs back from the desktop sidecar
      // so Dart CookieManager, Mangayomi/Aidoku, and PrivacyBrowser stay aligned.
      final bridgeState = await AnymeXRuntimeBridge.getNetworkState();
      if (bridgeState != null) {
        final bridgeCookies = bridgeState['cookies'];
        if (bridgeCookies is List && bridgeCookies.isNotEmpty) {
          cookieManager.mergeBridgeCookies(bridgeCookies);
          // Populate Dart's in-memory bridge maps from the merged set.
          final valid = cookieManager.allCookies.where((c) => !c.isExpired);
          final byHost = <String, List<StoredCookie>>{};
          for (final c in valid) {
            final host = normalizeDomain(c.domain);
            if (host.isNotEmpty) {
              byHost.putIfAbsent(host, () => <StoredCookie>[]).add(c);
            }
          }
          for (final entry in byHost.entries) {
            final cookieStr =
                entry.value.map((c) => '${c.name}=${c.value}').join('; ');
            if (cookieStr.isNotEmpty) {
              AnymeXRuntimeBridge.cookiesMap[entry.key] = cookieStr;
              AnymeXRuntimeBridge.structuredCookiesMap[entry.key] =
                  CookieManager.toBridgeStructuredCookies(entry.value);
            }
          }
        }
        final bridgeUas = bridgeState['userAgents'];
        if (bridgeUas is Map) {
          for (final entry in bridgeUas.entries) {
            final key = entry.key.toString().trim().toLowerCase();
            final val = entry.value?.toString().trim() ?? '';
            if (key.isEmpty || val.isEmpty) continue;
            if (key == 'default') {
              AnymeXRuntimeBridge.userAgentMap.putIfAbsent('default', () => val);
            } else {
              AnymeXRuntimeBridge.userAgentMap.putIfAbsent(key, () => val);
              if (getSavedHostUserAgent(key) == null) {
                saveHostUserAgent(key, val);
              }
            }
          }
        }
      }

      await syncBridgeDns();
    } catch (e) {
      debugPrint('Failed to sync bridge network state: $e');
    }
  }

  /// Reads cookies from the platform WebView cookie store (e.g. macOS
  /// WKHTTPCookieStore) for [url], MERGES them with [cookieManager] (never
  /// clobbering persisted `cf_clearance` cookies if WebKit dropped session
  /// cookies on quit), restores any missing persisted cookies back into WebKit,
  /// and pushes the merged cookie set + host User-Agent to [AnymeXRuntimeBridge].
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

    final syncFuture =
        _performSyncWebViewCookiesForUrl(uri, syncKey, force: force);
    _inFlightWebViewSyncs[syncKey] = syncFuture;
    try {
      await syncFuture;
    } finally {
      if (identical(_inFlightWebViewSyncs[syncKey], syncFuture)) {
        _inFlightWebViewSyncs.remove(syncKey);
      }
    }
  }

  /// Force-syncs cookies from the platform WebView store after an extension hits
  /// a Cloudflare challenge, returning `true` ONLY if fresh/different cookies
  /// were actually discovered and pushed to the runtime bridge.
  Future<bool> refreshCookiesAfterCloudflare(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
    final originUri = Uri(scheme: uri.scheme, host: uri.host);
    final beforeHeader = cookieManager.getCookieHeaderForUri(originUri);
    final beforeBridge = AnymeXRuntimeBridge.cookiesMap[uri.host.toLowerCase()] ?? '';

    await syncWebViewCookiesForUrl(url, force: true);

    final afterHeader = cookieManager.getCookieHeaderForUri(originUri);
    final afterBridge = AnymeXRuntimeBridge.cookiesMap[uri.host.toLowerCase()] ?? '';
    return afterHeader.isNotEmpty &&
        (afterHeader != beforeHeader || afterBridge != beforeBridge);
  }

  Future<void> _performSyncWebViewCookiesForUrl(
    Uri uri,
    String syncKey, {
    bool force = false,
  }) async {
    try {
      final webCookieManager = WebViewCookieManager();
      final host = uri.host.toLowerCase();
      final bareHost = host.replaceFirst(RegExp(r'^www\.'), '');
      final origin = '${uri.scheme}://$host';
      final originUri = Uri.parse(origin);
      final queryUris = <Uri>{
        originUri,
        if (uri.path.isNotEmpty && uri.path != '/') uri,
        if (bareHost != host && bareHost.contains('.'))
          Uri(scheme: uri.scheme, host: bareHost),
        if (!host.startsWith('www.') && bareHost.contains('.'))
          Uri(scheme: uri.scheme, host: 'www.$bareHost'),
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
        cookieManager.saveWebViewCookies(
          originUri,
          deduped.values,
          flushImmediately: true,
        );
      }

      // Restore any persisted non-expired cookies (e.g. session cf_clearance
      // discarded by WKWebView on quit) back into WKHTTPCookieStore.
      final webViewCookieNames = deduped.values.map((c) => c.name).toSet();
      await cookieManager.applyCookiesToWebViewForUri(
        originUri,
        existingNames: webViewCookieNames,
      );

      // Push the MERGED valid cookie set (persisted + freshly read WebView)
      // so partial WebView snapshots never erase valid cf_clearance cookies.
      final mergedById = <String, StoredCookie>{};
      for (final q in <Uri>{originUri, if (uri.path.isNotEmpty && uri.path != '/') uri}) {
        for (final c in cookieManager.getValidCookies(q)) {
          mergedById[c.id] = c;
        }
      }
      if (mergedById.isNotEmpty) {
        final merged = mergedById.values.toList();
        final cookieString =
            merged.map((c) => '${c.name}=${c.value}').join('; ');
        final structured = CookieManager.toBridgeStructuredCookies(merged);
        await AnymeXRuntimeBridge.setCookies(
          origin,
          cookieString,
          cookies: structured,
          onlyIfNewer: !force && deduped.isEmpty,
        );
      }

      final savedUa = getSavedHostUserAgent(host);
      if (savedUa != null && savedUa.isNotEmpty) {
        await AnymeXRuntimeBridge.setUserAgent(
          origin,
          savedUa,
          onlyIfMissing: true,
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
    WidgetsBinding.instance.removeObserver(this);
    flushPersistedStateNow();
    _compatibleClient.close();
    _client.dispose();
    super.onClose();
  }
}
