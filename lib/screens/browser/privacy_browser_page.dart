import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/screens/browser/widgets/site_info_popover.dart';
import 'package:anymex/screens/browser/widgets/translate_web_sheet.dart';
import 'package:anymex/screens/browser/widgets/ublock_shield_sheet.dart';
import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/native_browser_privacy_bridge.dart';
import 'package:anymex/services/browser/privacy_shield_scripts.dart';
import 'package:anymex/services/browser/ublock_engine.dart';
import 'package:anymex/services/browser/web_translator_service.dart';
import 'package:anymex/services/image_search/image_search_service.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/liquid_glass.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_all/webview_all.dart';

class _BrowserTab {
  _BrowserTab({
    required this.id,
    required this.isPrivate,
    required this.sessionSeed,
    this.url = '',
    this.title = 'New Tab',
    this.isNewTabPage = true,
  });

  final String id;
  final bool isPrivate;
  final int sessionSeed;

  WebViewSession? privateSession;
  WebViewController? controller;
  WebViewCookieManager? cookieManager;
  WebViewDataManager? dataManager;
  String? userScriptId;

  String url;
  String title;
  bool isNewTabPage;
  bool isLoading = false;
  double progress = 0.0;
  bool canGoBack = false;
  bool canGoForward = false;
  bool isMuted = false;
  double pageZoom = 1.0;
  bool zapperActive = false;
  bool isChallengeActive = false;
  bool initialLoad = true;
  bool synced = false;
  String? initialClearance;

  // Per-tab Web Page Translation state
  int translateSessionId = 0;
  bool isTranslating = false;
  bool isTranslated = false;
  bool translateSilentEmpty = false;
  String? translatedTargetLang;
  String? detectedSourceLang;
  int translatedNodeCount = 0;
  int totalTranslateNodes = 0;
  int activeTranslateJobs = 0;
  Timer? spaTranslateTimer;
  final List<({int sessionId, List<({int id, String text})> items})>
      pendingTranslateBatches = [];

  int blockedCount = 0;
  final List<BlockedRequestEvent> blockedLog = [];
  final Set<String> visitedUrls = <String>{};
  final Set<String> httpFallbackHosts = <String>{};

  Uri? get parsedUri => url.isEmpty ? null : Uri.tryParse(url);
  String get displayHost {
    final u = parsedUri;
    if (u != null && u.host.isNotEmpty) return u.host;
    return url;
  }

  bool get isHttps => parsedUri?.scheme.toLowerCase() == 'https';
}

/// Full built-in multi-tab Privacy Browser with uBlock Origin content blocking,
/// Max Privacy anti-fingerprinting shields, private ephemeral tabs, find in
/// page, bookmarks, zoom, and seamless Cloudflare / login cookie sync back to
/// AnymeX extensions.
class PrivacyBrowserPage extends StatefulWidget {
  const PrivacyBrowserPage({
    super.key,
    this.initialUrl,
    this.autoCloseOnClearance = false,
    this.startPrivate = false,
    this.uploadImageBytes,
    this.uploadImageName,
    this.uploadEngine,
  });

  final String? initialUrl;

  /// When `true` (used by automated `AnymeXRuntimeBridge.onSolveCloudflare`),
  /// the browser automatically pops with `true` once a fresh `cf_clearance`
  /// cookie is captured and the challenge page clears. When `false`, solving
  /// Cloudflare syncs cookies and shows a toast while keeping the browser open.
  final bool autoCloseOnClearance;

  final bool startPrivate;

  /// Optional local image payload to auto-attach into a reverse-image-search
  /// engine page once it finishes loading (no third-party image host needed).
  final Uint8List? uploadImageBytes;
  final String? uploadImageName;
  final ReverseImageEngine? uploadEngine;

  @override
  State<PrivacyBrowserPage> createState() => _PrivacyBrowserPageState();
}

class _PrivacyBrowserPageState extends State<PrivacyBrowserPage> {
  final List<_BrowserTab> _tabs = [];
  int _activeIndex = 0;
  int _tabCounter = 0;
  bool _didInjectImageUpload = false;
  int _sessionBlockedCount = 0;
  bool _isClosing = false;
  bool _anySynced = false;

  late BrowserPrivacySettings _settings;
  UblockCompiledSnapshot? _snapshot;

  final TextEditingController _urlController = TextEditingController();
  final FocusNode _urlFocusNode = FocusNode();
  final GlobalKey _lockIconKey = GlobalKey();
  bool _urlEditing = false;

  VoidCallback? _removeNavStateListener;

  bool _showFindBar = false;
  final TextEditingController _findController = TextEditingController();
  final FocusNode _findFocusNode = FocusNode();
  WebViewFindResult? _lastFindResult;

  final TextEditingController _startSearchController = TextEditingController();

  _BrowserTab get _activeTab => _tabs[_activeIndex];

  @override
  void initState() {
    super.initState();
    _settings = BrowserPrivacySettings.load();
    _urlFocusNode.addListener(_onUrlFocusChange);
    _removeNavStateListener =
        NativeBrowserPrivacyBridge.addNavigationStateListener(
      _onNativeNavigationStateChanged,
    );
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final initialUrl = (widget.initialUrl ?? '').trim();
    final isPrivate = widget.startPrivate ||
        (initialUrl.isEmpty && _settings.privateTabsByDefault);

    // Create the first tab synchronously so build() always has a valid tab.
    final firstTab = _BrowserTab(
      id: 'tab_${++_tabCounter}',
      isPrivate: isPrivate,
      sessionSeed: Random.secure().nextInt(1 << 24),
      url: initialUrl,
      title: initialUrl.isEmpty ? 'Private Start' : _hostFromUrl(initialUrl),
      isNewTabPage: initialUrl.isEmpty,
    );
    _tabs.add(firstTab);
    _syncAddressBarToActiveTab();

    // Compile uBlock Origin filter lists (uses instant bundled core + cached lists).
    _snapshot = await UblockEngine.instance.ensureCompiled(_settings);
    if (!mounted) return;
    setState(() {});

    if (initialUrl.isNotEmpty) {
      await _initAndLoadTab(firstTab, initialUrl);
    }
  }

  @override
  void dispose() {
    _removeNavStateListener?.call();
    _removeNavStateListener = null;
    _urlFocusNode.removeListener(_onUrlFocusChange);
    _urlFocusNode.dispose();
    _urlController.dispose();
    _findController.dispose();
    _findFocusNode.dispose();
    _startSearchController.dispose();
    for (final tab in _tabs) {
      _disposeTabResources(tab);
    }
    super.dispose();
  }

  void _disposeTabResources(_BrowserTab tab) {
    tab.spaTranslateTimer?.cancel();
    tab.spaTranslateTimer = null;
    final ctrl = tab.controller;
    if (ctrl != null && Platform.isMacOS) {
      unawaited(NativeBrowserPrivacyBridge.stopObservingNavigationState(ctrl));
      unawaited(NativeBrowserPrivacyBridge.detachRuleLists(ctrl));
    }
    final session = tab.privateSession;
    tab.privateSession = null;
    if (session != null && !session.isClosed) {
      unawaited(session.close());
    }
  }

  void _onNativeNavigationStateChanged(
    int webViewId,
    NativeNavigationState state,
  ) {
    if (!mounted) return;
    _BrowserTab? target;
    for (final tab in _tabs) {
      final ctrl = tab.controller;
      if (ctrl != null &&
          NativeBrowserPrivacyBridge.extractWebViewId(ctrl) == webViewId) {
        target = tab;
        break;
      }
    }
    if (target == null) return;

    var changed = false;
    if (target.canGoBack != state.canGoBack) {
      target.canGoBack = state.canGoBack;
      changed = true;
    }
    if (target.canGoForward != state.canGoForward) {
      target.canGoForward = state.canGoForward;
      changed = true;
    }
    final prevUrl = target.url;
    if (state.url.isNotEmpty && state.url != target.url) {
      target.url = state.url;
      _recordUrl(target, state.url);
      changed = true;
    }
    if (state.title.trim().isNotEmpty && state.title.trim() != target.title) {
      target.title = state.title.trim();
      changed = true;
    }

    if (state.url.isNotEmpty &&
        state.url != prevUrl &&
        !target.isLoading &&
        _shouldAutoTranslateTab(target)) {
      _scheduleSpaTranslation(target);
    }

    if (changed && mounted) {
      setState(() {});
      if (_activeTab.id == target.id) {
        _syncAddressBarToActiveTab();
      }
    }
  }

  Future<void> _refreshTabNavigationState(_BrowserTab tab) async {
    final ctrl = tab.controller;
    if (ctrl == null) return;
    bool back = tab.canGoBack;
    bool forward = tab.canGoForward;
    String? latestUrl;
    String? latestTitle;

    if (NativeBrowserPrivacyBridge.isMacOsSupported) {
      final native = await NativeBrowserPrivacyBridge.getNavigationState(ctrl);
      if (native != null) {
        back = native.canGoBack;
        forward = native.canGoForward;
        if (native.url.isNotEmpty) latestUrl = native.url;
        if (native.title.trim().isNotEmpty) latestTitle = native.title.trim();
      } else {
        try {
          back = await ctrl.canGoBack();
          forward = await ctrl.canGoForward();
        } catch (_) {}
      }
    } else {
      try {
        back = await ctrl.canGoBack();
        forward = await ctrl.canGoForward();
      } catch (_) {}
    }

    if (!mounted) return;
    var changed = false;
    if (tab.canGoBack != back) {
      tab.canGoBack = back;
      changed = true;
    }
    if (tab.canGoForward != forward) {
      tab.canGoForward = forward;
      changed = true;
    }
    if (latestUrl != null && latestUrl != tab.url) {
      tab.url = latestUrl;
      _recordUrl(tab, latestUrl);
      changed = true;
    }
    if (latestTitle != null && latestTitle != tab.title) {
      tab.title = latestTitle;
      changed = true;
    }
    if (changed) {
      setState(() {});
      if (_activeTab.id == tab.id) {
        _syncAddressBarToActiveTab();
      }
    }
  }

  bool _tabCanGoBack(_BrowserTab tab) {
    if (tab.isNewTabPage) {
      return tab.controller != null && tab.url.isNotEmpty;
    }
    return tab.canGoBack;
  }

  bool _tabCanGoForward(_BrowserTab tab) {
    if (tab.isNewTabPage) return false;
    return tab.canGoForward;
  }

  Future<void> _goBack(_BrowserTab tab) async {
    if (tab.isNewTabPage) {
      if (tab.controller != null && tab.url.isNotEmpty) {
        setState(() {
          tab.isNewTabPage = false;
          _syncAddressBarToActiveTab();
        });
        await _refreshTabNavigationState(tab);
      }
      return;
    }
    final ctrl = tab.controller;
    if (ctrl == null) return;
    try {
      await ctrl.goBack();
    } catch (_) {
      await NativeBrowserPrivacyBridge.goBack(ctrl);
    }
    await _refreshTabNavigationState(tab);
    Future.delayed(const Duration(milliseconds: 220), () {
      if (mounted && _tabs.contains(tab)) {
        unawaited(_refreshTabNavigationState(tab));
      }
    });
  }

  Future<void> _goForward(_BrowserTab tab) async {
    if (tab.isNewTabPage) return;
    final ctrl = tab.controller;
    if (ctrl == null) return;
    try {
      await ctrl.goForward();
    } catch (_) {
      await NativeBrowserPrivacyBridge.goForward(ctrl);
    }
    await _refreshTabNavigationState(tab);
    Future.delayed(const Duration(milliseconds: 220), () {
      if (mounted && _tabs.contains(tab)) {
        unawaited(_refreshTabNavigationState(tab));
      }
    });
  }

