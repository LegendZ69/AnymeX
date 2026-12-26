import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class OcrTextBlock {
  final String text;
  final double confidence;
  final double area;
  final double height;
  final double prominence;

  const OcrTextBlock({
    required this.text,
    this.confidence = 1.0,
    this.area = 0.0,
    this.height = 0.0,
    this.prominence = 0.0,
  });

  factory OcrTextBlock.fromMap(Map<Object?, Object?> map) {
    return OcrTextBlock(
      text: (map['text'] ?? '').toString().trim(),
      confidence: (map['confidence'] as num?)?.toDouble() ?? 1.0,
      area: (map['area'] as num?)?.toDouble() ?? 0.0,
      height: (map['height'] as num?)?.toDouble() ?? 0.0,
      prominence: (map['prominence'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class DroppedImagePayload {
  final Uint8List? bytes;
  final String? filename;
  final String? url;
  final String? path;

  const DroppedImagePayload({
    this.bytes,
    this.filename,
    this.url,
    this.path,
  });

  bool get hasBytes => bytes != null && bytes!.isNotEmpty;
  bool get hasUrl => url != null && url!.trim().isNotEmpty;
  bool get hasPath => path != null && path!.trim().isNotEmpty;
  bool get isEmpty => !hasBytes && !hasUrl && !hasPath;

  factory DroppedImagePayload.fromMap(Map<Object?, Object?> map) {
    final rawBytes = map['bytes'];
    Uint8List? bytes;
    if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
      bytes = rawBytes;
    }
    final rawFilename = map['filename']?.toString().trim();
    final rawUrl = map['url']?.toString().trim();
    final rawPath = map['path']?.toString().trim();
    return DroppedImagePayload(
      bytes: bytes,
      filename: (rawFilename != null && rawFilename.isNotEmpty) ? rawFilename : null,
      url: (rawUrl != null && rawUrl.isNotEmpty) ? rawUrl : null,
      path: (rawPath != null && rawPath.isNotEmpty) ? rawPath : null,
    );
  }
}

class _DropTargetEntry {
  final ValueChanged<bool> onDragStateChanged;
  final ValueChanged<DroppedImagePayload> onImageDropped;

  _DropTargetEntry({
    required this.onDragStateChanged,
    required this.onImageDropped,
  });
}

/// Bridge to native macOS Vision OCR, image pasteboard, and window drag-and-drop helpers.
/// Safely degrades to no-op on platforms where the native channel is unavailable.
class NativeImageSearchBridge {
  static const MethodChannel _channel = MethodChannel('anymex/image_search');
  static final List<_DropTargetEntry> _dropTargets = <_DropTargetEntry>[];
  static bool _handlerInstalled = false;

  static bool get isSupported => !kIsWeb && Platform.isMacOS;

  static void _ensureMethodCallHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_handleIncomingCall);
  }

  static Future<dynamic> _handleIncomingCall(MethodCall call) async {
    if (_dropTargets.isEmpty) return null;
    final active = _dropTargets.last;

    switch (call.method) {
      case 'onDragStateChanged':
        final args = call.arguments;
        final dragging = args is Map ? (args['dragging'] == true) : false;
        active.onDragStateChanged(dragging);
        return true;

      case 'onImageDropped':
        final args = call.arguments;
        if (args is Map<Object?, Object?>) {
          final payload = DroppedImagePayload.fromMap(args);
          if (!payload.isEmpty) {
            active.onImageDropped(payload);
          }
        }
        return true;

      default:
        return null;
    }
  }

  /// Registers an active native macOS drop target for Image Search.
  /// Returns a disposer callback that unregisters the target and disables
  /// native window drag acceptance once no active targets remain.
  static VoidCallback registerDropTarget({
    required ValueChanged<bool> onDragStateChanged,
    required ValueChanged<DroppedImagePayload> onImageDropped,
  }) {
    _ensureMethodCallHandler();
    final wasEmpty = _dropTargets.isEmpty;
    final entry = _DropTargetEntry(
      onDragStateChanged: onDragStateChanged,
      onImageDropped: onImageDropped,
    );
    _dropTargets.add(entry);

    if (wasEmpty && isSupported) {
      unawaited(_setDropEnabled(true));
    }

    var disposed = false;
    return () {
      if (disposed) return;
      disposed = true;
      _dropTargets.remove(entry);
      if (_dropTargets.isEmpty && isSupported) {
        unawaited(_setDropEnabled(false));
      }
    };
  }

  static Future<void> _setDropEnabled(bool enabled) async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<bool>('setDropEnabled', {'enabled': enabled});
    } on MissingPluginException {
      // Ignore on unsupported platforms or tests.
    } on PlatformException {
      // Ignore native channel errors.
    } catch (_) {
      // Ignore unexpected channel errors.
    }
  }

  @visibleForTesting
  static Future<void> handleMethodCallForTest(MethodCall call) =>
      _handleIncomingCall(call);

  static Future<List<OcrTextBlock>> recognizeText(Uint8List bytes) async {
    if (!isSupported || bytes.isEmpty) return const [];
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'recognizeText',
        {'bytes': bytes},
      );
      if (raw == null || raw.isEmpty) return const [];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(OcrTextBlock.fromMap)
          .where((b) => b.text.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    } catch (_) {
      return const [];
    }
  }

  static Future<Uint8List?> readClipboardImage() async {
    if (!isSupported) return null;
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('readClipboardImage');
      if (bytes == null || bytes.isEmpty) return null;
      return bytes;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> writeClipboardImage(Uint8List bytes) async {
    if (!isSupported || bytes.isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'writeClipboardImage',
        {'bytes': bytes},
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } catch (_) {
      return false;
    }
  }
}
