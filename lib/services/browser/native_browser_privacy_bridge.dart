import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:webview_all/webview_all.dart';

class NativeRuleListPayload {
  const NativeRuleListPayload({
    required this.id,
    required this.hash,
    required this.rulesJson,
  });

  final String id;
  final String hash;
  final String rulesJson;

  Map<String, String> toMap() => {
        'id': id,
        'hash': hash,
        'rulesJson': rulesJson,
      };
}

class NativeRuleAttachResult {
  const NativeRuleAttachResult({
    required this.attached,
    required this.failed,
    this.errors = const [],
  });

  final int attached;
  final int failed;
  final List<String> errors;
}

class NativeNavigationState {
  const NativeNavigationState({
    required this.canGoBack,
    required this.canGoForward,
    this.backCount = 0,
    this.forwardCount = 0,
    this.url = '',
    this.title = '',
  });

  final bool canGoBack;
  final bool canGoForward;
  final int backCount;
  final int forwardCount;
  final String url;
  final String title;
}

class NativeSecurityInfo {
  const NativeSecurityInfo({
    required this.url,
    required this.hasOnlySecureContent,
    required this.hasServerTrust,
    required this.isTrusted,
    this.subject,
    this.commonName,
    this.issuer,
    this.validFromMs,
    this.validUntilMs,
    this.chainSummaries = const [],
  });

  final String url;
  final bool hasOnlySecureContent;
  final bool hasServerTrust;
  final bool isTrusted;
  final String? subject;
  final String? commonName;
  final String? issuer;
  final int? validFromMs;
  final int? validUntilMs;
  final List<String> chainSummaries;
}

typedef NativeNavigationStateCallback = void Function(
  int webViewId,
  NativeNavigationState state,
);

/// Bridge to `macos/Runner/NativeBrowserPrivacyPlugin.swift` for full-scale
/// native `WKContentRuleList` compilation (up to 150k rules per filter list),
/// native WebKit page zoom, popup suppression, live KVO navigation state,
/// live TLS certificate inspection, and trackpad gestures.
class NativeBrowserPrivacyBridge {
  static const MethodChannel _channel =
      MethodChannel('anymex/native_browser_privacy');

  static bool _handlerInstalled = false;
  static final Set<NativeNavigationStateCallback> _navListeners = {};

  static bool get isMacOsSupported => Platform.isMacOS;

