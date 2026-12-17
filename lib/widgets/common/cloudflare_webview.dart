import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:webview_all/webview_all.dart';
import 'package:get/get.dart';
import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';

class CloudflareBypassWebView extends StatefulWidget {
  final String url;

  const CloudflareBypassWebView({super.key, required this.url});

  @override
  State<CloudflareBypassWebView> createState() =>
      _CloudflareBypassWebViewState();
}

class _CloudflareBypassWebViewState extends State<CloudflareBypassWebView> {
  late final WebViewController _controller;
  bool _isLoading = true;
  double _progress = 0.0;
  bool _synced = false;
  bool _initialLoad = true;
  bool _isClosing = false;
  String? _initialClearance;
  final Set<String> _visitedUrls = <String>{};

  Uri get _parsedUri => Uri.parse(widget.url);

  String get _displayHost =>
      _parsedUri.host.isNotEmpty ? _parsedUri.host : widget.url;

  void _recordUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.isEmpty) return;
    final parsed = Uri.tryParse(rawUrl);
    if (parsed == null ||
        !parsed.hasScheme ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      return;
    }
    _visitedUrls.add(parsed.toString());
  }

  @override
  void initState() {
    super.initState();
    _recordUrl(widget.url);
    _initCookieBaseline();
    _initController();
  }

  void _initController() {
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            _recordUrl(url);
            if (mounted) setState(() => _isLoading = true);
          },
          onPageFinished: (url) async {
            _recordUrl(url);
            if (mounted) {
              setState(() {
                _isLoading = false;
                _progress = 1.0;
              });
            }

            final cleared = await _syncCookiesAndUserAgent();
            _initialLoad = false;
            if (cleared && mounted) {
              setState(() => _synced = true);
              snackBar(context.l10n.cloudflareChallengeSolved);
              await Future.delayed(const Duration(milliseconds: 600));
              if (!mounted) return;
              _isClosing = true;
              Navigator.of(context).pop(true);
            }
          },
          onProgress: (progress) {
            if (mounted) {
              setState(() => _progress = progress / 100);
            }
          },
          onNavigationRequest: (action) {
            _recordUrl(action.url);
            return NavigationDecision.navigate;
          },
        ),
      );

    final hostLower = _parsedUri.host.toLowerCase();
    final userAgent = AnymeXRuntimeBridge.userAgentMap[hostLower] ??
        AnymeXRuntimeBridge.userAgentMap[hostLower.replaceFirst('www.', '')];
    if (userAgent != null && userAgent.isNotEmpty) {
      _controller.setUserAgent(userAgent);
    }

    _controller.loadRequest(Uri.parse(widget.url));
  }

  Future<void> _initCookieBaseline() async {
    try {
      final uri = _parsedUri;
      if (uri.hasScheme && uri.host.isNotEmpty) {
        final origin = '${uri.scheme}://${uri.host}';
        final cookieManager = WebViewCookieManager();
        final cookies = await cookieManager.getCookies(domain: Uri.parse(origin));
        for (final c in cookies) {
          if (c.name == 'cf_clearance') {
            _initialClearance = c.value.toString();
            break;
          }
        }
      }
    } catch (_) {}
  }

  Future<bool> _isChallengeActive() async {
    try {
      final result = await _controller.runJavaScriptReturningResult('''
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

  Future<bool> _syncCookiesAndUserAgent() async {
    String currentUrl = widget.url;
    try {
      currentUrl = await _controller.currentUrl() ?? widget.url;
    } catch (_) {}
    _recordUrl(currentUrl);

    final uri = Uri.tryParse(currentUrl);
    final currentOrigin = (uri != null && uri.hasScheme && uri.host.isNotEmpty)
        ? '${uri.scheme}://${uri.host}'
        : currentUrl;
    final initialOrigin = (_parsedUri.hasScheme && _parsedUri.host.isNotEmpty)
        ? '${_parsedUri.scheme}://${_parsedUri.host}'
        : currentOrigin;

    final queryUris = <Uri>[];
    final seenQueryKeys = <String>{};
    void addQueryUri(Uri? u) {
      if (u == null || !u.hasScheme || u.host.isEmpty) return;
      final originUri = Uri(scheme: u.scheme, host: u.host);
      if (seenQueryKeys.add(originUri.toString())) {
        queryUris.add(originUri);
      }
      if (u.path.isNotEmpty && u.path != '/') {
        final fullKey = '${u.scheme}://${u.host}${u.path}';
        if (seenQueryKeys.add(fullKey)) {
          queryUris.add(Uri(scheme: u.scheme, host: u.host, path: u.path));
        }
      }
    }

    addQueryUri(_parsedUri);
    addQueryUri(uri);
    for (final visited in List<String>.from(_visitedUrls)) {
      addQueryUri(Uri.tryParse(visited));
    }

    final cookieManager = WebViewCookieManager();
    final cookiesByOrigin = <String, Map<String, WebViewCookie>>{};

    for (final q in queryUris) {
      final originKey = '${q.scheme}://${q.host.toLowerCase()}';
      try {
        final list = await cookieManager.getCookies(domain: q);
        if (list.isNotEmpty) {
          final bucket =
              cookiesByOrigin.putIfAbsent(originKey, () => <String, WebViewCookie>{});
          for (final c in list) {
            if (c.name.trim().isEmpty) continue;
            final dedupeKey =
                '${c.domain.toLowerCase()}|${c.path}|${c.name}';
            bucket[dedupeKey] = c;
          }
        }
      } catch (_) {}
    }

    // Fallback to document.cookie when native cookie store read yields nothing
    // for the active origin (e.g. platforms with limited cookie store APIs).
    final currentOriginKey = currentOrigin.toLowerCase();
    if ((cookiesByOrigin[currentOriginKey]?.isEmpty ?? true) &&
        uri != null &&
        uri.host.isNotEmpty) {
      try {
        final docCookie =
            await _controller.runJavaScriptReturningResult('document.cookie');
        final str = docCookie.toString();
        if (str.isNotEmpty && str != 'null') {
          final clean = str.startsWith('"') && str.endsWith('"') && str.length >= 2
              ? str.substring(1, str.length - 1)
              : str;
          final bucket = cookiesByOrigin.putIfAbsent(
              currentOriginKey, () => <String, WebViewCookie>{});
          for (final part in clean.split(';')) {
            final trimmed = part.trim();
            final idx = trimmed.indexOf('=');
            if (idx > 0) {
              final name = trimmed.substring(0, idx).trim();
              final value = trimmed.substring(idx + 1).trim();
              if (name.isEmpty) continue;
              final c = WebViewCookie(
                name: name,
                value: value,
                domain: uri.host,
                path: '/',
              );
              bucket['${uri.host.toLowerCase()}|/|$name'] = c;
            }
          }
        }
      } catch (_) {}
    }

    final networkManager =
        Get.isRegistered<NetworkManager>() ? Get.find<NetworkManager>() : null;

    bool hasFreshClearance = false;
    for (final entry in cookiesByOrigin.entries) {
      final origin = entry.key;
      final cookies = entry.value.values.toList();
      if (cookies.isEmpty) continue;

      final originUri = Uri.tryParse(origin);
      final cookieString =
          cookies.map((c) => '${c.name}=${c.value}').join('; ');
      final structured = cookies
          .map((c) => <String, dynamic>{
                'name': c.name,
                'value': c.value,
                'domain': c.domain.isNotEmpty
                    ? c.domain
                    : (originUri?.host ?? ''),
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

      if (networkManager != null && originUri != null) {
        networkManager.cookieManager.saveWebViewCookies(originUri, cookies);
        networkManager.markHostSynced(originUri.host);
      }

      for (final c in cookies) {
        if (c.name == 'cf_clearance') {
          final val = c.value.toString();
          if (_initialClearance == null || val != _initialClearance) {
            hasFreshClearance = true;
          }
          break;
        }
      }
    }

    try {
      final uaResult =
          await _controller.runJavaScriptReturningResult('navigator.userAgent');
      final ua = uaResult.toString().replaceAll('"', '');
      if (ua.isNotEmpty && ua != 'null') {
        final targetOrigins = <String>{currentOrigin, initialOrigin};
        for (final targetOrigin in targetOrigins) {
          final targetUri = Uri.tryParse(targetOrigin);
          if (targetUri == null || targetUri.host.isEmpty) continue;
          await AnymeXRuntimeBridge.setUserAgent(targetOrigin, ua);
          networkManager?.saveHostUserAgent(targetUri.host, ua);
        }
      }
    } catch (_) {}

    final isChallenging = await _isChallengeActive();
    return hasFreshClearance && !isChallenging && !_initialLoad;
  }

  void _onSyncPressed() async {
    await _syncCookiesAndUserAgent();
    if (mounted) {
      setState(() => _synced = true);
      snackBar(context.l10n.cookiesUserAgentSynced);
      _isClosing = true;
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _onClosePressed() async {
    if (_isClosing) return;
    _isClosing = true;
    // Sync cookies on close too so logins performed on SPA sites (which don't
    // fire onPageFinished after fetch-based sign-in) are always captured.
    try {
      await _syncCookiesAndUserAgent();
    } catch (_) {}
    if (mounted) {
      Navigator.of(context).pop(_synced);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return PopScope(
      canPop: _isClosing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _onClosePressed();
        }
      },
      child: Scaffold(
        backgroundColor: colors.surface,
        body: SafeArea(
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(4, 8, 8, 12),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: colors.onSurface),
                      onPressed: _onClosePressed,
                      tooltip: context.l10n.close,
                    ),
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.shield_rounded,
                        color: colors.primary,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnymeXText(
                            context.l10n.bypassCloudflare,
                            style: TextStyle(
                              color: colors.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          AnymeXText(
                            _displayHost,
                            style: TextStyle(
                              color: colors.onSurface.withValues(alpha: 0.55),
                              fontSize: 11,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: _isLoading
                          ? Padding(
                              key: const ValueKey('loading'),
                              padding: const EdgeInsets.all(8.0),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.primary,
                                ),
                              ),
                            )
                          : TextButton.icon(
                              key: ValueKey(_synced),
                              onPressed: _onSyncPressed,
                              icon: Icon(
                                _synced
                                    ? Icons.check_circle_rounded
                                    : Icons.sync_rounded,
                                size: 18,
                                color:
                                    _synced ? colors.primary : colors.onSurface,
                              ),
                              label: AnymeXText(
                                _synced
                                    ? context.l10n.syncedExclaim
                                    : context.l10n.syncCookies,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _synced
                                      ? colors.primary
                                      : colors.onSurface,
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              if (_progress > 0 && _progress < 1)
                LinearProgressIndicator(
                  value: _progress,
                  backgroundColor: colors.surfaceContainerHighest,
                  color: colors.primary,
                  minHeight: 2,
                ),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: colors.primaryContainer.withValues(alpha: 0.35),
                child: Row(
                  children: [
                    Icon(Icons.info_outline_rounded,
                        size: 14,
                        color: colors.onPrimaryContainer
                            .withValues(alpha: 0.8)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: AnymeXText(
                        context.l10n.completeAnyCloudflareChallengeThenTap,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onPrimaryContainer
                              .withValues(alpha: 0.8),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: WebViewWidget(
                  controller: _controller,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

extension CloudflareBypassNavigation on BuildContext {
  Future<void> openCloudflareBypass(String url) async {
    navigate(
      () => CloudflareBypassWebView(url: url),
    );
  }
}
