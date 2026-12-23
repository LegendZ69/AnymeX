import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Detected HDR / Dolby Vision dynamic range format of an active video stream.
enum VideoHdrFormat {
  sdr,
  hdr10,
  hdr10Plus,
  hlg,
  dolbyVision;

  bool get isHdr => this != VideoHdrFormat.sdr;

  /// Compact chip badge shown next to the resolution pill in player controls.
  String get badgeLabel => switch (this) {
        VideoHdrFormat.dolbyVision => 'DV',
        VideoHdrFormat.hdr10Plus => 'HDR10+',
        VideoHdrFormat.hdr10 => 'HDR10',
        VideoHdrFormat.hlg => 'HLG',
        VideoHdrFormat.sdr => 'SDR',
      };

  /// Full human-readable label for settings & status descriptions.
  String get displayName => switch (this) {
        VideoHdrFormat.dolbyVision => 'Dolby Vision',
        VideoHdrFormat.hdr10Plus => 'HDR10+',
        VideoHdrFormat.hdr10 => 'HDR10',
        VideoHdrFormat.hlg => 'HLG',
        VideoHdrFormat.sdr => 'SDR',
      };
}

/// Pure classifier combining mpv/player video parameters and optional stream
/// metadata hints (filename, HLS/DASH variant label, codec string) into a
/// normalized [VideoHdrFormat].
VideoHdrFormat classifyVideoHdrFormat({
  String? primaries,
  String? gamma,
  String? colormatrix,
  String? codec,
  String? pixelFormat,
  double? sigPeak,
  double? maxLuma,
  bool? dolbyVisionHint,
  String? metadataHint,
}) {
  final normPrimaries = (primaries ?? '').trim().toLowerCase();
  final normGamma = (gamma ?? '').trim().toLowerCase();
  final normMatrix = (colormatrix ?? '').trim().toLowerCase();
  final normCodec = (codec ?? '').trim().toLowerCase();
  final normPixFmt = (pixelFormat ?? '').trim().toLowerCase();
  final normHint = (metadataHint ?? '').trim().toLowerCase();

  // 1. Dolby Vision (dedicated RPU/dovi codec/metadata or explicit DV stream tags)
  final hasDolbyCodec = normCodec.contains('dovi') ||
      normCodec.contains('dvhe') ||
      normCodec.contains('dvh1') ||
      normCodec.contains('dolby') ||
      normGamma.contains('dolby') ||
      normGamma.contains('dovi') ||
      normMatrix.contains('dolby');
  final hasDolbyText = normHint.isNotEmpty &&
      RegExp(r'(^|[\s._\-\[\(])(dolby[\s._\-]*vision|dovi|dv)($|[\s._\-\]\)])')
          .hasMatch(normHint) &&
      !normHint.contains('dvd');

  if (dolbyVisionHint == true || hasDolbyCodec || hasDolbyText) {
    return VideoHdrFormat.dolbyVision;
  }

  // 2. HDR10+ (SMPTE ST 2094-40 dynamic metadata / explicit HDR10+ stream tag)
  final hasHdr10PlusText = normHint.isNotEmpty &&
      RegExp(r'(^|[\s._\-\[\(])(hdr10\+|hdr10plus)($|[\s._\-\]\)])')
          .hasMatch(normHint);
  if (hasHdr10PlusText) {
    return VideoHdrFormat.hdr10Plus;
  }

  // 3. HLG (Hybrid Log-Gamma / ARIB STD-B67)
  final isHlgGamma = normGamma == 'hlg' ||
      normGamma == 'arib-std-b67' ||
      normGamma.contains('hlg');
  final hasHlgText = normHint.isNotEmpty &&
      RegExp(r'(^|[\s._\-\[\(])hlg($|[\s._\-\]\)])').hasMatch(normHint);
  if (isHlgGamma || hasHlgText) {
    return VideoHdrFormat.hlg;
  }

  // 4. HDR10 / PQ (SMPTE ST 2084 transfer, BT.2020 HDR peak, or explicit HDR10 tag)
  final isPqGamma = normGamma == 'pq' ||
      normGamma == 'smpte2084' ||
      normGamma == 'st2084' ||
      normGamma.contains('pq');
  final hasHdrPeak =
      (sigPeak != null && sigPeak > 1.05) || (maxLuma != null && maxLuma > 250);
  final isWide10Bit = (normPrimaries == 'bt.2020' ||
          normPrimaries == 'bt2020' ||
          normMatrix.contains('bt.2020')) &&
      (normPixFmt.contains('10') ||
          normPixFmt.contains('12') ||
          normPixFmt.contains('p010'));
  final hasHdrText = normHint.isNotEmpty &&
      RegExp(r'(^|[\s._\-\[\(])(hdr10|hdr|pq|bt\.?2020)($|[\s._\-\]\)])')
          .hasMatch(normHint);

  if (isPqGamma || hasHdrPeak || (isWide10Bit && hasHdrText) || hasHdrText) {
    return VideoHdrFormat.hdr10;
  }

  return VideoHdrFormat.sdr;
}

