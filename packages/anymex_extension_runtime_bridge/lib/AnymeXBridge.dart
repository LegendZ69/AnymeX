import 'dart:io';
import 'dart:convert';
import 'package:path/path.dart' as p;
import 'package:flutter/services.dart';
import 'Logger.dart';
import 'Settings/KvStore.dart';
import 'Runtime/RuntimeDownloader.dart';
import 'Runtime/RuntimeController.dart';
import 'Runtime/RuntimePaths.dart';
import 'Runtime/Bridge/BridgeDispatcher.dart';
import 'Engines/JavaEngine/Bridge/EmbeddedJvmBridge.dart';
import 'dart:async';
class AnymeXRuntimeBridge {
  static const _channel = MethodChannel('anymeXBridge');

  static final Map<String, String> cookiesMap = {};
  static final Map<String, List<Map<String, dynamic>>> structuredCookiesMap = {};
  static final Map<String, String> userAgentMap = {};
  static Future<void> Function()? onBridgeInitialized;
  static Future<void> Function(String url)? onEnsureCookiesForUrl;
  static Future<bool> Function(String url)? onRefreshCookiesOnCloudflare;
  static Future<bool> Function(String url)? onSolveCloudflare;
  static Future<void> Function(Map<String, dynamic> command)? onWebViewCommand;
  static bool _handlerSetUp = false;

  static void sendWebViewEvent(Map<String, dynamic> event) {
    if (!Platform.isAndroid && !Platform.isIOS) {
      BridgeDispatcher().sendWebViewEvent(event);
    }
  }