  void _onUrlFocusChange() {
    if (_urlFocusNode.hasFocus) {
      _urlEditing = true;
      _urlController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _urlController.text.length,
      );
    } else {
      _urlEditing = false;
      _syncAddressBarToActiveTab();
    }
  }

  void _syncAddressBarToActiveTab() {
    if (_tabs.isEmpty || _urlEditing) return;
    final url = _activeTab.isNewTabPage ? '' : _activeTab.url;
    if (_urlController.text != url) {
      _urlController.text = url;
    }
  }

  static String _hostFromUrl(String raw) {
    final u = Uri.tryParse(raw);
    if (u != null && u.host.isNotEmpty) return u.host;
    return raw.isEmpty ? 'New Tab' : raw;
  }

  void _recordUrl(_BrowserTab tab, String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return;
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      return;
    }
    tab.visitedUrls.add(parsed.toString());
  }

  void _recordBlocked(_BrowserTab tab, String url, String host, String category) {
    tab.blockedCount++;
    _sessionBlockedCount++;
    tab.blockedLog.add(
      BlockedRequestEvent(
        url: url,
        host: host,
        category: category,
        timestamp: DateTime.now(),
      ),
    );
    if (tab.blockedLog.length > 200) {
      tab.blockedLog.removeAt(0);
    }
    if (mounted) setState(() {});
  }

  String _resolveUserInputToUrl(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (!trimmed.contains(' ') &&
        (trimmed.contains('.') ||
            trimmed.startsWith('localhost') ||
            trimmed.startsWith('127.0.0.1'))) {
      final scheme = _settings.httpsOnlyUpgrade &&
              !trimmed.startsWith('localhost') &&
              !trimmed.startsWith('127.0.0.1')
          ? 'https://'
          : 'http://';
      return '$scheme$trimmed';
    }
    return _settings.searchEngine.buildSearchUrl(trimmed);
  }

  Future<void> _createNewTab({
    String? initialUrl,
    bool? isPrivate,
    bool switchToTab = true,
  }) async {
    final private = isPrivate ?? _settings.privateTabsByDefault;
    final url = (initialUrl ?? '').trim();
    final tab = _BrowserTab(
      id: 'tab_${++_tabCounter}',
      isPrivate: private,
      sessionSeed: Random.secure().nextInt(1 << 24),
      url: url,
      title: url.isEmpty
          ? (private ? 'Private Tab' : 'New Tab')
          : _hostFromUrl(url),
      isNewTabPage: url.isEmpty,
    );
    setState(() {
      _tabs.add(tab);
      if (switchToTab) {
        _activeIndex = _tabs.length - 1;
        _syncAddressBarToActiveTab();
      }
    });
    if (url.isNotEmpty) {
      await _initAndLoadTab(tab, url);
    } else if (switchToTab) {
      _urlFocusNode.requestFocus();
    }
  }

  Future<void> _closeTabAt(int index) async {
    if (_tabs.length <= 1) {
      await _onClosePressed();
      return;
    }
    final closing = _tabs[index];
    setState(() {
      _tabs.removeAt(index);
      if (_activeIndex >= _tabs.length) {
        _activeIndex = _tabs.length - 1;
      } else if (_activeIndex > index) {
        _activeIndex--;
      }
      _syncAddressBarToActiveTab();
    });
    _disposeTabResources(closing);
  }

  Future<void> _initAndLoadTab(_BrowserTab tab, String rawUrl) async {
    var targetUrl = _resolveUserInputToUrl(rawUrl);
    if (targetUrl.isEmpty) return;

    // Strip tracking params & upgrade HTTP -> HTTPS before initial load.
    var parsed = Uri.tryParse(targetUrl);
    if (parsed != null) {
      if (_settings.stripTrackingParams) {
        final cleaned = UblockEngine.stripTrackingParameters(parsed);
        if (cleaned != null) {
          _recordBlocked(tab, parsed.toString(), parsed.host, 'param');
          parsed = cleaned;
          targetUrl = parsed.toString();
        }
      }
      if (_settings.httpsOnlyUpgrade &&
          parsed.scheme == 'http' &&
          parsed.host != 'localhost' &&
          parsed.host != '127.0.0.1' &&
          !tab.httpFallbackHosts.contains(parsed.host.toLowerCase())) {
        parsed = parsed.replace(scheme: 'https');
        targetUrl = parsed.toString();
      }
    }

    tab.isNewTabPage = false;
    tab.url = targetUrl;
    tab.title = _hostFromUrl(targetUrl);
    tab.isLoading = true;
    tab.progress = 0.08;
    _recordUrl(tab, targetUrl);
    if (mounted) {
      setState(() {});
      _syncAddressBarToActiveTab();
    }

    if (tab.controller == null) {
      await _initializeControllerForTab(tab, initialUri: parsed);
    }

    final ctrl = tab.controller;
    if (ctrl == null || !mounted) return;
    if (parsed != null) {
      if (!tab.isPrivate && Get.isRegistered<NetworkManager>()) {
        try {
          final existing = await (tab.cookieManager ?? WebViewCookieManager())
              .getCookies(domain: Uri(scheme: parsed.scheme, host: parsed.host));
          await Get.find<NetworkManager>()
              .cookieManager
              .applyCookiesToWebViewForUri(
                parsed,
                existingNames: existing.map((c) => c.name).toSet(),
              );
        } catch (_) {}
      }
      await _initCookieBaseline(tab, parsed);
      await ctrl.loadRequest(parsed);
    }
  }

  Future<void> _initializeControllerForTab(
    _BrowserTab tab, {
    Uri? initialUri,
    WebViewController? preCreatedController,
  }) async {
    WebViewController controller;
    if (preCreatedController != null) {
      controller = preCreatedController;
      tab.cookieManager = WebViewCookieManager();
      tab.dataManager = WebViewDataManager();
    } else if (tab.isPrivate) {
      final session = await WebViewSession.create(
            mode: WebViewSessionMode.isolatedIncognito,
          ) ??
          await WebViewSession.create(mode: WebViewSessionMode.incognito);
      if (session != null) {
        tab.privateSession = session;
        controller = session.controller;
        tab.cookieManager = session.cookieManager;
        tab.dataManager = session.dataManager;
      } else {
        controller = WebViewController();
        tab.cookieManager = WebViewCookieManager();
        tab.dataManager = WebViewDataManager();
      }
    } else {
      controller = WebViewController();
      tab.cookieManager = WebViewCookieManager();
      tab.dataManager = WebViewDataManager();
    }

    tab.controller = controller;
    if (NativeBrowserPrivacyBridge.isMacOsSupported) {
      unawaited(NativeBrowserPrivacyBridge.observeNavigationState(controller));
    }
    try {
      await (controller.platform as dynamic).setOnCanGoBackChange(
        (bool canGoBack) {
          if (!mounted) return;
          if (tab.canGoBack != canGoBack) {
            tab.canGoBack = canGoBack;
            setState(() {});
          }
          unawaited(_refreshTabNavigationState(tab));
        },
      );
    } catch (_) {}
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);

    // JS channel for live uBlock telemetry and interactive Element Zapper.
    try {
      await controller.addJavaScriptChannel(
        'AnymeXShield',
        onMessageReceived: (msg) => _handleShieldMessage(tab, msg.message),
      );
    } catch (_) {}

    // JS channel for privacy-safe live Web Page Translation batches.
    try {
      await controller.addJavaScriptChannel(
        'AnymeXTranslate',
        onMessageReceived: (msg) => _handleTranslateMessage(tab, msg.message),
      );
    } catch (_) {}

    // Configure User-Agent: respect explicit user preset; when System Default
    // is active, let WKWebView keep its native UA so TLS/JS/UA always match
    // cleanly for Cloudflare and sync that exact UA back to OkHttp.
    final presetUa = _settings.userAgentPreset.userAgent;
    if (presetUa.isNotEmpty) {
      await controller.setUserAgent(presetUa);
    }

    await controller.setNavigationDelegate(
      NavigationDelegate(
        onPageStarted: (url) {
          _recordUrl(tab, url);
          tab.url = url;
          tab.isLoading = true;
          tab.progress = 0.1;
          tab.blockedCount = 0;
          tab.zapperActive = false;
          tab.spaTranslateTimer?.cancel();
          tab.spaTranslateTimer = null;
          _resetTabTranslationState(
            tab,
            keepActiveIndicator: _shouldAutoTranslateTab(tab),
          );
          unawaited(_refreshTabNavigationState(tab));
          if (mounted) {
            setState(() {});
            if (_activeTab.id == tab.id) _syncAddressBarToActiveTab();
          }
        },
        onProgress: (progress) {
          tab.progress = progress / 100.0;
          if (mounted && _activeTab.id == tab.id) setState(() {});
        },
        onUrlChange: (change) {
          final nextUrl = change.url;
          if (nextUrl != null && nextUrl.isNotEmpty) {
            final prevUrl = tab.url;
            tab.url = nextUrl;
            _recordUrl(tab, nextUrl);
            unawaited(_refreshTabNavigationState(tab));
            if (nextUrl != prevUrl &&
                !tab.isLoading &&
                _shouldAutoTranslateTab(tab)) {
              _scheduleSpaTranslation(tab);
            }
            if (mounted && _activeTab.id == tab.id) {
              setState(() {});
              _syncAddressBarToActiveTab();
            }
          }
        },
        onTitleChange: (title) {
          if (title.trim().isNotEmpty) {
            tab.title = title.trim();
            if (mounted) setState(() {});
          }
        },
        onWebResourceError: (error) async {
          if (error.isForMainFrame == true) {
            tab.isLoading = false;
            unawaited(_refreshTabNavigationState(tab));
            if (mounted) setState(() {});
          }
          // Graceful HTTPS-Only fallback if a host doesn't support HTTPS.
          final cur = tab.parsedUri;
          if (error.isForMainFrame == true &&
              _settings.httpsOnlyUpgrade &&
              cur != null &&
              cur.scheme == 'https' &&
              !tab.httpFallbackHosts.contains(cur.host.toLowerCase()) &&
              (error.errorType == WebResourceErrorType.connect ||
                  error.errorType == WebResourceErrorType.hostLookup ||
                  error.errorType == WebResourceErrorType.failedSslHandshake)) {
            tab.httpFallbackHosts.add(cur.host.toLowerCase());
            final fallback = cur.replace(scheme: 'http');
            snackBar('HTTPS unavailable for ${cur.host}; falling back to HTTP.');
            await controller.loadRequest(fallback);
          }
        },
        onNavigationRequest: (request) {
          final reqUri = Uri.tryParse(request.url);
          if (reqUri == null) return NavigationDecision.navigate;

          // Block non-http(s) external ad/tracker schemes cleanly.
          if (reqUri.scheme != 'http' &&
              reqUri.scheme != 'https' &&
              reqUri.scheme != 'about' &&
              reqUri.scheme != 'data' &&
              reqUri.scheme != 'blob') {
            _recordBlocked(tab, request.url, reqUri.host, 'scheme');
            return NavigationDecision.prevent;
          }

          final snap = _snapshot;
          if (_settings.ublockEnabled &&
              snap != null &&
              snap.shouldBlockUrl(
                reqUri,
                pageHost: tab.displayHost,
                pausedHosts: _settings.pausedHosts,
              )) {
            _recordBlocked(tab, request.url, reqUri.host, 'nav');
            return NavigationDecision.prevent;
          }

          // Strip tracking params on main-frame navigations.
          if (request.isMainFrame && _settings.stripTrackingParams) {
            final cleaned = UblockEngine.stripTrackingParameters(reqUri);
            if (cleaned != null && cleaned.toString() != request.url) {
              _recordBlocked(tab, request.url, reqUri.host, 'param');
              unawaited(controller.loadRequest(cleaned));
              return NavigationDecision.prevent;
            }
          }

          // Upgrade HTTP main-frame links to HTTPS when HTTPS-Only is active.
          if (request.isMainFrame &&
              _settings.httpsOnlyUpgrade &&
              reqUri.scheme == 'http' &&
              reqUri.host != 'localhost' &&
              reqUri.host != '127.0.0.1' &&
              !tab.httpFallbackHosts.contains(reqUri.host.toLowerCase())) {
            final upgraded = reqUri.replace(scheme: 'https');
            unawaited(controller.loadRequest(upgraded));
            return NavigationDecision.prevent;
          }

          _recordUrl(tab, request.url);
          return NavigationDecision.navigate;
        },
        onPageFinished: (url) async {
          _recordUrl(tab, url);
          tab.url = url;
          tab.isLoading = false;
          tab.progress = 1.0;

          await _refreshTabNavigationState(tab);
          try {
            final title = await controller.getTitle();
            if (title != null && title.trim().isNotEmpty) {
              tab.title = title.trim();
            }
          } catch (_) {}

          // Inject host-specific cosmetic CSS rules.
          await _injectHostCosmeticCss(tab);

          // Ensure Pure OLED Black web adaptation matches per-host preference.
          if (_settings.pureOledBlack) {
            await _applyOledToTabLive(tab);
          }

          // Check Cloudflare challenge state & sync cookies if cleared.
          final isChallenging = await _isChallengeActive(tab);
          tab.isChallengeActive = isChallenging;
          final cleared = await _syncCookiesAndUserAgent(tab);
          tab.initialLoad = false;

          // Auto-attach local image into reverse-image-search engine once ready.
          if (!isChallenging &&
              !_didInjectImageUpload &&
              widget.uploadImageBytes != null &&
              widget.uploadImageBytes!.isNotEmpty &&
              widget.uploadEngine != null &&
              tab.id == _tabs.first.id) {
            _didInjectImageUpload = true;
            final bytes = widget.uploadImageBytes!;
            final mime = ImageSearchService.detectMimeType(bytes);
            final ext = mime.split('/').last == 'jpeg' ? 'jpg' : mime.split('/').last;
            final filename = (widget.uploadImageName?.trim().isNotEmpty == true)
                ? widget.uploadImageName!.trim()
                : 'anymex_search.$ext';
            final script = ImageSearchService.buildAutoUploadScript(
              engine: widget.uploadEngine!,
              base64Image: base64Encode(bytes),
              filename: filename,
              mimeType: mime,
            );
            try {
              await controller.runJavaScript(script);
            } catch (_) {}
          }

          // Keep translation active across pages until manually turned off.
          if (!isChallenging && _shouldAutoTranslateTab(tab)) {
            unawaited(
              _startTranslateTab(
                tab,
                _settings.translateTargetLang,
                persistEnabled: false,
                silentEmpty: true,
              ),
            );
          }

          if (mounted) {
            setState(() {});
            if (_activeTab.id == tab.id) _syncAddressBarToActiveTab();
          }

          if (cleared && mounted) {
            setState(() {
              tab.synced = true;
              _anySynced = true;
            });
            snackBar(context.l10n.cloudflareChallengeSolved);
            if (widget.autoCloseOnClearance) {
              await Future.delayed(const Duration(milliseconds: 500));
              if (!mounted || _isClosing) return;
              _isClosing = true;
              Navigator.of(context).pop(true);
            }
          } else if (!tab.isPrivate && mounted && !_isClosing) {
            // macOS WKHTTPCookieStore can commit HttpOnly cf_clearance cookies
            // asynchronously shortly after didFinishNavigation. Perform one
            // follow-up capture so fresh clearance is always persisted.
            final scheduledUrl = tab.url;
            Future.delayed(const Duration(milliseconds: 450), () async {
              if (!mounted || _isClosing || !_tabs.contains(tab)) return;
              if (tab.url != scheduledUrl) return;
              try {
                final lateCleared = await _syncCookiesAndUserAgent(tab);
                if (lateCleared && mounted && !_isClosing) {
                  setState(() {
                    tab.synced = true;
                    _anySynced = true;
                  });
                  snackBar(context.l10n.cloudflareChallengeSolved);
                  if (widget.autoCloseOnClearance) {
                    await Future.delayed(const Duration(milliseconds: 400));
                    if (!mounted || _isClosing) return;
                    _isClosing = true;
                    Navigator.of(context).pop(true);
                  }
                }
              } catch (_) {}
            });
          }
        },
      ),
    );

    // Handle new-window / popup requests cleanly: block popunders, open safe
    // user-initiated links in a new browser tab.
    try {
      await controller.setPopupPolicy(
        _settings.blockPopups
            ? WebViewPopupWindowPolicy.deny
            : WebViewPopupWindowPolicy.platformDefault,
      );
      await controller.setNewWindowDelegate((req) async {
        final target = req.url;
        if (_settings.blockPopups) {
          if (req.isUserGesture == false) {
            _recordBlocked(
              tab,
              target?.toString() ?? 'about:blank',
              target?.host ?? 'popup',
              'popup',
            );
            return;
          }
          if (target != null &&
              _settings.ublockEnabled &&
              _snapshot != null &&
              _snapshot!.shouldBlockUrl(
                target,
                pageHost: tab.displayHost,
                pausedHosts: _settings.pausedHosts,
              )) {
            _recordBlocked(tab, target.toString(), target.host, 'popup');
            return;
          }
        }
        // Legitimate user-initiated target=_blank link -> open in a new tab.
        if (target != null &&
            (target.scheme == 'http' || target.scheme == 'https')) {
          final childCtrl = await req.createController();
          if (childCtrl != null) {
            final newTab = _BrowserTab(
              id: 'tab_${++_tabCounter}',
              isPrivate: tab.isPrivate,
              sessionSeed: Random.secure().nextInt(1 << 24),
              url: target.toString(),
              title: _hostFromUrl(target.toString()),
              isNewTabPage: false,
            );
            await _initializeControllerForTab(
              newTab,
              initialUri: target,
              preCreatedController: childCtrl,
            );
            final attached = await req.attach(childCtrl);
            if (attached && mounted) {
              setState(() {
                _tabs.add(newTab);
                _activeIndex = _tabs.length - 1;
                _syncAddressBarToActiveTab();
              });
            }
          } else {
            await _createNewTab(
              initialUrl: target.toString(),
              isPrivate: tab.isPrivate,
            );
          }
        }
      });
    } catch (_) {}

    await _applyShieldsToTab(tab);
    if (mounted) setState(() {});
  }

  Future<void> _applyShieldsToTab(_BrowserTab tab) async {
    final controller = tab.controller;
    if (controller == null) return;

    final snapshot = _snapshot ?? await UblockEngine.instance.ensureCompiled(_settings);
    _snapshot = snapshot;

    // 1) Native macOS WebKit WKContentRuleList (up to 100k+ compiled rules)
    //    or cross-platform WebViewContentRule fallback.
    try {
      await controller.setBackgroundColor(
        _settings.pureOledBlack ? Colors.black : Colors.transparent,
      );
    } catch (_) {}

    if (_settings.ublockEnabled) {
      if (NativeBrowserPrivacyBridge.isMacOsSupported) {
        await NativeBrowserPrivacyBridge.configureWebView(
          controller,
          blockPopups: _settings.blockPopups,
          fraudWarning: true,
          backForwardGestures: true,
          pageZoom: tab.pageZoom,
          pureOledBlack: _settings.pureOledBlack,
        );
        await NativeBrowserPrivacyBridge.attachRuleLists(
          controller,
          snapshot.nativePayloads,
        );
      } else {
        try {
          await controller.setContentRules(snapshot.fallbackContentRules);
        } catch (_) {}
      }
    } else {
      if (NativeBrowserPrivacyBridge.isMacOsSupported) {
        await NativeBrowserPrivacyBridge.detachRuleLists(controller);
        await NativeBrowserPrivacyBridge.configureWebView(
          controller,
          blockPopups: _settings.blockPopups,
          fraudWarning: true,
          backForwardGestures: true,
          pageZoom: tab.pageZoom,
          pureOledBlack: _settings.pureOledBlack,
        );
      } else {
        try {
          await controller.setContentRules(const []);
        } catch (_) {}
      }
    }

    // 2) Document-start Max Privacy + uBlock runtime user script.
    try {
      await controller.removeAllUserScripts();
      final globalCss = _settings.cosmeticFiltering
          ? snapshot.cosmeticCssForHost('')
          : '';
      final js = PrivacyShieldScripts.buildDocumentStartScript(
        settings: _settings,
        blockedDomains: snapshot.jsBlockedDomainsSample,
        pausedHosts: _settings.pausedHosts.toList(),
        globalCosmeticCss: globalCss,
        sessionSeed: tab.sessionSeed,
      );
      tab.userScriptId = await controller.tryAddUserScript(
        WebViewUserScript(
          source: js,
          injectionTime: WebViewUserScriptInjectionTime.documentStart,
          forMainFrameOnly: false,
        ),
      );
    } catch (_) {}

    try {
      await controller.setPopupPolicy(
        _settings.blockPopups
            ? WebViewPopupWindowPolicy.deny
            : WebViewPopupWindowPolicy.platformDefault,
      );
    } catch (_) {}
  }

  Future<void> _injectHostCosmeticCss(_BrowserTab tab) async {
    if (!_settings.ublockEnabled || !_settings.cosmeticFiltering) return;
    final ctrl = tab.controller;
    final snap = _snapshot;
    if (ctrl == null || snap == null) return;
    final host = tab.displayHost;
    if (host.isEmpty || _settings.isHostPaused(host)) return;
    final css = snap.cosmeticCssForHost(host);
    if (css.isEmpty) return;
    try {
      await ctrl.runJavaScript(PrivacyShieldScripts.buildHostCosmeticScript(css));
    } catch (_) {}
  }

  void _handleShieldMessage(_BrowserTab tab, String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final type = decoded['type']?.toString() ?? '';
      if (type == 'blocked') {
        _recordBlocked(
          tab,
          decoded['url']?.toString() ?? '',
          decoded['host']?.toString() ?? '',
          decoded['category']?.toString() ?? 'tracker',
        );
      } else if (type == 'zapped') {
        tab.zapperActive = false;
        final host = BrowserPrivacySettings.normalizeHost(
          decoded['host']?.toString() ?? tab.displayHost,
        );
        final selector = decoded['selector']?.toString() ?? '';
        if (mounted) setState(() {});
        if (selector.isNotEmpty) {
          final rule = host.isNotEmpty ? '$host##$selector' : '##$selector';
          snackBar(
            'Zapped "$selector" (tap to save permanent rule)',
            onTap: () => _appendCustomRule(rule),
          );
        }
      } else if (type == 'zapper_ended') {
        tab.zapperActive = false;
        if (mounted) setState(() {});
      }
    } catch (_) {}
  }

  Future<void> _appendCustomRule(String rule) async {
    final existing = _settings.customFilters.trim();
    final updated = existing.isEmpty ? rule : '$existing\n$rule';
    await _updatePrivacySettings(_settings.copyWith(customFilters: updated));
    successSnackBar('Saved uBlock rule: $rule');
  }

  Future<void> _updatePrivacySettings(BrowserPrivacySettings next) async {
    final prev = _settings;
    final oledOnlyChange = prev.ublockEnabled == next.ublockEnabled &&
        prev.cosmeticFiltering == next.cosmeticFiltering &&
        prev.antiFingerprinting == next.antiFingerprinting &&
        prev.blockWebRtcLeak == next.blockWebRtcLeak &&
        prev.stripTrackingParams == next.stripTrackingParams &&
        prev.httpsOnlyUpgrade == next.httpsOnlyUpgrade &&
        prev.blockPopups == next.blockPopups &&
        prev.strictReferrer == next.strictReferrer &&
        prev.customFilters == next.customFilters &&
        prev.pausedHosts.length == next.pausedHosts.length &&
        prev.pausedHosts.containsAll(next.pausedHosts) &&
        prev.enabledFilterLists.length == next.enabledFilterLists.length &&
        prev.enabledFilterLists.containsAll(next.enabledFilterLists);

    setState(() => _settings = next);
    await next.save();

    if (oledOnlyChange) {
      await _applyOledModeToAllTabs();
      return;
    }

    _snapshot = await UblockEngine.instance.ensureCompiled(next);
    for (final tab in _tabs) {
      if (tab.controller != null) {
        await _applyShieldsToTab(tab);
      }
    }
    if (mounted) setState(() {});
    // Reload active tab so updated shields/rules take effect immediately.
    if (!_activeTab.isNewTabPage && _activeTab.controller != null) {
      await _activeTab.controller!.reload();
    }
  }

  Future<void> _togglePureOledBlack() async {
    final next = _settings.copyWith(pureOledBlack: !_settings.pureOledBlack);
    setState(() => _settings = next);
    await next.save();
    await _applyOledModeToAllTabs();
    snackBar(
      next.pureOledBlack
          ? 'Pure OLED Black Mode enabled (#000000)'
          : 'Pure OLED Black Mode disabled',
    );
  }

  Future<void> _applyOledToTabLive(_BrowserTab tab) async {
    final ctrl = tab.controller;
    if (ctrl == null) return;
    try {
      await ctrl.setBackgroundColor(
        _settings.pureOledBlack ? Colors.black : Colors.transparent,
      );
    } catch (_) {}
    if (NativeBrowserPrivacyBridge.isMacOsSupported) {
      await NativeBrowserPrivacyBridge.setOledDarkAppearance(
        ctrl,
        _settings.pureOledBlack,
      );
    }
    if (!tab.isNewTabPage) {
      final enableWebOled = _settings.isWebPageOledActiveForHost(tab.displayHost);
      try {
        await ctrl.runJavaScript(
          PrivacyShieldScripts.buildOledBlackToggleScript(enableWebOled),
        );
      } catch (_) {}
    }
  }

  Future<void> _applyOledModeToAllTabs() async {
    for (final tab in _tabs) {
      if (tab.controller == null) continue;
      await _applyOledToTabLive(tab);
      // Refresh document-start user script so subsequent navigations paint OLED immediately.
      try {
        final snap = _snapshot;
        if (snap != null) {
          await tab.controller!.removeAllUserScripts();
          final globalCss = _settings.cosmeticFiltering
              ? snap.cosmeticCssForHost('')
              : '';
          final js = PrivacyShieldScripts.buildDocumentStartScript(
            settings: _settings,
            blockedDomains: snap.jsBlockedDomainsSample,
            pausedHosts: _settings.pausedHosts.toList(),
            globalCosmeticCss: globalCss,
            sessionSeed: tab.sessionSeed,
          );
          tab.userScriptId = await tab.controller!.tryAddUserScript(
            WebViewUserScript(
              source: js,
              injectionTime: WebViewUserScriptInjectionTime.documentStart,
              forMainFrameOnly: false,
            ),
          );
        }
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  bool _shouldAutoTranslateTab(_BrowserTab tab) {
    if (tab.isNewTabPage) return false;
    if (_settings.translateEnabled) return true;
    return tab.displayHost.isNotEmpty &&
        _settings.isHostAutoTranslate(tab.displayHost);
  }

  void _scheduleSpaTranslation(_BrowserTab tab) {
    tab.spaTranslateTimer?.cancel();
    tab.spaTranslateTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || !_tabs.contains(tab)) return;
      if (!_shouldAutoTranslateTab(tab) || tab.controller == null) return;
      unawaited(
        _startTranslateTab(
          tab,
          _settings.translateTargetLang,
          persistEnabled: false,
          silentEmpty: true,
        ),
      );
    });
  }

  void _resetTabTranslationState(
    _BrowserTab tab, {
    bool keepActiveIndicator = false,
  }) {
    tab.translateSessionId++;
    tab.isTranslating = false;
    tab.isTranslated = keepActiveIndicator;
    tab.translateSilentEmpty = false;
    tab.translatedTargetLang =
        keepActiveIndicator ? _settings.translateTargetLang : null;
    tab.detectedSourceLang = null;
    tab.translatedNodeCount = 0;
    tab.totalTranslateNodes = 0;
    tab.activeTranslateJobs = 0;
    tab.pendingTranslateBatches.clear();
  }

  Future<void> _startTranslateTab(
    _BrowserTab tab,
    String targetLangCode, {
    bool persistEnabled = true,
    bool silentEmpty = false,
  }) async {
    if (persistEnabled ||
        _settings.translateTargetLang != targetLangCode) {
      final next = _settings.copyWith(
        translateTargetLang: targetLangCode,
        translateEnabled: persistEnabled ? true : _settings.translateEnabled,
      );
      if (mounted) {
        setState(() => _settings = next);
      } else {
        _settings = next;
      }
      await next.save();
    }

    final ctrl = tab.controller;
    if (ctrl == null || tab.isNewTabPage) {
      if (mounted) setState(() {});
      return;
    }

    tab.spaTranslateTimer?.cancel();
    tab.spaTranslateTimer = null;
    tab.translateSessionId++;
    final sessionId = tab.translateSessionId;
    tab.pendingTranslateBatches.clear();
    tab.activeTranslateJobs = 0;
    tab.isTranslating = true;
    tab.isTranslated = _shouldAutoTranslateTab(tab);
    tab.translateSilentEmpty = silentEmpty;
    tab.translatedTargetLang = targetLangCode;
    tab.detectedSourceLang = null;
    tab.translatedNodeCount = 0;
    tab.totalTranslateNodes = 0;
    if (mounted) setState(() {});

    try {
      await ctrl.runJavaScript(
        WebTranslatorScripts.buildStartTranslateScript(
          sessionId: sessionId,
          bilingual: _settings.translateBilingual,
        ),
      );
    } catch (e) {
      if (tab.translateSessionId == sessionId) {
        tab.isTranslating = false;
        if (mounted) setState(() {});
        if (!silentEmpty) {
          errorSnackBar('Could not start web translation: $e');
        }
      }
    }
  }

  Future<void> _restoreOriginalTab(
    _BrowserTab tab, {
    bool turnOffPersistent = true,
  }) async {
    if (turnOffPersistent) {
      final host = BrowserPrivacySettings.normalizeHost(tab.displayHost);
      final nextHosts = Set<String>.from(_settings.autoTranslateHosts);
      if (host.isNotEmpty) {
        nextHosts.remove(host);
      }
      final next = _settings.copyWith(
        translateEnabled: false,
        autoTranslateHosts: nextHosts,
      );
      if (mounted) {
        setState(() => _settings = next);
      } else {
        _settings = next;
      }
      await next.save();

      for (final t in _tabs) {
        t.spaTranslateTimer?.cancel();
        t.spaTranslateTimer = null;
        _resetTabTranslationState(t);
        final c = t.controller;
        if (c != null && !t.isNewTabPage) {
          try {
            await c.runJavaScript(WebTranslatorScripts.restoreOriginalScript);
          } catch (_) {}
        }
      }
      if (mounted) setState(() {});
      return;
    }

    final ctrl = tab.controller;
    tab.spaTranslateTimer?.cancel();
    tab.spaTranslateTimer = null;
    _resetTabTranslationState(tab);
    if (mounted) setState(() {});
    if (ctrl != null && !tab.isNewTabPage) {
      try {
        await ctrl.runJavaScript(WebTranslatorScripts.restoreOriginalScript);
      } catch (_) {}
    }
  }

  void _handleTranslateMessage(_BrowserTab tab, String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final sessionId = (decoded['sessionId'] as num?)?.toInt() ?? -1;
      if (sessionId != tab.translateSessionId) return;

      final type = decoded['type']?.toString() ?? '';
      if (type == 'empty') {
        tab.isTranslating = false;
        if (_shouldAutoTranslateTab(tab)) {
          tab.isTranslated = true;
          tab.translatedTargetLang ??= _settings.translateTargetLang;
        }
        if (mounted) setState(() {});
        if (!tab.translateSilentEmpty) {
          snackBar('No translatable text found on this page.');
        }
        return;
      }
      if (type == 'batch') {
        final totalNodes = (decoded['totalNodes'] as num?)?.toInt() ?? 0;
        if (totalNodes > tab.totalTranslateNodes) {
          tab.totalTranslateNodes = totalNodes;
        }
        final rawItems = decoded['items'];
        if (rawItems is List && rawItems.isNotEmpty) {
          final parsed = <({int id, String text})>[];
          for (final entry in rawItems) {
            if (entry is Map) {
              final id = (entry['id'] as num?)?.toInt();
              final text = entry['text']?.toString() ?? '';
              if (id != null && text.isNotEmpty) {
                parsed.add((id: id, text: text));
              }
            }
          }
          if (parsed.isNotEmpty) {
            tab.pendingTranslateBatches.add(
              (sessionId: sessionId, items: parsed),
            );
            tab.isTranslating = true;
            _pumpTranslateQueue(tab);
          }
        }
        if (mounted && _activeTab.id == tab.id) setState(() {});
      }
    } catch (_) {}
  }

  void _pumpTranslateQueue(_BrowserTab tab) {
    const maxConcurrency = 3;
    while (tab.activeTranslateJobs < maxConcurrency &&
        tab.pendingTranslateBatches.isNotEmpty) {
      final job = tab.pendingTranslateBatches.removeAt(0);
      if (job.sessionId != tab.translateSessionId) continue;
      tab.activeTranslateJobs++;
      unawaited(_runTranslateBatchJob(tab, job.sessionId, job.items));
    }
  }

  Future<void> _runTranslateBatchJob(
    _BrowserTab tab,
    int sessionId,
    List<({int id, String text})> items,
  ) async {
    try {
      final targetLang = tab.translatedTargetLang ?? _settings.translateTargetLang;
      final texts = items.map((e) => e.text).toList();
      final res = await WebTranslatorService.instance.translateBatch(
        texts,
        targetLang: targetLang,
      );

      if (!mounted || tab.translateSessionId != sessionId) return;

      if (res.detectedSourceLang != null &&
          res.detectedSourceLang!.isNotEmpty &&
          tab.detectedSourceLang == null) {
        tab.detectedSourceLang = res.detectedSourceLang;
      }

      final mapped = <int, String>{};
      for (var i = 0; i < items.length && i < res.translations.length; i++) {
        mapped[items[i].id] = res.translations[i];
      }

      final ctrl = tab.controller;
      if (ctrl != null && mapped.isNotEmpty) {
        try {
          await ctrl.runJavaScript(
            WebTranslatorScripts.buildApplyTranslationsScript(
              sessionId: sessionId,
              translations: mapped,
              bilingual: _settings.translateBilingual,
            ),
          );
        } catch (_) {}
      }

      tab.translatedNodeCount += items.length;
      if (res.error != null && tab.translatedNodeCount <= items.length) {
        errorSnackBar('Translation partially failed: ${res.error}');
      }
    } finally {
      tab.activeTranslateJobs = (tab.activeTranslateJobs - 1).clamp(0, 99);
      if (mounted && tab.translateSessionId == sessionId) {
        if (tab.pendingTranslateBatches.isEmpty &&
            tab.activeTranslateJobs == 0) {
          tab.isTranslating = false;
          tab.isTranslated = true;
        }
        setState(() {});
        _pumpTranslateQueue(tab);
      }
    }
  }

  Future<void> _openTranslateSheet() async {
    final tab = _activeTab;
    String selectedText = '';
    if (!tab.isNewTabPage && tab.controller != null) {
      try {
        final raw = await tab.controller!.runJavaScriptReturningResult(
          WebTranslatorScripts.readSelectionScript,
        );
        final str = raw.toString();
        if (str.isNotEmpty && str != 'null') {
          selectedText = (str.startsWith('"') && str.endsWith('"') && str.length >= 2)
              ? jsonDecode(str).toString()
              : str;
        }
      } catch (_) {}
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => TranslateWebSheet(
        currentHost: tab.isNewTabPage ? '' : tab.displayHost,
        targetLangCode: _settings.translateTargetLang,
        translateEnabled: _settings.translateEnabled,
        bilingual: _settings.translateBilingual,
        autoTranslateHost: !tab.isNewTabPage &&
            _settings.isHostAutoTranslate(tab.displayHost),
        isTranslated: tab.isTranslated,
        isTranslating: tab.isTranslating,
        detectedSourceLang: tab.detectedSourceLang,
        translatedCount: tab.translatedNodeCount,
        totalCount: tab.totalTranslateNodes,
        pureOledBlack: _settings.pureOledBlack,
        initialSelectedText: selectedText,
        onTranslatePage: (lang) => _startTranslateTab(tab, lang),
        onRestoreOriginal: () => _restoreOriginalTab(tab),
        onToggleBilingual: (bilingual) async {
          final next = _settings.copyWith(translateBilingual: bilingual);
          setState(() => _settings = next);
          await next.save();
          if (tab.isTranslated || _settings.translateEnabled) {
            await _startTranslateTab(
              tab,
              tab.translatedTargetLang ?? next.translateTargetLang,
              persistEnabled: _settings.translateEnabled,
            );
          }
        },
        onToggleAutoTranslateHost: (enabled) async {
          final host = BrowserPrivacySettings.normalizeHost(tab.displayHost);
          if (host.isEmpty) return;
          final nextHosts = Set<String>.from(_settings.autoTranslateHosts);
          if (enabled) {
            nextHosts.add(host);
          } else {
            nextHosts.remove(host);
          }
          final next = _settings.copyWith(autoTranslateHosts: nextHosts);
          setState(() => _settings = next);
          await next.save();
        },
      ),
    );
  }

  Future<void> _initCookieBaseline(_BrowserTab tab, Uri uri) async {
    try {
      if (uri.hasScheme && uri.host.isNotEmpty) {
        final origin = '${uri.scheme}://${uri.host}';
        final cm = tab.cookieManager ?? WebViewCookieManager();
        final cookies = await cm.getCookies(domain: Uri.parse(origin));
        for (final c in cookies) {
          if (c.name == 'cf_clearance') {
            tab.initialClearance = c.value.toString();
            break;
          }
        }
      }
    } catch (_) {}
  }

  Future<bool> _isChallengeActive(_BrowserTab tab) async {
    final ctrl = tab.controller;
    if (ctrl == null) return false;
    try {
      final result = await ctrl.runJavaScriptReturningResult('''
        (function() {
          var title = (document.title || "").toLowerCase();
          if (title.indexOf("just a moment") !== -1 ||
              title.indexOf("attention required") !== -1 ||
              title.indexOf("checking your browser") !== -1) {
            return true;
          }
          if (document.querySelector("#challenge-stage, #cf-challenge-running, #challenge-form, .challenge-form, #challenge-platform, iframe[src*='cloudflare'], iframe[src*='turnstile']")) {
            return true;
          }
          return false;
        })()
      ''');
      return result == true || result == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<bool> _syncCookiesAndUserAgent(_BrowserTab tab) async {
    final ctrl = tab.controller;
    if (ctrl == null || tab.isNewTabPage) return false;

    String currentUrl = tab.url;
    try {
      currentUrl = await ctrl.currentUrl() ?? tab.url;
    } catch (_) {}
    _recordUrl(tab, currentUrl);

    final uri = Uri.tryParse(currentUrl);
    final initialParsed =
        (widget.initialUrl != null && widget.initialUrl!.isNotEmpty)
            ? Uri.tryParse(widget.initialUrl!)
            : null;
    final currentOrigin = (uri != null && uri.hasScheme && uri.host.isNotEmpty)
        ? '${uri.scheme}://${uri.host}'
        : currentUrl;
    final initialOrigin = (initialParsed != null &&
            initialParsed.hasScheme &&
            initialParsed.host.isNotEmpty)
        ? '${initialParsed.scheme}://${initialParsed.host}'
        : currentOrigin;

    final queryUris = <Uri>[];
    final seenQueryKeys = <String>{};
    void addQueryUri(Uri? u) {
      if (u == null || !u.hasScheme || u.host.isEmpty) return;
      final hostLower = u.host.toLowerCase();
      final bareHost = hostLower.replaceFirst(RegExp(r'^www\.'), '');
      final originUri = Uri(scheme: u.scheme, host: hostLower);
      if (seenQueryKeys.add(originUri.toString())) {
        queryUris.add(originUri);
      }
      if (bareHost != hostLower && bareHost.contains('.')) {
        final bareOrigin = Uri(scheme: u.scheme, host: bareHost);
        if (seenQueryKeys.add(bareOrigin.toString())) {
          queryUris.add(bareOrigin);
        }
      } else if (!hostLower.startsWith('www.') && bareHost.contains('.')) {
        final wwwOrigin = Uri(scheme: u.scheme, host: 'www.$bareHost');
        if (seenQueryKeys.add(wwwOrigin.toString())) {
          queryUris.add(wwwOrigin);
        }
      }
      if (u.path.isNotEmpty && u.path != '/') {
        final fullKey = '${u.scheme}://$hostLower${u.path}';
        if (seenQueryKeys.add(fullKey)) {
          queryUris.add(Uri(scheme: u.scheme, host: hostLower, path: u.path));
        }
      }
    }

    addQueryUri(initialParsed);
    addQueryUri(uri);
    for (final visited in List<String>.from(tab.visitedUrls)) {
      addQueryUri(Uri.tryParse(visited));
    }

    final cookieManager = tab.cookieManager ?? WebViewCookieManager();
    final cookiesByOrigin = <String, Map<String, WebViewCookie>>{};

    for (final q in queryUris) {
      final originKey = '${q.scheme}://${q.host.toLowerCase()}';
      try {
        final list = await cookieManager.getCookies(domain: q);
        if (list.isNotEmpty) {
          final bucket = cookiesByOrigin.putIfAbsent(
            originKey,
            () => <String, WebViewCookie>{},
          );
          for (final c in list) {
            if (c.name.trim().isEmpty) continue;
            final dedupeKey =
                '${c.domain.toLowerCase()}|${c.path}|${c.name}';
            bucket[dedupeKey] = c;
          }
        }
      } catch (_) {}
    }

    // Fallback to document.cookie if native cookie store read returned empty.
    final currentOriginKey = currentOrigin.toLowerCase();
    if ((cookiesByOrigin[currentOriginKey]?.isEmpty ?? true) &&
        uri != null &&
        uri.host.isNotEmpty) {
      try {
        final docCookie =
            await ctrl.runJavaScriptReturningResult('document.cookie');
        final str = docCookie.toString();
        if (str.isNotEmpty && str != 'null') {
          final clean = str.startsWith('"') && str.endsWith('"') && str.length >= 2
              ? str.substring(1, str.length - 1)
              : str;
          final bucket = cookiesByOrigin.putIfAbsent(
            currentOriginKey,
            () => <String, WebViewCookie>{},
          );
          for (final part in clean.split(';')) {
            final trimmed = part.trim();
            final idx = trimmed.indexOf('=');
            if (idx > 0) {
              final name = trimmed.substring(0, idx).trim();
              final value = trimmed.substring(idx + 1).trim();
              if (name.isEmpty) continue;
              bucket['${uri.host.toLowerCase()}|/|$name'] = WebViewCookie(
                name: name,
                value: value,
                domain: uri.host,
                path: '/',
              );
            }
          }
        }
      } catch (_) {}
    }

    final networkManager =
        Get.isRegistered<NetworkManager>() ? Get.find<NetworkManager>() : null;

    var hasFreshClearance = false;
    for (final entry in cookiesByOrigin.entries) {
      final origin = entry.key;
      final cookies = entry.value.values.toList();
      if (cookies.isEmpty) continue;

      final originUri = Uri.tryParse(origin);
      final cookieString =
          cookies.map((c) => '${c.name}=${c.value}').join('; ');
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final structured = cookies
          .map((c) => <String, dynamic>{
                'name': c.name,
                'value': c.value,
                'domain':
                    c.domain.isNotEmpty ? c.domain : (originUri?.host ?? ''),
                'path': c.path.isNotEmpty ? c.path : '/',
                'isSecure': c.isSecure ?? false,
                'isHttpOnly': c.isHttpOnly ?? false,
                if (c.expires != null)
                  'expires': c.expires!.millisecondsSinceEpoch,
                'updatedAtMs': nowMs,
              })
          .toList();

      await AnymeXRuntimeBridge.setCookies(
        origin,
        cookieString,
        cookies: structured,
      );

      if (networkManager != null && originUri != null) {
        networkManager.cookieManager.saveWebViewCookies(
          originUri,
          cookies,
          flushImmediately: true,
        );
        networkManager.markHostSynced(originUri.host);
      }

      for (final c in cookies) {
        if (c.name == 'cf_clearance') {
          final val = c.value.toString();
          if (tab.initialClearance == null || val != tab.initialClearance) {
            hasFreshClearance = true;
          }
          break;
        }
      }
    }

    try {
      final uaResult =
          await ctrl.runJavaScriptReturningResult('navigator.userAgent');
      final ua = uaResult.toString().replaceAll('"', '').trim();
      if (ua.isNotEmpty && ua != 'null') {
        final targetOrigins = <String>{
          currentOrigin,
          initialOrigin,
          ...cookiesByOrigin.keys,
        };
        final handledHosts = <String>{};
        for (final targetOrigin in targetOrigins) {
          final targetUri = Uri.tryParse(targetOrigin);
          if (targetUri == null || targetUri.host.isEmpty) continue;
          final host = targetUri.host.toLowerCase();
          if (handledHosts.add(host)) {
            await AnymeXRuntimeBridge.setUserAgent(
              '${targetUri.scheme}://$host',
              ua,
            );
            networkManager?.saveHostUserAgent(host, ua);
          }
          final bare = host.replaceFirst(RegExp(r'^www\.'), '');
          if (bare != host && bare.contains('.') && handledHosts.add(bare)) {
            await AnymeXRuntimeBridge.setUserAgent(
              '${targetUri.scheme}://$bare',
              ua,
            );
            networkManager?.saveHostUserAgent(bare, ua);
          }
        }
      }
    } catch (_) {}

    final isChallenging = await _isChallengeActive(tab);
    return hasFreshClearance && !isChallenging && !tab.initialLoad;
  }

  Future<void> _onSyncPressed() async {
    await _syncCookiesAndUserAgent(_activeTab);
    if (!mounted) return;
    setState(() {
      _activeTab.synced = true;
      _anySynced = true;
    });
    successSnackBar(context.l10n.cookiesUserAgentSynced);
    if (widget.autoCloseOnClearance) {
      _isClosing = true;
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _onClosePressed() async {
    if (_isClosing) return;
    _isClosing = true;
    // Always sync non-private tabs on close so logins & Cloudflare clearance
    // performed on SPA sites are captured for AnymeX extensions.
    for (final tab in _tabs) {
      if (!tab.isPrivate && !tab.isNewTabPage && tab.controller != null) {
        try {
          await _syncCookiesAndUserAgent(tab);
        } catch (_) {}
      }
    }
    if (mounted) {
      Navigator.of(context).pop(_anySynced);
    }
  }

  Future<void> _burnAllBrowserData() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.local_fire_department_rounded, color: Color(0xFFE53935)),
            SizedBox(width: 8),
            Text('Burn Browser Data?'),
          ],
        ),
        content: const Text(
          'Clears all cookies, HTTP cache, localStorage, IndexedDB, service workers, and navigation history across browser tabs.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Burn All Data'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    try {
      await WebViewDataManager().clearAllWebsiteData();
      await WebViewCookieManager().clearCookies();
    } catch (_) {}
    for (final tab in _tabs) {
      try {
        await tab.dataManager?.clearAllWebsiteData();
        await tab.cookieManager?.clearCookies();
        await tab.controller?.clearCache();
        await tab.controller?.clearLocalStorage();
        await tab.controller?.clearNavigationHistory();
      } catch (_) {}
      tab.blockedLog.clear();
      tab.blockedCount = 0;
      tab.synced = false;
    }
    if (mounted) {
      setState(() => _sessionBlockedCount = 0);
      successSnackBar('All browser cookies, cache, storage & history burned.');
    }
  }

  Future<void> _openSiteInfoPopover() async {
    final tab = _activeTab;
    Rect? anchorRect;
    final box = _lockIconKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      anchorRect = box.localToGlobal(Offset.zero) & box.size;
    }

    NativeSecurityInfo? securityInfo;
    int cookieCount = 0;

    if (!tab.isNewTabPage && tab.controller != null) {
      if (NativeBrowserPrivacyBridge.isMacOsSupported) {
        securityInfo = await NativeBrowserPrivacyBridge.getSecurityInfo(
          tab.controller!,
        );
      }
      final uri = tab.parsedUri;
      if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
        try {
          final cm = tab.cookieManager ?? WebViewCookieManager();
          final cookies = await cm.getCookies(
            domain: Uri(scheme: uri.scheme, host: uri.host),
          );
          cookieCount = cookies.length;
        } catch (_) {}
      }
    }
    if (!mounted) return;

    final isSiteProtected = _settings.ublockEnabled &&
        (tab.displayHost.isEmpty || !_settings.isHostPaused(tab.displayHost));

    await showBrowserSiteInfoPopover(
      context: context,
      anchorRect: anchorRect,
      url: tab.url,
      host: tab.displayHost,
      isNewTabPage: tab.isNewTabPage,
      isPrivate: tab.isPrivate,
      isHttps: tab.isHttps,
      blockedCount: tab.blockedCount,
      cookieCount: cookieCount,
      isSiteProtected: isSiteProtected,
      translateEnabled: _shouldAutoTranslateTab(tab),
      translateTargetLang:
          tab.translatedTargetLang ?? _settings.translateTargetLang,
      settings: _settings,
      securityInfo: securityInfo,
      onOpenShieldPanel: () => unawaited(_openShieldPanel()),
      onSyncCookies: () => unawaited(_onSyncPressed()),
      onClearSiteData: () => unawaited(_clearCurrentSiteData(tab)),
      onOpenTranslateSheet: () => unawaited(_openTranslateSheet()),
    );
  }

  Future<void> _clearCurrentSiteData(_BrowserTab tab) async {
    final host = tab.displayHost;
    try {
      final cm = tab.cookieManager ?? WebViewCookieManager();
      await cm.clearCookies();
      await tab.controller?.clearCache();
      await tab.controller?.clearLocalStorage();
    } catch (_) {}
    tab.synced = false;
    if (!tab.isNewTabPage && tab.controller != null) {
      try {
        await tab.controller!.reload();
      } catch (_) {}
    }
    if (mounted) {
      setState(() {});
      successSnackBar(
        host.isNotEmpty
            ? 'Cleared cookies & cache for $host.'
            : 'Cleared site cookies & cache.',
      );
    }
  }

  Future<void> _openShieldPanel() async {
    final tab = _activeTab;
    final isWide = MediaQuery.sizeOf(context).width >= 680;
    final panel = UblockShieldSheet(
      currentHost: tab.displayHost,
      settings: _settings,
      pageBlockedCount: tab.blockedCount,
      sessionBlockedCount: _sessionBlockedCount,
      blockedLog: tab.blockedLog,
      onSettingsChanged: _updatePrivacySettings,
      onUpdateFilterLists: (onStatus) async {
        final res = await UblockEngine.instance.updateRemoteFilterLists(
          _settings,
          onProgress: (name, done, total) {
            onStatus('Updating $name (${done + 1}/$total)...');
          },
        );
        _snapshot = UblockEngine.instance.currentSnapshot;
        for (final t in _tabs) {
          if (t.controller != null) await _applyShieldsToTab(t);
        }
        if (mounted) setState(() {});
        return res;
      },
      onStartElementZapper: _toggleElementZapper,
      onSyncCookies: _onSyncPressed,
      onBurnAllData: _burnAllBrowserData,
      onClearBlockedLog: () {
        tab.blockedLog.clear();
        if (mounted) setState(() {});
      },
    );

    if (isWide) {
      await showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(24),
          child: panel,
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => FractionallySizedBox(heightFactor: 0.85, child: panel),
      );
    }
  }

  Future<void> _toggleElementZapper() async {
    final tab = _activeTab;
    final ctrl = tab.controller;
    if (ctrl == null || tab.isNewTabPage) return;
    if (tab.zapperActive) {
      tab.zapperActive = false;
      try {
        await ctrl.runJavaScript(PrivacyShieldScripts.elementZapperStopScript);
      } catch (_) {}
    } else {
      tab.zapperActive = true;
      try {
        await ctrl.runJavaScript(PrivacyShieldScripts.elementZapperStartScript);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  Future<void> _toggleBookmark() async {
    final tab = _activeTab;
    if (tab.isNewTabPage || tab.url.isEmpty) return;
    final existingIdx = _settings.bookmarks.indexWhere((b) => b.url == tab.url);
    final updated = List<BrowserBookmark>.from(_settings.bookmarks);
    if (existingIdx >= 0) {
      updated.removeAt(existingIdx);
      snackBar('Removed bookmark.');
    } else {
      updated.insert(
        0,
        BrowserBookmark(
          title: tab.title.isNotEmpty ? tab.title : tab.displayHost,
          url: tab.url,
          addedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      successSnackBar('Bookmarked "${tab.title}".');
    }
    final next = _settings.copyWith(bookmarks: updated);
    setState(() => _settings = next);
    await next.save();
  }

  bool get _isCurrentBookmarked =>
      !_activeTab.isNewTabPage &&
      _activeTab.url.isNotEmpty &&
      _settings.bookmarks.any((b) => b.url == _activeTab.url);

  Future<void> _showBookmarksSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _settings.pureOledBlack ? Colors.black : null,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  const Icon(Icons.bookmarks_outlined),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Bookmarks',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_settings.bookmarks.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Text('No bookmarks saved yet.'),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _settings.bookmarks.length,
                  itemBuilder: (_, idx) {
                    final bm = _settings.bookmarks[idx];
                    return ListTile(
                      leading: const Icon(Icons.public_rounded, size: 18),
                      title: Text(
                        bm.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        bm.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        onPressed: () async {
                          final updated =
                              List<BrowserBookmark>.from(_settings.bookmarks)
                                ..removeAt(idx);
                          final next = _settings.copyWith(bookmarks: updated);
                          setState(() => _settings = next);
                          await next.save();
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                      ),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _initAndLoadTab(_activeTab, bm.url);
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showUserAgentSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _settings.pureOledBlack ? Colors.black : null,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Browser User-Agent',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            const Divider(height: 1),
            for (final preset in BrowserUserAgentPreset.values)
              RadioListTile<BrowserUserAgentPreset>(
                value: preset,
                groupValue: _settings.userAgentPreset,
                title: Text(preset.label),
                onChanged: (val) async {
                  if (val == null) return;
                  Navigator.of(ctx).pop();
                  final next = _settings.copyWith(userAgentPreset: val);
                  setState(() => _settings = next);
                  await next.save();
                  for (final tab in _tabs) {
                    if (tab.controller != null) {
                      await tab.controller!.setUserAgent(
                        val.userAgent.isEmpty ? null : val.userAgent,
                      );
                    }
                  }
                  if (!_activeTab.isNewTabPage &&
                      _activeTab.controller != null) {
                    await _activeTab.controller!.reload();
                  }
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _adjustZoom(double delta, {bool reset = false}) async {
    final tab = _activeTab;
    final nextZoom = reset ? 1.0 : (tab.pageZoom + delta).clamp(0.5, 2.5);
    tab.pageZoom = nextZoom;
    if (tab.controller != null) {
      final applied = await NativeBrowserPrivacyBridge.setPageZoom(
        tab.controller!,
        nextZoom,
      );
      if (!applied) {
        try {
          await tab.controller!.runJavaScript(
            'document.documentElement.style.zoom = "${(nextZoom * 100).round()}%";',
          );
        } catch (_) {}
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _runFind({bool forward = true}) async {
    final ctrl = _activeTab.controller;
    final query = _findController.text;
    if (ctrl == null || _activeTab.isNewTabPage) return;
    if (query.isEmpty) {
      await ctrl.clearFindMatches();
      setState(() => _lastFindResult = null);
      return;
    }
    final res = await ctrl.findText(query, forward: forward);
    if (mounted) setState(() => _lastFindResult = res);
  }

  void _closeFindBar() {
    _activeTab.controller?.clearFindMatches();
    setState(() {
      _showFindBar = false;
      _lastFindResult = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final baseTheme = Theme.of(context);
    final oled = _settings.pureOledBlack;
    final colors = oled
        ? baseTheme.colorScheme.copyWith(
            brightness: Brightness.dark,
            surface: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xFF060609),
            surfaceContainer: Colors.black,
            surfaceContainerHigh: const Color(0xFF0A0A0E),
            surfaceContainerHighest: const Color(0xFF121218),
            onSurface: Colors.white,
            onSurfaceVariant: const Color(0xFFA8A8B3),
            outlineVariant: const Color(0xFF23232B),
          )
        : baseTheme.colorScheme;
    final effectiveTheme = oled
        ? baseTheme.copyWith(
            brightness: Brightness.dark,
            colorScheme: colors,
            scaffoldBackgroundColor: Colors.black,
            canvasColor: Colors.black,
            cardColor: const Color(0xFF08080B),
            popupMenuTheme: baseTheme.popupMenuTheme.copyWith(
              color: const Color(0xFF08080B),
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              ),
            ),
            chipTheme: baseTheme.chipTheme.copyWith(
              backgroundColor: const Color(0xFF0A0A0E),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
          )
        : baseTheme;
    final tab = _activeTab;
    final isMac = Platform.isMacOS;
    final isSiteProtected = _settings.ublockEnabled &&
        (tab.displayHost.isEmpty || !_settings.isHostPaused(tab.displayHost));

    return Theme(
      data: effectiveTheme,
      child: PopScope(
        canPop: _isClosing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _onClosePressed();
        },
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
                () {
              if (isMac && _tabCanGoBack(tab)) unawaited(_goBack(tab));
            },
            const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true):
                () {
              if (isMac && _tabCanGoForward(tab)) unawaited(_goForward(tab));
            },
            const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
              if (!isMac && _tabCanGoBack(tab)) unawaited(_goBack(tab));
            },
            const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
                () {
              if (!isMac && _tabCanGoForward(tab)) unawaited(_goForward(tab));
            },
            SingleActivator(LogicalKeyboardKey.keyL,
                meta: isMac, control: !isMac): () {
              _urlFocusNode.requestFocus();
            },
            SingleActivator(LogicalKeyboardKey.keyT,
                meta: isMac, control: !isMac): () {
              _createNewTab();
            },
            SingleActivator(LogicalKeyboardKey.keyN,
                meta: isMac, control: !isMac, shift: true): () {
              _createNewTab(isPrivate: true);
            },
            SingleActivator(LogicalKeyboardKey.keyD,
                meta: isMac, control: !isMac, shift: true): () {
              unawaited(_togglePureOledBlack());
            },
            const SingleActivator(LogicalKeyboardKey.keyT, alt: true): () {
              unawaited(_openTranslateSheet());
            },
            SingleActivator(LogicalKeyboardKey.keyW,
                meta: isMac, control: !isMac): () {
              _closeTabAt(_activeIndex);
            },
            SingleActivator(LogicalKeyboardKey.keyR,
                meta: isMac, control: !isMac): () {
              tab.controller?.reload();
            },
            SingleActivator(LogicalKeyboardKey.keyF,
                meta: isMac, control: !isMac): () {
              setState(() => _showFindBar = true);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _findFocusNode.requestFocus();
              });
            },
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (_showFindBar) {
                _closeFindBar();
              } else if (tab.zapperActive) {
                _toggleElementZapper();
              }
            },
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              backgroundColor: oled ? Colors.black : colors.surface,
              body: SafeArea(
                child: Column(
                  children: [
                    _buildTabStrip(colors),
                    _buildToolbar(colors, tab, isSiteProtected),
                    if (tab.isLoading && tab.progress > 0 && tab.progress < 1)
                      LinearProgressIndicator(
                        value: tab.progress,
                        minHeight: 2,
                        backgroundColor: oled
                            ? Colors.black
                            : colors.surfaceContainerHighest,
                        color: tab.isPrivate
                            ? Colors.deepPurpleAccent
                            : colors.primary,
                      ),
                    if (_showFindBar) _buildFindBar(colors),
                    if ((!tab.isNewTabPage && _settings.translateEnabled) ||
                        tab.isTranslating ||
                        tab.isTranslated)
                      _buildTranslateBanner(colors, tab),
                    if (tab.zapperActive) _buildZapperBanner(colors),
                    if (tab.isChallengeActive || widget.autoCloseOnClearance)
                      _buildCloudflareBanner(colors),
                    Expanded(
                      child: Container(
                        color: oled ? Colors.black : colors.surface,
                        child: IndexedStack(
                          index: _activeIndex,
                          children: [
                            for (final t in _tabs)
                              KeyedSubtree(
                                key: ValueKey(t.id),
                                child: t.isNewTabPage || t.controller == null
                                    ? _buildStartPage(colors, t)
                                    : WebViewWidget(controller: t.controller!),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabStrip(ColorScheme colors) {
    final oled = _settings.pureOledBlack;
    return Container(
      height: 38,
      color: oled
          ? Colors.black
          : colors.surfaceContainerHighest.withValues(alpha: 0.65),
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
      child: Row(
        children: [
          Tooltip(
            message: 'Close Browser',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _onClosePressed,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  Icons.arrow_back_rounded,
                  size: 17,
                  color: colors.onSurface,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _tabs.length,
              separatorBuilder: (_, __) => const SizedBox(width: 4),
              itemBuilder: (_, idx) {
                final t = _tabs[idx];
                final active = idx == _activeIndex;
                return GestureDetector(
                  onTap: () {
                    setState(() {
                      _activeIndex = idx;
                      _urlEditing = false;
                      _syncAddressBarToActiveTab();
                    });
                    unawaited(_refreshTabNavigationState(_tabs[idx]));
                  },
                  child: Container(
                    constraints:
                        const BoxConstraints(minWidth: 110, maxWidth: 210),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: active
                          ? colors.surface
                          : colors.surfaceContainer.withValues(alpha: 0.45),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(10),
                      ),
                      border: Border.all(
                        color: active
                            ? colors.outlineVariant.withValues(alpha: 0.4)
                            : Colors.transparent,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (t.isLoading)
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.8,
                              color: t.isPrivate
                                  ? Colors.deepPurpleAccent
                                  : colors.primary,
                            ),
                          )
                        else
                          Icon(
                            t.isPrivate
                                ? Icons.visibility_off_rounded
                                : Icons.public_rounded,
                            size: 13,
                            color: t.isPrivate
                                ? Colors.deepPurpleAccent
                                : (active
                                    ? colors.primary
                                    : colors.onSurfaceVariant),
                          ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            t.title.isNotEmpty ? t.title : 'New Tab',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight:
                                  active ? FontWeight.w600 : FontWeight.w400,
                              color: active
                                  ? colors.onSurface
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => _closeTabAt(idx),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              Icons.close_rounded,
                              size: 13,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'New Tab',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _createNewTab(isPrivate: false),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(Icons.add_rounded, size: 18, color: colors.onSurface),
              ),
            ),
          ),
          Tooltip(
            message: 'New Private (Ephemeral) Tab',
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _createNewTab(isPrivate: true),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(
                  Icons.visibility_off_outlined,
                  size: 16,
                  color: Colors.deepPurpleAccent,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(
    ColorScheme colors,
    _BrowserTab tab,
    bool isSiteProtected,
  ) {
    final isMac = Platform.isMacOS;
    final useGlassToolbar = !_settings.pureOledBlack && isLiquidGlassEnabled();
    final toolbarRow = Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: isMac ? 'Back (⌘[)' : 'Back (Alt+←)',
            icon: Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 16,
              color: _tabCanGoBack(tab)
                  ? colors.onSurface
                  : colors.onSurface.withValues(alpha: 0.3),
            ),
            onPressed:
                _tabCanGoBack(tab) ? () => unawaited(_goBack(tab)) : null,
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: isMac ? 'Forward (⌘])' : 'Forward (Alt+→)',
            icon: Icon(
              Icons.arrow_forward_ios_rounded,
              size: 16,
              color: _tabCanGoForward(tab)
                  ? colors.onSurface
                  : colors.onSurface.withValues(alpha: 0.3),
            ),
            onPressed:
                _tabCanGoForward(tab) ? () => unawaited(_goForward(tab)) : null,
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: tab.isLoading ? 'Stop' : 'Reload',
            icon: Icon(
              tab.isLoading ? Icons.close_rounded : Icons.refresh_rounded,
              size: 18,
              color: colors.onSurface,
            ),
            onPressed: tab.controller == null
                ? null
                : () {
                    if (tab.isLoading) {
                      tab.controller!.stopLoading();
                      setState(() => tab.isLoading = false);
                    } else {
                      tab.controller!.reload();
                    }
                  },
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Start Page',
            icon: Icon(Icons.home_outlined, size: 18, color: colors.onSurface),
            onPressed: () {
              setState(() {
                tab.isNewTabPage = true;
                tab.title = tab.isPrivate ? 'Private Start' : 'Start Page';
                _syncAddressBarToActiveTab();
              });
            },
          ),
          const SizedBox(width: 4),
          // Omnibox
          Expanded(
            child: Container(
              height: 36,
              decoration: BoxDecoration(
                color: _settings.pureOledBlack
                    ? const Color(0xFF0A0A0E)
                    : colors.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: tab.isPrivate
                      ? Colors.deepPurpleAccent.withValues(alpha: 0.5)
                      : (_settings.pureOledBlack
                          ? Colors.white.withValues(alpha: 0.16)
                          : colors.outlineVariant.withValues(alpha: 0.3)),
                ),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 4),
                  Tooltip(
                    message: tab.isNewTabPage
                        ? 'Browser Privacy Info'
                        : (tab.isHttps
                            ? 'Connection is secure — click for site & certificate info'
                            : 'Connection is not secure — click for site info'),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: InkWell(
                        key: _lockIconKey,
                        borderRadius: BorderRadius.circular(14),
                        onTap: _openSiteInfoPopover,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 6,
                          ),
                          child: Icon(
                            tab.isPrivate && tab.isNewTabPage
                                ? Icons.visibility_off_rounded
                                : (tab.isNewTabPage
                                    ? Icons.search_rounded
                                    : (tab.isHttps
                                        ? Icons.lock_rounded
                                        : Icons.lock_open_rounded)),
                            size: 14,
                            color: tab.isPrivate && tab.isNewTabPage
                                ? Colors.deepPurpleAccent
                                : (tab.isHttps
                                    ? Colors.green.shade400
                                    : (tab.isNewTabPage
                                        ? colors.onSurfaceVariant
                                        : Colors.orangeAccent)),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TextField(
                      controller: _urlController,
                      focusNode: _urlFocusNode,
                      textInputAction: TextInputAction.go,
                      style: TextStyle(fontSize: 13, color: colors.onSurface),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        hintText:
                            'Search ${_settings.searchEngine.label} or enter URL',
                        hintStyle: TextStyle(
                          fontSize: 12.5,
                          color: colors.onSurfaceVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      onSubmitted: (value) {
                        _urlFocusNode.unfocus();
                        _initAndLoadTab(tab, value);
                      },
                    ),
                  ),
                  if (!tab.isNewTabPage && tab.url.isNotEmpty)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _isCurrentBookmarked
                          ? 'Remove Bookmark'
                          : 'Bookmark Page',
                      icon: Icon(
                        _isCurrentBookmarked
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        size: 16,
                        color: _isCurrentBookmarked
                            ? Colors.amber
                            : colors.onSurfaceVariant,
                      ),
                      onPressed: _toggleBookmark,
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          // uBlock Origin Shield Button with live blocked counter badge
          Tooltip(
            message: isSiteProtected
                ? 'uBlock Origin Active (${tab.blockedCount} blocked on page)'
                : 'uBlock Origin Paused',
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _openShieldPanel,
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: isSiteProtected
                      ? const Color(0xFFD32F2F).withValues(alpha: 0.14)
                      : colors.surfaceContainerHighest.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isSiteProtected
                        ? const Color(0xFFE53935).withValues(alpha: 0.45)
                        : colors.outlineVariant.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.shield_rounded,
                      size: 16,
                      color: isSiteProtected
                          ? const Color(0xFFE53935)
                          : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      tab.blockedCount > 0
                          ? '${tab.blockedCount}'
                          : (isSiteProtected ? 'uBO' : 'OFF'),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: isSiteProtected
                            ? const Color(0xFFE53935)
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          // Translate Web Button
          Tooltip(
            message: tab.isTranslating
                ? 'Translating web page...'
                : ((_settings.translateEnabled || tab.isTranslated)
                    ? 'Translate ON (${WebTranslateLanguage.displayNameForCode(tab.translatedTargetLang ?? _settings.translateTargetLang)}) — stays on across pages until turned off'
                    : 'Translate Web Page (Alt+T)'),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: _openTranslateSheet,
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: (_settings.translateEnabled ||
                          tab.isTranslated ||
                          tab.isTranslating)
                      ? colors.primary.withValues(alpha: 0.16)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: (_settings.translateEnabled ||
                            tab.isTranslated ||
                            tab.isTranslating)
                        ? colors.primary.withValues(alpha: 0.5)
                        : colors.outlineVariant.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (tab.isTranslating)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.primary,
                        ),
                      )
                    else
                      Icon(
                        Icons.translate_rounded,
                        size: 16,
                        color: (_settings.translateEnabled || tab.isTranslated)
                            ? colors.primary
                            : colors.onSurface,
                      ),
                    if (_settings.translateEnabled || tab.isTranslated) ...[
                      const SizedBox(width: 4),
                      Text(
                        (tab.translatedTargetLang ?? _settings.translateTargetLang)
                            .split('-')
                            .first
                            .toUpperCase(),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: colors.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          // Pure OLED Black Mode Toggle Button
          Tooltip(
            message: _settings.pureOledBlack
                ? 'Pure OLED Black Mode ON (#000000) — click to turn off'
                : 'Enable Pure OLED Black Mode (#000000)',
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: _togglePureOledBlack,
              child: Container(
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: _settings.pureOledBlack
                      ? Colors.white.withValues(alpha: 0.12)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _settings.pureOledBlack
                        ? Colors.white.withValues(alpha: 0.45)
                        : colors.outlineVariant.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _settings.pureOledBlack
                          ? Icons.contrast_rounded
                          : Icons.dark_mode_outlined,
                      size: 16,
                      color: _settings.pureOledBlack
                          ? Colors.white
                          : colors.onSurface,
                    ),
                    if (_settings.pureOledBlack) ...[
                      const SizedBox(width: 4),
                      const Text(
                        'OLED',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Sync Cookies to AnymeX pill button
          Tooltip(
            message: 'Sync cookies & User-Agent to AnymeX extensions',
            child: TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                backgroundColor: tab.synced
                    ? colors.primary.withValues(alpha: 0.14)
                    : colors.surfaceContainerHighest.withValues(alpha: 0.45),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onPressed: tab.isNewTabPage ? null : _onSyncPressed,
              icon: Icon(
                tab.synced ? Icons.check_circle_rounded : Icons.sync_rounded,
                size: 16,
                color: tab.synced ? colors.primary : colors.onSurface,
              ),
              label: AnymeXText(
                tab.synced
                    ? context.l10n.syncedExclaim
                    : context.l10n.syncCookies,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tab.synced ? colors.primary : colors.onSurface,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          // Burn Data button
          Tooltip(
            message: 'Burn All Cookies, Cache & Site Data',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.local_fire_department_rounded,
                size: 18,
                color: Color(0xFFE53935),
              ),
              onPressed: _burnAllBrowserData,
            ),
          ),
          // Overflow menu
          PopupMenuButton<String>(
            tooltip: 'Browser Menu',
            icon: Icon(Icons.more_vert_rounded, size: 19, color: colors.onSurface),
            onSelected: (action) async {
              switch (action) {
                case 'new_private':
                  await _createNewTab(isPrivate: true);
                  break;
                case 'translate':
                  await _openTranslateSheet();
                  break;
                case 'oled':
                  await _togglePureOledBlack();
                  break;
                case 'find':
                  setState(() => _showFindBar = !_showFindBar);
                  if (_showFindBar) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      _findFocusNode.requestFocus();
                    });
                  }
                  break;
                case 'bookmarks':
                  await _showBookmarksSheet();
                  break;
                case 'zapper':
                  await _toggleElementZapper();
                  break;
                case 'zoom_in':
                  await _adjustZoom(0.15);
                  break;
                case 'zoom_out':
                  await _adjustZoom(-0.15);
                  break;
                case 'zoom_reset':
                  await _adjustZoom(0, reset: true);
                  break;
                case 'mute':
                  tab.isMuted = !tab.isMuted;
                  await tab.controller?.setAudioMuted(tab.isMuted);
                  if (mounted) setState(() {});
                  break;
                case 'ua':
                  await _showUserAgentSheet();
                  break;
                case 'copy_url':
                  if (tab.url.isNotEmpty) {
                    await Clipboard.setData(ClipboardData(text: tab.url));
                    snackBar('Copied URL to clipboard.');
                  }
                  break;
                case 'external':
                  if (tab.parsedUri != null) {
                    await launchUrl(
                      tab.parsedUri!,
                      mode: LaunchMode.externalApplication,
                    );
                  }
                  break;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'new_private',
                child: Row(
                  children: [
                    Icon(Icons.visibility_off_outlined, size: 18),
                    SizedBox(width: 10),
                    Text('New Private Tab'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'translate',
                child: Row(
                  children: [
                    Icon(Icons.translate_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('Translate Web Page'),
                  ],
                ),
              ),
              PopupMenuItem(
                value: 'oled',
                child: Row(
                  children: [
                    Icon(
                      _settings.pureOledBlack
                          ? Icons.contrast_rounded
                          : Icons.dark_mode_outlined,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _settings.pureOledBlack
                          ? 'Pure OLED Black: ON'
                          : 'Pure OLED Black: OFF',
                    ),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'find',
                child: Row(
                  children: [
                    Icon(Icons.find_in_page_outlined, size: 18),
                    SizedBox(width: 10),
                    Text('Find in Page'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'bookmarks',
                child: Row(
                  children: [
                    Icon(Icons.bookmarks_outlined, size: 18),
                    SizedBox(width: 10),
                    Text('Bookmarks'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'zapper',
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('uBlock Element Zapper'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'zoom_in',
                child: Row(
                  children: [
                    const Icon(Icons.zoom_in_rounded, size: 18),
                    const SizedBox(width: 10),
                    Text('Zoom In (${(tab.pageZoom * 100).round()}%)'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'zoom_out',
                child: Row(
                  children: [
                    Icon(Icons.zoom_out_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('Zoom Out'),
                  ],
                ),
              ),
              if ((tab.pageZoom - 1.0).abs() > 0.01)
                const PopupMenuItem(
                  value: 'zoom_reset',
                  child: Row(
                    children: [
                      Icon(Icons.center_focus_strong_outlined, size: 18),
                      SizedBox(width: 10),
                      Text('Reset Zoom (100%)'),
                    ],
                  ),
                ),
              PopupMenuItem(
                value: 'mute',
                child: Row(
                  children: [
                    Icon(
                      tab.isMuted
                          ? Icons.volume_up_rounded
                          : Icons.volume_off_rounded,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Text(tab.isMuted ? 'Unmute Tab' : 'Mute Tab'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'ua',
                child: Row(
                  children: [
                    Icon(Icons.devices_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('User-Agent Preset'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'copy_url',
                child: Row(
                  children: [
                    Icon(Icons.copy_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('Copy URL'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'external',
                child: Row(
                  children: [
                    Icon(Icons.open_in_new_rounded, size: 18),
                    SizedBox(width: 10),
                    Text('Open in System Browser'),
                  ],
                ),
              ),
            ],
          ),
        ],
      );

    if (useGlassToolbar) {
      return LiquidGlassSurface(
        tier: LiquidGlassTier.native,
        margin: const EdgeInsets.fromLTRB(8, 4, 8, 6),
        padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
        borderRadius: BorderRadius.circular(18),
        child: toolbarRow,
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        border: Border(
          bottom: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.25),
          ),
        ),
      ),
      child: toolbarRow,
    );
  }

  Widget _buildFindBar(ColorScheme colors) {
    final count = _lastFindResult?.matchCount;
    final activeIdx = _lastFindResult?.activeMatchIndex;
    final matchLabel = (count != null && count > 0)
        ? '${(activeIdx ?? 0) + 1}/$count'
        : (_findController.text.isEmpty ? '' : '0/0');
    final useGlass = !_settings.pureOledBlack && isLiquidGlassEnabled();

    final row = Row(
      children: [
        const Icon(Icons.find_in_page_outlined, size: 17),
        const SizedBox(width: 8),
        Expanded(
          child: TextField(
            controller: _findController,
            focusNode: _findFocusNode,
            decoration: const InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: 'Find in page...',
            ),
            onChanged: (_) => _runFind(forward: true),
            onSubmitted: (_) => _runFind(forward: true),
          ),
        ),
        if (matchLabel.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              matchLabel,
              style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
            ),
          ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
          onPressed: () => _runFind(forward: false),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          onPressed: () => _runFind(forward: true),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close_rounded, size: 18),
          onPressed: _closeFindBar,
        ),
      ],
    );

    if (useGlass) {
      return LiquidGlassSurface(
        tier: LiquidGlassTier.native,
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        borderRadius: BorderRadius.circular(16),
        child: row,
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      color: colors.surfaceContainerHigh,
      child: row,
    );
  }

  Widget _buildTranslateBanner(ColorScheme colors, _BrowserTab tab) {
    final targetName = WebTranslateLanguage.displayNameForCode(
      tab.translatedTargetLang ?? _settings.translateTargetLang,
    );
    final sourceName = tab.detectedSourceLang != null
        ? WebTranslateLanguage.displayNameForCode(tab.detectedSourceLang)
        : 'Auto';
    final progressText = tab.isTranslating
        ? (tab.totalTranslateNodes > 0
            ? 'Translating to $targetName (${tab.translatedNodeCount}/${tab.totalTranslateNodes})...'
            : 'Translating page to $targetName...')
        : (tab.translatedNodeCount > 0
            ? 'Translated ($sourceName → $targetName)${_settings.translateBilingual ? ' · Bilingual' : ''}${_settings.translateEnabled ? ' · Auto ON' : ''}'
            : 'Auto-translate ON ($targetName)${_settings.translateBilingual ? ' · Bilingual' : ''}');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      decoration: BoxDecoration(
        color: _settings.pureOledBlack
            ? const Color(0xFF0A0A0E)
            : colors.primaryContainer.withValues(alpha: 0.25),
        border: Border(
          bottom: BorderSide(
            color: colors.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      child: Row(
        children: [
          if (tab.isTranslating)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.primary,
              ),
            )
          else
            Icon(Icons.translate_rounded, size: 15, color: colors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              progressText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: colors.onSurface,
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: _openTranslateSheet,
            child: const Text('Options', style: TextStyle(fontSize: 12)),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            onPressed: () => _restoreOriginalTab(tab),
            child: const Text('Turn Off', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildZapperBanner(ColorScheme colors) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: const Color(0xFFD32F2F).withValues(alpha: 0.18),
      child: Row(
        children: [
          const Icon(Icons.bolt_rounded, size: 16, color: Color(0xFFE53935)),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'uBlock Element Zapper active — click any annoying element on the page to hide it.',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          TextButton(
            onPressed: _toggleElementZapper,
            child: const Text('Exit Zapper'),
          ),
        ],
      ),
    );
  }

  Widget _buildCloudflareBanner(ColorScheme colors) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      color: colors.primaryContainer.withValues(alpha: 0.35),
      child: Row(
        children: [
          Icon(
            Icons.verified_user_outlined,
            size: 15,
            color: colors.onPrimaryContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: AnymeXText(
              context.l10n.completeAnyCloudflareChallengeThenTap,
              style: TextStyle(
                fontSize: 11.5,
                color: colors.onPrimaryContainer.withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStartPage(ColorScheme colors, _BrowserTab tab) {
    final ruleCount = _snapshot?.totalRuleCount ?? 0;
    final sources = <Source>[];
    if (Get.isRegistered<SourceController>()) {
      final sc = Get.find<SourceController>();
      for (final s in [
        ...sc.installedMangaExtensions,
        ...sc.installedExtensions,
      ]) {
        if ((s.baseUrl?.isNotEmpty ?? false) &&
            !sources.any((x) => x.baseUrl == s.baseUrl)) {
          sources.add(s);
        }
        if (sources.length >= 16) break;
      }
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: (tab.isPrivate
                              ? Colors.deepPurpleAccent
                              : const Color(0xFFE53935))
                          .withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Icon(
                      tab.isPrivate
                          ? Icons.visibility_off_rounded
                          : Icons.shield_rounded,
                      size: 30,
                      color: tab.isPrivate
                          ? Colors.deepPurpleAccent
                          : const Color(0xFFE53935),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tab.isPrivate
                            ? 'AnymeX Private Tab'
                            : 'AnymeX Privacy Browser',
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'uBlock Origin · Max Privacy · $ruleCount active rules',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 22),
              TextField(
                controller: _startSearchController,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText:
                      'Search privately with ${_settings.searchEngine.label} or enter URL...',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: _settings.pureOledBlack
                      ? const Color(0xFF0A0A0E)
                      : colors.surfaceContainer,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: _settings.pureOledBlack
                        ? BorderSide(color: Colors.white.withValues(alpha: 0.16))
                        : BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: colors.primary.withValues(alpha: 0.65),
                    ),
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide.none,
                  ),
                ),
                onSubmitted: (val) {
                  if (val.trim().isEmpty) return;
                  final query = val.trim();
                  _startSearchController.clear();
                  _initAndLoadTab(tab, query);
                },
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  _shieldBadge(
                    colors,
                    Icons.shield_rounded,
                    'uBlock Origin',
                    _settings.ublockEnabled,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.fingerprint_rounded,
                    'Anti-Fingerprint',
                    _settings.antiFingerprinting,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.vpn_lock_rounded,
                    'WebRTC Guard',
                    _settings.blockWebRtcLeak,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.https_rounded,
                    'HTTPS-Only',
                    _settings.httpsOnlyUpgrade,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.cleaning_services_rounded,
                    'Tracker Param Strip',
                    _settings.stripTrackingParams,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.block_rounded,
                    'Popunder Block',
                    _settings.blockPopups,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.contrast_rounded,
                    'Pure OLED Black',
                    _settings.pureOledBlack,
                    onTap: _togglePureOledBlack,
                  ),
                  _shieldBadge(
                    colors,
                    Icons.translate_rounded,
                    _settings.translateEnabled
                        ? 'Translate ON (${WebTranslateLanguage.fromCode(_settings.translateTargetLang).name})'
                        : 'Translate (${WebTranslateLanguage.fromCode(_settings.translateTargetLang).name})',
                    _settings.translateEnabled,
                    onTap: _openTranslateSheet,
                  ),
                ],
              ),
              if (_settings.bookmarks.isNotEmpty) ...[
                const SizedBox(height: 26),
                Text(
                  'BOOKMARKS',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final bm in _settings.bookmarks.take(12))
                      ActionChip(
                        avatar: const Icon(Icons.star_rounded,
                            size: 15, color: Colors.amber),
                        label: Text(
                          bm.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => _initAndLoadTab(tab, bm.url),
                      ),
                  ],
                ),
              ],
              if (sources.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text(
                  'EXTENSION SOURCES',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in sources)
                      ActionChip(
                        avatar: const Icon(Icons.extension_rounded, size: 15),
                        label: Text(s.name ?? _hostFromUrl(s.baseUrl!)),
                        onPressed: () => _initAndLoadTab(tab, s.baseUrl!),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _shieldBadge(
    ColorScheme colors,
    IconData icon,
    String label,
    bool active, {
    VoidCallback? onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap ?? _openShieldPanel,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? colors.primary.withValues(alpha: 0.12)
              : colors.surfaceContainerHighest.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active
                ? colors.primary.withValues(alpha: 0.35)
                : colors.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? colors.primary : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: active ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
