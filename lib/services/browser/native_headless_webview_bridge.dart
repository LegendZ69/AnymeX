import 'dart:io';

import 'package:anymex_extension_runtime_bridge/AnymeXBridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Wires desktop sidecar `android.webkit.WebView` commands to the native
/// headless WKWebView plugin on macOS so extensions using KeiyoushiWebView
/// (e.g., Comix, MangaFire) execute JavaScript and ES modules natively.
class NativeHeadlessWebViewBridge {
  static const MethodChannel _channel = MethodChannel('anymex/headless_webview');
  static bool _initialized = false;
  static final Map<String, Future<void>> _sessionQueues = <String, Future<void>>{};

  static void init() {
    if (_initialized) return;
    _initialized = true;

    if (!Platform.isMacOS) {
      AnymeXRuntimeBridge.onWebViewCommand = (command) async {
        AnymeXRuntimeBridge.sendWebViewEvent({
          'op': 'unsupported',
          'sessionId': command['sessionId']?.toString() ?? '',
        });
      };
      return;
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onWebViewEvent' && call.arguments is Map) {
        final raw = Map<String, dynamic>.from(call.arguments as Map);
        AnymeXRuntimeBridge.sendWebViewEvent(raw);
      }
      return null;
    });

    AnymeXRuntimeBridge.onWebViewCommand = (command) {
      final sessionId = command['sessionId']?.toString() ?? '_global';
      final op = command['op']?.toString() ?? '';
      final prev = _sessionQueues[sessionId] ?? Future<void>.value();
      final next = prev.then((_) async {
        try {
          await _channel.invokeMethod('handleCommand', command);
        } on MissingPluginException {
          AnymeXRuntimeBridge.sendWebViewEvent({
            'op': 'unsupported',
            'sessionId': sessionId,
          });
        } catch (e) {
          debugPrint('[HeadlessWebViewBridge] Command error ($op): $e');
        }
      });
      if (op == 'destroy') {
        _sessionQueues.remove(sessionId);
      } else {
        _sessionQueues[sessionId] = next;
      }
      return next;
    };
  }
}