  static void _setupMethodCallHandler() {
    if (_handlerSetUp) return;
    _handlerSetUp = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'getCookies':
          final url = call.arguments['url'] as String? ?? '';
          final host = Uri.tryParse(url)?.host ?? '';
          return cookiesMap[host] ?? '';
        case 'getUserAgent':
          final url = call.arguments['url'] as String? ?? '';
          final host = Uri.tryParse(url)?.host ?? '';
          return userAgentMap[host] ?? '';
        case 'setCookies':
          final url = call.arguments['url'] as String? ?? '';
          final cookies = (call.arguments['cookies'] as List?)?.cast<String>() ?? [];
          final host = Uri.tryParse(url)?.host ?? '';
          if (host.isNotEmpty && cookies.isNotEmpty) {
            cookiesMap[host] = cookies.join('; ');
          }
          return true;
        case 'solveCloudflare':
          final url = call.arguments['url'] as String? ?? '';
          if (onSolveCloudflare != null) {
            return await onSolveCloudflare!(url);
          }
          return false;
      }
      return null;
    });
  }

  static bool get isSupportedPlatform => true;

  static String? _cachedBridgePath;
  static String? _cachedToolsDirPath;
  static String? _cachedJreDirPath;
  static String _cachedVersion = '';
  static String _cachedReleaseTitle = '';
  static bool _hasLoadedMetadata = false;

  static Future<void> _initPathsAndLoadMetadata() async {
    _setupMethodCallHandler();
    if (_cachedBridgePath != null) return;
    try {
      final paths = RuntimePaths();
      _cachedBridgePath = await paths.bridgePath;
      _cachedToolsDirPath = (await paths.toolsDir).path;
      _cachedJreDirPath = (await paths.jreDir).path;

      await loadMetadata();
    } catch (e) {
      Logger.log("Error initializing paths: $e");
    }
  }

  static Future<void> loadMetadata() async {
    if (_cachedToolsDirPath == null) return;
    try {
      final metadataFile = File(p.join(_cachedToolsDirPath!, 'metadata.json'));
      if (await metadataFile.exists()) {
        final content = await metadataFile.readAsString();
        final data = jsonDecode(content);
        _cachedVersion = data['version'] ?? '';
        _cachedReleaseTitle = data['title'] ?? '';
      } else {
        _cachedVersion = getVal<String>('runtime_host_installed_version', defaultValue: '') ?? '';
        _cachedReleaseTitle = getVal<String>('runtime_host_installed_release_title', defaultValue: '') ?? '';
        
        if (_cachedVersion.isNotEmpty) {
          await metadataFile.writeAsString(jsonEncode({
            'version': _cachedVersion,
            'title': _cachedReleaseTitle,
          }));
        }
      }
    } catch (e) {
      Logger.log("Error loading metadata: $e");
    }
    _hasLoadedMetadata = true;
  }

  /// Setup the AnymeX Runtime Bridge (Android APK or Desktop JRE/JAR).
  /// This handles downloading, tracking progress, and initialization.
  /// Set [force] to true to re-download the Bridge JAR/APK (useful for updates).
  /// Note: The JRE is only downloaded if missing, regardless of [force].
  static Future<BridgeChannelMetadata?> fetchChannelMetadata({bool isBeta = false}) {
    return RuntimeDownloader().fetchChannelMetadata(isBeta: isBeta);
  }

  static Future<void> setupRuntime({
    String? customDownloadUrl,
    bool force = false,
    String? localApkPath,
    bool isBeta = false,
  }) async {
    if (!isSupportedPlatform) return;
    await _initPathsAndLoadMetadata();
    await RuntimeDownloader().setupRuntime(
      customUrl: customDownloadUrl,
      force: force,
      localApkPath: localApkPath,
      isBeta: isBeta,
    );
  }

  static Future<String> _persistLocalApk(String sourcePath) async {
    final targetPath = await RuntimePaths().bridgePath;
    if (sourcePath == targetPath) return targetPath;
    final targetFile = File(targetPath);
    if (!await targetFile.parent.exists()) {
      await targetFile.parent.create(recursive: true);
    }
    await File(sourcePath).copy(targetPath);
    return targetPath;
  }

  static Future<bool> useLocalApk(String path) async {
    if (!Platform.isAndroid) return false;
    final exists = await File(path).exists();
    if (!exists) {
      Logger.log("useLocalApk: File does not exist at $path");
      return false;
    }

    String targetPath = path;
    try {
      targetPath = await _persistLocalApk(path);
    } catch (e) {
      Logger.log('Failed to persist local runtime APK: $e');
    }

    try {
      setVal('runtime_host_path', targetPath);
    } catch (e) {
      Logger.log('Failed to save runtime host APK path to KvStore: $e');
    }

    return await loadAnymeXRuntimeHost(targetPath);
  }

  /// Checks if the runtime files already exist and initializes the bridge if they do.
  /// Call this on app startup to auto-load the bridge.
  static Future<void> checkAndInitialize() async {
    if (!isSupportedPlatform) return;
    await _initPathsAndLoadMetadata();

    final paths = RuntimePaths();

    String? savedPath;
    try {
      savedPath = getVal<String>('runtime_host_path');
    } catch (_) {}

    final defaultBridgePath = await paths.bridgePath;
    var bridgePath = (savedPath != null && await File(savedPath).exists())
        ? savedPath
        : defaultBridgePath;

    if (Platform.isAndroid &&
        bridgePath != defaultBridgePath &&
        bridgePath.contains('/cache/')) {
      try {
        bridgePath = await _persistLocalApk(bridgePath);
        setVal('runtime_host_path', bridgePath);
      } catch (e) {
        Logger.log('Failed to migrate cached runtime APK: $e');
      }
    }

    final bridgeFile = File(bridgePath);
    if (!Platform.isAndroid && !Platform.isIOS) {
      await syncBundledDesktopBridge(bridgePath);
      await RuntimeDownloader.applyPendingBridgeUpdate(bridgePath);
    }

    bool exists = await bridgeFile.exists();

    if (Platform.isAndroid && exists) {
      final isValid = await RuntimeDownloader.isValidZip(bridgeFile, minBytes: 5 * 1024 * 1024);
      if (!isValid) {
        exists = false;
        try {
          await bridgeFile.delete();
        } catch (_) {}
        if (savedPath != null && savedPath == bridgePath) {
          try {
            setVal('runtime_host_path', '');
          } catch (_) {}
        }
      }
    }

    if (!Platform.isAndroid && !Platform.isIOS) {
      final jreDir = await paths.jreDir;
      exists = exists && await jreDir.exists();
    }

    if (exists) {
      if (Platform.isAndroid) {
        final isLoaded = await loadAnymeXRuntimeHost(bridgePath);
        if (!isLoaded && bridgePath.endsWith('anymex_runtime_host.apk')) {
          try {
            if (await bridgeFile.exists()) await bridgeFile.delete();
          } catch (_) {}
          try {
            setVal('runtime_host_path', '');
          } catch (_) {}
        }
      } else {
        controller.setReady(true);
      }
      Logger.log(
          "AnymeX Bridge auto-detected and initialized from: $bridgePath");
    }
  }

  static RuntimeController get controller => RuntimeController.it;

  static Completer<bool>? _loadCompleter;

  static Future<bool> loadAnymeXRuntimeHost(String apkPath,
      {Map<String, dynamic>? settings}) async {
    if (!Platform.isAndroid) return false;

    if (_loadCompleter != null) {
      Logger.log("AnymeX Bridge is already loading, waiting for completion...");
      return _loadCompleter!.future;
    }

    _loadCompleter = Completer<bool>();

    final finalSettings = settings ?? {};

    try {
      final result =
          await _channel.invokeMethod<bool>('loadAnymeXRuntimeHost', {
        'path': apkPath,
        'settings': finalSettings,
      });
      final bool isLoaded = result ?? false;

      if (isLoaded) {
        try {
          setVal('runtime_host_path', apkPath);
        } catch (e) {
          Logger.log('Failed to save runtime host APK path to KvStore: $e');
        }
        controller.setReady(true);
      } else {
        if (apkPath.endsWith('anymex_runtime_host.apk')) {
          try {
            final f = File(apkPath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      }

      _loadCompleter!.complete(isLoaded);
      return isLoaded;
    } catch (e) {
      print('Failed to load Runtime Host APK from $apkPath: $e');
      if (apkPath.endsWith('anymex_runtime_host.apk')) {
        try {
          final f = File(apkPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      _loadCompleter?.complete(false);
      return false;
    } finally {
      _loadCompleter = null;
    }
  }

  /// Checks if the AnymeXBridgeHost is already loaded into memory.
  static Future<bool> isLoaded() async {
    if (Platform.isAndroid) {
      try {
        final result = await _channel.invokeMethod<bool>('isLoaded');
        final loaded = result ?? false;
        if (loaded && !controller.isReady.value) {
          controller.setReady(true);
        }
        return loaded;
      } catch (e) {
        return false;
      }
    }
    return controller.isReady.value;
  }

  /// Cancels an active request in the Runtime Host using its [token].
  static Future<bool> cancelRequest(String token) async {
    if (Platform.isAndroid) {
      try {
        final result = await _channel.invokeMethod<bool>('cancelRequest', {
          'token': token,
        });
        return result ?? false;
      } catch (e) {
        print('Failed to cancel request for token $token: $e');
        return false;
      }
    } else {
      return await BridgeDispatcher().cancelRequest(token);
    }
  }

  static Future<void> syncBundledDesktopBridge(String targetBridgePath) async {
    if (!Platform.isMacOS) return;
    try {
      final resourcesDir = p.normalize(
        p.join(p.dirname(Platform.resolvedExecutable), '..', 'Resources'),
      );
      final bundledJar = File(p.join(resourcesDir, 'anymex_desktop_runtime.jar'));
      if (!await bundledJar.exists()) return;
      if (!await RuntimeDownloader.isValidZip(bundledJar, minBytes: 1024 * 1024)) {
        return;
      }

      final bundledShaFile = File(p.join(resourcesDir, 'anymex_desktop_runtime.sha256'));
      String bundledMarker;
      if (await bundledShaFile.exists()) {
        bundledMarker = (await bundledShaFile.readAsString()).trim().split(RegExp(r'\s+')).first;
      } else {
        final stat = await bundledJar.stat();
        bundledMarker = '${stat.size}_${stat.modified.millisecondsSinceEpoch}';
      }

      final targetFile = File(targetBridgePath);
      final markerFile = File(p.join(p.dirname(targetBridgePath), '.bundled_bridge_sha256'));
      final installedMarker = await markerFile.exists()
          ? (await markerFile.readAsString()).trim()
          : '';

      if (await targetFile.exists() && installedMarker == bundledMarker) {
        return;
      }

      await targetFile.parent.create(recursive: true);
      final tmpFile = File('$targetBridgePath.bundled.tmp');
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
      await bundledJar.copy(tmpFile.path);
      await tmpFile.rename(targetBridgePath);
      await markerFile.writeAsString(bundledMarker);

      final metadataFile = File(p.join(p.dirname(targetBridgePath), 'metadata.json'));
      if (!await metadataFile.exists()) {
        await metadataFile.writeAsString(jsonEncode({
          'version': 'bundled',
          'title': 'Bundled Desktop Runtime',
        }));
      }
      Logger.log('Updated desktop runtime bridge JAR from app bundle ($bundledMarker)');
    } catch (e) {
      Logger.log('syncBundledDesktopBridge skipped: $e');
    }
  }

  /// Replays any cached cookies and User-Agents into the running bridge.
  /// Uses `onlyIfNewer: true` / `onlyIfMissing: true` so startup replay never
  /// clobbers fresher cookies persisted on disk by OkHttp inside the sidecar.
  static Future<void> replayCachedNetworkStateToBridge() async {
    if (!isSupportedPlatform) return;
    if (!Platform.isAndroid && !BridgeDispatcher().isInitialized) return;

    for (final entry in Map<String, String>.from(userAgentMap).entries) {
      final host = entry.key;
      final ua = entry.value;
      if (ua.isEmpty) continue;
      final url = host == 'default' ? '' : 'https://$host';
      try {
        if (Platform.isAndroid) {
          await _channel.invokeMethod<void>('setUserAgent', {
            'url': url,
            'userAgent': ua,
          });
        } else {
          await BridgeDispatcher().invokeMethod('setUserAgent', {
            'url': url,
            'userAgent': ua,
            'onlyIfMissing': true,
          });
        }
      } catch (e) {
        Logger.log('replay setUserAgent ($host) failed: $e');
      }
    }

    final hosts = <String>{
      ...cookiesMap.keys,
      ...structuredCookiesMap.keys,
    };
    for (final host in hosts) {
      final cookieString = cookiesMap[host] ?? '';
      final structured = structuredCookiesMap[host];
      if (cookieString.isEmpty && (structured == null || structured.isEmpty)) {
        continue;
      }
      final url = 'https://$host';
      try {
        if (Platform.isAndroid) {
          await _channel.invokeMethod<void>('setCookies', {
            'url': url,
            'cookieString': cookieString,
          });
        } else {
          await BridgeDispatcher().invokeMethod('setCookies', {
            'url': url,
            'cookieString': cookieString,
            if (structured != null && structured.isNotEmpty)
              'cookies': structured,
            'onlyIfNewer': true,
          });
        }
      } catch (e) {
        Logger.log('replay setCookies ($host) failed: $e');
      }
    }
  }

  static String _mergeCookieStrings(String existing, String incoming) {
    final map = <String, String>{};
    void parse(String raw) {
      for (final part in raw.split(';')) {
        final trimmed = part.trim();
        if (trimmed.isEmpty) continue;
        final eq = trimmed.indexOf('=');
        if (eq <= 0) continue;
        final name = trimmed.substring(0, eq).trim();
        final value = trimmed.substring(eq + 1).trim();
        if (name.isNotEmpty) map[name] = value;
      }
    }

    if (existing.isNotEmpty) parse(existing);
    if (incoming.isNotEmpty) parse(incoming);
    return map.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  static List<Map<String, dynamic>> _mergeStructuredCookies(
    List<Map<String, dynamic>> existing,
    List<Map<String, dynamic>> incoming,
  ) {
    final merged = <String, Map<String, dynamic>>{};
    String keyFor(Map<String, dynamic> c) {
      final d = (c['domain']?.toString() ?? '')
          .trim()
          .toLowerCase()
          .replaceFirst(RegExp(r'^\.'), '');
      final p = c['path']?.toString() ?? '/';
      final n = c['name']?.toString().trim() ?? '';
      return '$d|$p|$n';
    }

    for (final c in existing) {
      final k = keyFor(c);
      if (!k.endsWith('|')) merged[k] = Map<String, dynamic>.from(c);
    }
    for (final c in incoming) {
      final k = keyFor(c);
      if (!k.endsWith('|')) merged[k] = Map<String, dynamic>.from(c);
    }
    return merged.values.toList();
  }

  /// Pushes a set of cookies for the given [url] into the native OkHttp
  /// CookieJar used by all extensions (Aniyomi, CloudStream, Kotatsu).
  /// [url]          – origin URL the cookies belong to.
  /// [cookieString] – the raw `Set-Cookie` / `Cookie` header string.
  /// [cookies]      – optional structured cookie metadata preserving domain,
  ///                  path, secure, httpOnly, and expiry attributes.
  /// [onlyIfNewer]  – when `true`, avoids overwriting fresher cookies already
  ///                  held by the desktop sidecar (e.g. during startup replay).
  static Future<void> setCookies(
    String url,
    String cookieString, {
    List<Map<String, dynamic>>? cookies,
    bool onlyIfNewer = false,
  }) async {
    try {
      final host = Uri.parse(url).host.toLowerCase();
      if (host.isNotEmpty) {
        if (cookieString.isNotEmpty) {
          cookiesMap[host] = _mergeCookieStrings(
            cookiesMap[host] ?? '',
            cookieString,
          );
        }
        if (cookies != null && cookies.isNotEmpty) {
          structuredCookiesMap[host] = _mergeStructuredCookies(
            structuredCookiesMap[host] ?? const [],
            cookies,
          );
        }
      }
    } catch (_) {}
    if (!isSupportedPlatform) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('setCookies', {
          'url': url,
          'cookieString': cookieString,
        });
      } catch (e) {
        Logger.log('setCookies failed: $e');
      }
    } else {
      if (!BridgeDispatcher().isInitialized) return;
      try {
        await BridgeDispatcher().invokeMethod('setCookies', {
          'url': url,
          'cookieString': cookieString,
          if (cookies != null && cookies.isNotEmpty) 'cookies': cookies,
          if (onlyIfNewer) 'onlyIfNewer': true,
        });
      } catch (e) {
        Logger.log('setCookies (desktop) failed: $e');
      }
    }
  }

  /// Fetches persisted cookies and User-Agents currently held by the desktop
  /// runtime bridge (including any `Set-Cookie` rotations captured by OkHttp).
  static Future<Map<String, dynamic>?> getNetworkState() async {
    if (!isSupportedPlatform || Platform.isAndroid || Platform.isIOS) {
      return null;
    }
    if (!BridgeDispatcher().isInitialized) return null;
    try {
      final res = await BridgeDispatcher().invokeMethod('getNetworkState', {});
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
      if (res is String && res.isNotEmpty) {
        final decoded = jsonDecode(res);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      }
    } catch (e) {
      Logger.log('getNetworkState (desktop) failed: $e');
    }
    return null;
  }

  /// Evicts idle OkHttp connection pools and clears cached DNS family state in
  /// the desktop sidecar (used when the host network/VPN changes or wakes).
  static Future<bool> resetNetworkConnections() async {
    if (!isSupportedPlatform || Platform.isAndroid || Platform.isIOS) {
      return false;
    }
    if (!BridgeDispatcher().isInitialized) return false;
    try {
      final res = await BridgeDispatcher()
          .invokeMethod('resetNetworkConnections', {});
      return res == 'ok' || res == true;
    } catch (e) {
      Logger.log('resetNetworkConnections (desktop) failed: $e');
      return false;
    }
  }

  /// Updates the User-Agent that all extensions will use when making requests
  /// to the given [url]'s domain.
  /// [url]       – origin URL whose domain this UA should apply to (or empty for default).
  /// [userAgent] – the User-Agent string captured from the WebView solve.
  static Future<void> setUserAgent(
    String url,
    String userAgent, {
    bool onlyIfMissing = false,
  }) async {
    try {
      if (url.isEmpty) {
        if (!onlyIfMissing || (userAgentMap['default']?.isEmpty ?? true)) {
          userAgentMap['default'] = userAgent;
        }
      } else {
        final host = Uri.parse(url).host.toLowerCase();
        if (host.isNotEmpty) {
          if (!onlyIfMissing || (userAgentMap[host]?.isEmpty ?? true)) {
            userAgentMap[host] = userAgent;
          }
          final bare = host.replaceFirst(RegExp(r'^www\.'), '');
          if (bare != host && bare.contains('.')) {
            if (!onlyIfMissing || (userAgentMap[bare]?.isEmpty ?? true)) {
              userAgentMap[bare] = userAgent;
            }
          }
        }
      }
    } catch (_) {}
    if (!isSupportedPlatform) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('setUserAgent', {
          'url': url,
          'userAgent': userAgent,
        });
      } catch (e) {
        Logger.log('setUserAgent failed: $e');
      }
    } else {
      if (!BridgeDispatcher().isInitialized) return;
      try {
        await BridgeDispatcher().invokeMethod('setUserAgent', {
          'url': url,
          'userAgent': userAgent,
          if (onlyIfMissing) 'onlyIfMissing': true,
        });
      } catch (e) {
        Logger.log('setUserAgent (desktop) failed: $e');
      }
    }
  }

  static Future<bool> setDns({
    String mode = 'system',
    String? url,
    String? ip,
  }) async {
    if (!isSupportedPlatform) return false;
    if (Platform.isAndroid) {
      try {
        final res = await _channel.invokeMethod<bool>('setDns', {
          'mode': mode,
          if (url != null) 'url': url,
          if (ip != null) 'ip': ip,
        });
        return res ?? false;
      } catch (e) {
        Logger.log('setDns failed: $e');
        return false;
      }
    } else {
      try {
        final res = await BridgeDispatcher().invokeMethod('setDns', {
          'mode': mode,
          if (url != null) 'url': url,
          if (ip != null) 'ip': ip,
        });
        return res == 'ok' || res == true;
      } catch (e) {
        Logger.log('setDns (desktop) failed: $e');
        return false;
      }
    }
  }

  static Future<void> clearCookies([String? url]) async {
    try {
      if (url != null && url.isNotEmpty) {
        final host = Uri.parse(url).host.toLowerCase();
        if (host.isNotEmpty) {
          cookiesMap.remove(host);
          cookiesMap.remove(host.replaceFirst('www.', ''));
          structuredCookiesMap.remove(host);
          structuredCookiesMap.remove(host.replaceFirst('www.', ''));
          userAgentMap.remove(host);
          userAgentMap.remove(host.replaceFirst('www.', ''));
        }
      } else {
        cookiesMap.clear();
        structuredCookiesMap.clear();
        userAgentMap.clear();
      }
    } catch (_) {}
    if (!isSupportedPlatform) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('clearCookies', {'url': url});
      } catch (e) {
        Logger.log('clearCookies failed: $e');
      }
    } else {
      if (!BridgeDispatcher().isInitialized) return;
      try {
        await BridgeDispatcher().invokeMethod('clearCookies', {'url': url});
      } catch (e) {
        Logger.log('clearCookies (desktop) failed: $e');
      }
    }
  }

  static Future<void> clearCache() async {
    if (!isSupportedPlatform) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>('clearCache');
      } catch (e) {
        Logger.log('clearCache failed: $e');
      }
    }
  }

  static const _aniyomiChannel = MethodChannel('aniyomiExtensionBridge');

  static final Map<String, Uint8List> _imageBytesCache = {};
  static final _imageSemaphore = _SimpleSemaphore(3);

  static Future<Uint8List?> getImageBytes(
      String sourceId, bool isAnime, String url) async {
    if (sourceId.isEmpty || sourceId == 'N/A' || url.isEmpty) return null;
    if (_imageBytesCache.containsKey(url)) {
      return _imageBytesCache[url]!;
    }
    if (!isSupportedPlatform) return null;
    await _imageSemaphore.acquire();
    try {
      Uint8List? bytes;
      if (Platform.isAndroid) {
        try {
          final result = await _aniyomiChannel.invokeMethod<Uint8List>('getImageBytes', {
            'sourceId': sourceId,
            'isAnime': isAnime,
            'url': url,
          });
          bytes = result;
        } catch (e) {
          Logger.log('getImageBytes failed: $e');
        }
      } else {
        try {
          final result = await BridgeDispatcher().invokeMethod('getImageBytes', {
            'sourceId': sourceId,
            'isAnime': isAnime,
            'url': url,
          });
          if (result != null) {
            bytes = Uint8List.fromList(List<int>.from(result));
          }
        } catch (e) {
          Logger.log('getImageBytes (desktop) failed: $e');
        }
      }
      if (bytes != null) {
        if (_imageBytesCache.length >= 150) {
          _imageBytesCache.remove(_imageBytesCache.keys.first);
        }
        _imageBytesCache[url] = bytes;
      }
      return bytes;
    } finally {
      _imageSemaphore.release();
    }
  }



  static String get installedVersion {
    if (!isPluginInstalled) return '';
    return _cachedVersion;
  }

  static String get installedReleaseTitle {
    if (!isPluginInstalled) return '';
    return _cachedReleaseTitle;
  }

  static bool get isPluginInstalled {
    if (_cachedBridgePath == null) return false;
    final bridgeFile = File(_cachedBridgePath!);
    if (!bridgeFile.existsSync()) return false;

    if (!Platform.isAndroid && !Platform.isIOS && _cachedJreDirPath != null) {
      final jreDir = Directory(_cachedJreDirPath!);
      if (!jreDir.existsSync()) return false;
    }

    if (_cachedToolsDirPath != null) {
      final metadataFile = File(p.join(_cachedToolsDirPath!, 'metadata.json'));
      if (!metadataFile.existsSync()) return false;
    }

    return _cachedVersion.isNotEmpty;
  }

  static void setInstalledRelease(String version, String title) {
    _cachedVersion = version;
    _cachedReleaseTitle = title;

    setVal('runtime_host_installed_version', version);
    setVal('runtime_host_installed_release_title', title);

    if (_cachedToolsDirPath != null) {
      try {
        final metadataFile = File(p.join(_cachedToolsDirPath!, 'metadata.json'));
        metadataFile.writeAsStringSync(jsonEncode({
          'version': version,
          'title': title,
        }));
      } catch (e) {
        Logger.log("Failed to write metadata.json: $e");
      }
    }
  }

  static Future<void> clearJvmCrashProtection() async {
    await EmbeddedJvmBridge.clearCrashFlag();
  }

  static Future<bool> isLoadedFromStorage() async {
    if (!Platform.isAndroid) return false;
    final savedPath = getVal<String>('runtime_host_path');
    if (savedPath == null || savedPath.isEmpty) return false;
    final defaultPath = await RuntimePaths().bridgePath;
    return savedPath != defaultPath;
  }
}

class _SimpleSemaphore {
  final int maxConcurrent;
  int _current = 0;
  final List<Completer<void>> _queue = [];

  _SimpleSemaphore(this.maxConcurrent);

  Future<void> acquire() async {
    if (_current < maxConcurrent) {
      _current++;
      return;
    }
    final completer = Completer<void>();
    _queue.add(completer);
    await completer.future;
  }

  void release() {
    if (_queue.isNotEmpty) {
      final next = _queue.removeAt(0);
      next.complete();
    } else {
      _current--;
    }
  }
}
