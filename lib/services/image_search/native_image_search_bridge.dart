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

/// Bridge to native macOS Vision OCR and image pasteboard helpers.
/// Safely degrades to no-op on platforms where the native channel is unavailable.
class NativeImageSearchBridge {
  static const MethodChannel _channel = MethodChannel('anymex/image_search');

  static bool get isSupported => !kIsWeb && Platform.isMacOS;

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
