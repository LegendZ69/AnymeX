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

/// Bridge to `macos/Runner/NativeBrowserPrivacyPlugin.swift` for full-scale
/// native `WKContentRuleList` compilation (up to 150k rules per filter list),
/// native WebKit page zoom, popup suppression, and trackpad gestures.
class NativeBrowserPrivacyBridge {
  static const MethodChannel _channel =
      MethodChannel('anymex/native_browser_privacy');

  static bool get isMacOsSupported => Platform.isMacOS;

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
}