  static void _ensureChannelHandler() {
    if (_handlerInstalled || !isMacOsSupported) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNavigationStateChanged') {
        final args = call.arguments;
        if (args is Map) {
          final webViewId = (args['webViewId'] as num?)?.toInt();
          if (webViewId == null) return;
          final state = NativeNavigationState(
            canGoBack: args['canGoBack'] == true,
            canGoForward: args['canGoForward'] == true,
            backCount: (args['backCount'] as num?)?.toInt() ?? 0,
            forwardCount: (args['forwardCount'] as num?)?.toInt() ?? 0,
            url: args['url']?.toString() ?? '',
            title: args['title']?.toString() ?? '',
          );
          for (final listener in List<NativeNavigationStateCallback>.from(_navListeners)) {
            try {
              listener(webViewId, state);
            } catch (_) {}
          }
        }
      }
    });
  }

  static VoidCallback addNavigationStateListener(
    NativeNavigationStateCallback listener,
  ) {
    _ensureChannelHandler();
    _navListeners.add(listener);
    return () => _navListeners.remove(listener);
  }

  /// Resolves the underlying `WKWebView` identifier from a `webview_all`
  /// [WebViewController] on macOS/iOS.
  static int? extractWebViewId(WebViewController controller) {
    if (!Platform.isMacOS && !Platform.isIOS) return null;
    try {
      final id = (controller.platform as dynamic).webViewIdentifier;
      if (id is int) return id;
    } catch (_) {}
    return null;
  }

  static Future<bool> configureWebView(
    WebViewController controller, {
    required bool blockPopups,
    required bool fraudWarning,
    bool backForwardGestures = true,
    double? pageZoom,
    bool? pureOledBlack,
  }) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      // Ensure the underlying WKWebView instance is materialized on the host.
      await controller.currentUrl();
      return await _channel.invokeMethod<bool>('configureWebView', {
            'webViewId': webViewId,
            'blockPopups': blockPopups,
            'fraudWarning': fraudWarning,
            'backForwardGestures': backForwardGestures,
            if (pageZoom != null) 'pageZoom': pageZoom,
            if (pureOledBlack != null) 'pureOledBlack': pureOledBlack,
          }) ??
          false;
    } catch (e) {
      debugPrint('NativeBrowserPrivacyBridge.configureWebView failed: $e');
      return false;
    }
  }

  static Future<bool> setOledDarkAppearance(
    WebViewController controller,
    bool enabled,
  ) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      return await _channel.invokeMethod<bool>('setOledDarkAppearance', {
            'webViewId': webViewId,
            'enabled': enabled,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setPageZoom(
    WebViewController controller,
    double zoom,
  ) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      return await _channel.invokeMethod<bool>('setPageZoom', {
            'webViewId': webViewId,
            'zoom': zoom,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<NativeRuleAttachResult> attachRuleLists(
    WebViewController controller,
    List<NativeRuleListPayload> lists,
  ) async {
    if (!isMacOsSupported) {
      return const NativeRuleAttachResult(attached: 0, failed: 0);
    }
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) {
      return const NativeRuleAttachResult(
        attached: 0,
        failed: 1,
        errors: ['Missing WKWebView identifier'],
      );
    }
    try {
      await controller.currentUrl();
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'attachRuleLists',
        {
          'webViewId': webViewId,
          'lists': lists.map((e) => e.toMap()).toList(),
        },
      );
      if (res == null) {
        return const NativeRuleAttachResult(attached: 0, failed: 0);
      }
      return NativeRuleAttachResult(
        attached: (res['attached'] as num?)?.toInt() ?? 0,
        failed: (res['failed'] as num?)?.toInt() ?? 0,
        errors: (res['errors'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
      );
    } catch (e) {
      debugPrint('NativeBrowserPrivacyBridge.attachRuleLists failed: $e');
      return NativeRuleAttachResult(
        attached: 0,
        failed: lists.length,
        errors: [e.toString()],
      );
    }
  }

  static Future<bool> detachRuleLists(WebViewController controller) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      return await _channel.invokeMethod<bool>('detachRuleLists', {
            'webViewId': webViewId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> clearRuleCache() async {
    if (!isMacOsSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('clearRuleCache') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> observeNavigationState(
    WebViewController controller,
  ) async {
    if (!isMacOsSupported) return false;
    _ensureChannelHandler();
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      await controller.currentUrl();
      return await _channel.invokeMethod<bool>('observeNavigationState', {
            'webViewId': webViewId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stopObservingNavigationState(
    WebViewController controller,
  ) async {
    if (!isMacOsSupported) return;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return;
    try {
      await _channel.invokeMethod<bool>('stopObservingNavigationState', {
        'webViewId': webViewId,
      });
    } catch (_) {}
  }

  static Future<NativeNavigationState?> getNavigationState(
    WebViewController controller,
  ) async {
    if (!isMacOsSupported) return null;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return null;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getNavigationState',
        {'webViewId': webViewId},
      );
      if (res == null) return null;
      return NativeNavigationState(
        canGoBack: res['canGoBack'] == true,
        canGoForward: res['canGoForward'] == true,
        backCount: (res['backCount'] as num?)?.toInt() ?? 0,
        forwardCount: (res['forwardCount'] as num?)?.toInt() ?? 0,
        url: res['url']?.toString() ?? '',
        title: res['title']?.toString() ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  static Future<bool> goBack(WebViewController controller) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      return await _channel.invokeMethod<bool>('goBack', {
            'webViewId': webViewId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> goForward(WebViewController controller) async {
    if (!isMacOsSupported) return false;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return false;
    try {
      return await _channel.invokeMethod<bool>('goForward', {
            'webViewId': webViewId,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<NativeSecurityInfo?> getSecurityInfo(
    WebViewController controller,
  ) async {
    if (!isMacOsSupported) return null;
    final webViewId = extractWebViewId(controller);
    if (webViewId == null) return null;
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'getSecurityInfo',
        {'webViewId': webViewId},
      );
      if (res == null) return null;
      return NativeSecurityInfo(
        url: res['url']?.toString() ?? '',
        hasOnlySecureContent: res['hasOnlySecureContent'] == true,
        hasServerTrust: res['hasServerTrust'] == true,
        isTrusted: res['isTrusted'] == true,
        subject: res['subject']?.toString(),
        commonName: res['commonName']?.toString(),
        issuer: res['issuer']?.toString(),
        validFromMs: (res['validFromMs'] as num?)?.toInt(),
        validUntilMs: (res['validUntilMs'] as num?)?.toInt(),
        chainSummaries: (res['chainSummaries'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
      );
    } catch (_) {
      return null;
    }
  }
}