/// Hardware display HDR / Dolby Vision / Extended Dynamic Range capabilities.
@immutable
class DisplayHdrCapabilities {
  final bool hdrSupported;
  final bool dolbyVisionSupported;
  final bool wideGamutSupported;
  final double currentEdrHeadroom;
  final double maxPotentialEdrHeadroom;
  final bool detected;

  const DisplayHdrCapabilities({
    required this.hdrSupported,
    required this.dolbyVisionSupported,
    required this.wideGamutSupported,
    required this.currentEdrHeadroom,
    required this.maxPotentialEdrHeadroom,
    required this.detected,
  });

  static const DisplayHdrCapabilities unknown = DisplayHdrCapabilities(
    hdrSupported: false,
    dolbyVisionSupported: false,
    wideGamutSupported: false,
    currentEdrHeadroom: 1.0,
    maxPotentialEdrHeadroom: 1.0,
    detected: false,
  );

  factory DisplayHdrCapabilities.fromMap(Map<dynamic, dynamic> map) {
    final maxHeadroom =
        (map['maxPotentialEdrHeadroom'] as num?)?.toDouble() ?? 1.0;
    final currentHeadroom =
        (map['currentEdrHeadroom'] as num?)?.toDouble() ?? 1.0;
    final hdr = map['hdrSupported'] == true || maxHeadroom > 1.01;
    final dv = map['dolbyVisionSupported'] == true;
    final p3 = map['wideGamutSupported'] == true;
    return DisplayHdrCapabilities(
      hdrSupported: hdr,
      dolbyVisionSupported: dv,
      wideGamutSupported: p3,
      currentEdrHeadroom: currentHeadroom,
      maxPotentialEdrHeadroom: maxHeadroom,
      detected: true,
    );
  }

  String get summaryLabel {
    if (!detected) return 'Display HDR auto-detected by player';
    if (hdrSupported) {
      final headroom = maxPotentialEdrHeadroom > 1.01
          ? ' · ${maxPotentialEdrHeadroom.toStringAsFixed(1)}× EDR'
          : '';
      if (dolbyVisionSupported) {
        return 'HDR · Dolby Vision$headroom';
      }
      return 'HDR Display$headroom';
    }
    if (wideGamutSupported) {
      return 'SDR Display (Display P3)';
    }
    return 'SDR Display';
  }
}

/// Cross-platform bridge querying native display HDR / Dolby Vision / EDR
/// capabilities on macOS and iOS (with graceful fallbacks elsewhere).
class DisplayHdrService {
  DisplayHdrService._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final DisplayHdrService instance = DisplayHdrService._();

  static const MethodChannel _channel = MethodChannel('anymex/display_hdr');

  final _controller = StreamController<DisplayHdrCapabilities>.broadcast();
  DisplayHdrCapabilities? _cached;

  Stream<DisplayHdrCapabilities> get onCapabilitiesChanged =>
      _controller.stream;

  DisplayHdrCapabilities get cached =>
      _cached ?? DisplayHdrCapabilities.unknown;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onCapabilitiesChanged' && call.arguments is Map) {
      final caps = DisplayHdrCapabilities.fromMap(
        call.arguments as Map<dynamic, dynamic>,
      );
      _cached = caps;
      if (!_controller.isClosed) {
        _controller.add(caps);
      }
    }
  }

  Future<DisplayHdrCapabilities> getCapabilities({bool refresh = false}) async {
    if (!refresh && _cached != null) return _cached!;
    if (!Platform.isMacOS && !Platform.isIOS) {
      _cached = DisplayHdrCapabilities.unknown;
      return _cached!;
    }
    try {
      final raw = await _channel.invokeMethod<dynamic>('getCapabilities');
      if (raw is Map) {
        final caps = DisplayHdrCapabilities.fromMap(raw);
        _cached = caps;
        return caps;
      }
    } catch (_) {
      // MissingPluginException in unit tests or unsupported targets.
    }
    _cached ??= DisplayHdrCapabilities.unknown;
    return _cached!;
  }
}
