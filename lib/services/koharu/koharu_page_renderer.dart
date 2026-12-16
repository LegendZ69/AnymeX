import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:anymex/services/koharu/koharu_font_loader.dart';
import 'package:anymex/services/koharu/koharu_models.dart';

/// Paints Koharu text layers faithfully onto a Flutter [Canvas] in page-pixel coordinates,
/// matching Better Koharu `koharu-renderer` typography and comic balloon fitting.
///
/// Reused by both:
/// 1. The live `.khr` Reader page materializer (`KoharuNativeReaderService`), and
/// 2. The full-resolution offscreen flattener when syncing `.khr` → Mangayomi CBZ/local folder.
class KoharuPageRenderer {
  const KoharuPageRenderer();

  static const double _minFontSize = 9.0;
  static const double _freeTextDefaultMaxFontSize = 24.0;
  static const double _bubbleInset = 4.0;
  static const double _lineHeightRatio = 1.2;
  static const int _comicMaxLines = 64;
  static const double _comicLineOverflowPenalty = 1000000.0;
  static const double _hyphenPenalty = 2000.0;

  /// Preloads any Koharu-cached font binaries referenced by [scene] or [fallbackFonts]
  /// into Flutter's [FontLoader] so [paintTextLayers] renders with the actual comic font
  /// (e.g. `CCWildWords Regular.otf`) instead of falling back to the OS system font.
  Future<void> preloadFonts(
    KoharuPageScene scene, {
    List<String> fallbackFonts = const ['CCWildWords'],
  }) async {
    final families = <String>{
      for (final f in fallbackFonts)
        if (f.trim().isNotEmpty) f.trim(),
      for (final layer in scene.textLayers)
        if (layer.preferredFont != null &&
            layer.preferredFont!.trim().isNotEmpty)
          layer.preferredFont!.trim(),
    };
    if (families.isEmpty) return;
    await KoharuFontLoader.ensureFontsLoaded(families);
  }

  /// Paints all visible translated text layers of [scene] in native page coordinates.
  void paintTextLayers(
    Canvas canvas,
    KoharuPageScene scene, {
    List<String> fallbackFonts = const ['CCWildWords'],
    bool showSourceWhenUntranslated = false,
    String? highlightedLayerId,
  }) {
    for (final layer in scene.textLayers) {
      if (!layer.visible || layer.opacity <= 0) continue;
      final text = _effectiveText(
        layer,
        showSourceWhenUntranslated: showSourceWhenUntranslated,
      );
      if (text == null) continue;

      paintSingleTextLayer(
        canvas,
        layer,
        text: text,
        fallbackFonts: fallbackFonts,
        highlighted:
            highlightedLayerId != null && highlightedLayerId == layer.id,
      );
    }
  }

  /// Paints a single [KoharuTextLayer] in page coordinates.
  void paintSingleTextLayer(
    Canvas canvas,
    KoharuTextLayer layer, {
    required String text,
    List<String> fallbackFonts = const ['CCWildWords'],
    bool highlighted = false,
  }) {
    final bounds = layer.bounds;
    if (bounds.width <= 1 || bounds.height <= 1) return;

    final rect = Rect.fromLTWH(
      bounds.x,
      bounds.y,
      bounds.width,
      bounds.height,
    );

    canvas.save();
    if (layer.angleDegrees.abs() > 0.05) {
      final center = rect.center;
      canvas.translate(center.dx, center.dy);
      canvas.rotate(layer.angleDegrees * math.pi / 180.0);
      canvas.translate(-center.dx, -center.dy);
    }

    if (highlighted) {
      final highlightPaint = Paint()
        ..color = const Color(0x334F46E5)
        ..style = PaintingStyle.fill;
      final borderPaint = Paint()
        ..color = const Color(0xCC4F46E5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(6));
      canvas.drawRRect(rrect, highlightPaint);
      canvas.drawRRect(rrect, borderPaint);
    }

    final fillColor = _rgbaColor(
      layer.color,
      defaultColor: const Color(0xFF000000),
      opacity: layer.opacity,
    );
    final strokeWidth = (layer.strokeWidth ?? 0.0).clamp(0.0, 24.0);
    final strokeColor = strokeWidth > 0
        ? _rgbaColor(
            layer.strokeColor,
            defaultColor: const Color(0xFFFFFFFF),
            opacity: layer.opacity,
          )
        : null;

    final fontFamilies = _resolveFontChain(layer.preferredFont, fallbackFonts);
    final primaryFont = fontFamilies.isNotEmpty ? fontFamilies.first : null;
    final fallbacks = fontFamilies.length > 1
        ? fontFamilies.sublist(1)
        : const <String>[];

    final fontWeight = _mapFontWeight(layer.fontWeight);
    final fontStyle = _mapFontStyle(layer.fontStyle);
    final textAlign = _resolveTextAlign(
      layer.alignment,
      isVertical: layer.isVertical,
    );

    if (layer.isVertical) {
      _paintVerticalText(
        canvas,
        rect,
        text: text,
        layer: layer,
        primaryFont: primaryFont,
        fallbacks: fallbacks,
        fontWeight: fontWeight,
        fontStyle: fontStyle,
        textAlign: textAlign,
        fillColor: fillColor,
        strokeColor: strokeColor,
        strokeWidth: strokeWidth,
      );
    } else {
      _paintHorizontalText(
        canvas,
        rect,
        text: text,
        layer: layer,
        primaryFont: primaryFont,
        fallbacks: fallbacks,
        fontWeight: fontWeight,
        fontStyle: fontStyle,
        textAlign: textAlign,
        fillColor: fillColor,
        strokeColor: strokeColor,
        strokeWidth: strokeWidth,
      );
    }

    canvas.restore();
  }

  /// Flattens a composited raster image + Koharu text layers into a full-resolution PNG.
  Future<Uint8List> flattenPageToPngBytes({
    required Uint8List baseRasterBytes,
    required KoharuPageScene scene,
    List<String> fallbackFonts = const ['CCWildWords'],
  }) async {
    await preloadFonts(scene, fallbackFonts: fallbackFonts);

    final codec = await ui.instantiateImageCodec(baseRasterBytes);
    final frame = await codec.getNextFrame();
    final baseImage = frame.image;

    try {
      final width = baseImage.width;
      final height = baseImage.height;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      );

      canvas.drawImage(baseImage, Offset.zero, Paint());

      // Scale text coordinates if base image resolution differs from scene page size.
      final scaleX = scene.width > 0 ? width / scene.width : 1.0;
      final scaleY = scene.height > 0 ? height / scene.height : 1.0;
      if ((scaleX - 1.0).abs() > 0.001 || (scaleY - 1.0).abs() > 0.001) {
        canvas.save();
        canvas.scale(scaleX, scaleY);
        paintTextLayers(canvas, scene, fallbackFonts: fallbackFonts);
        canvas.restore();
      } else {
        paintTextLayers(canvas, scene, fallbackFonts: fallbackFonts);
      }

      final picture = recorder.endRecording();
      final rendered = await picture.toImage(width, height);
      try {
        final byteData = await rendered.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (byteData == null) {
          throw StateError('Failed to encode flattened Koharu page to PNG.');
        }
        return byteData.buffer.asUint8List();
      } finally {
        rendered.dispose();
        picture.dispose();
      }
    } finally {
      baseImage.dispose();
      codec.dispose();
    }
  }

  static List<String> _resolveFontChain(
    String? preferredFont,
    List<String> fallbackFonts,
  ) {
    final result = <String>[];
    void addUnique(String? name) {
      if (name == null) return;
      final trimmed = name.trim();
      if (trimmed.isEmpty) return;
      if (!result.any((f) => f.toLowerCase() == trimmed.toLowerCase())) {
        result.add(trimmed);
      }
    }

    addUnique(preferredFont);
    for (final f in fallbackFonts) {
      addUnique(f);
    }
    addUnique('Arial');
    return result;
  }

  static String? _effectiveText(
    KoharuTextLayer layer, {
    required bool showSourceWhenUntranslated,
  }) {
    final tr = layer.translation?.trim();
    if (tr != null && tr.isNotEmpty) return tr;
    if (showSourceWhenUntranslated) {
      final src = layer.sourceText?.trim();
      if (src != null && src.isNotEmpty) return src;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Horizontal layout & painting (matches Koharu v0.83.5 TextRenderer + Layout)
  // ---------------------------------------------------------------------------

  void _paintHorizontalText(
    Canvas canvas,
    Rect rect, {
    required String text,
    required KoharuTextLayer layer,
    required String? primaryFont,
    required List<String> fallbacks,
    required FontWeight fontWeight,
    required FontStyle fontStyle,
    required TextAlign textAlign,
    required Color fillColor,
    required Color? strokeColor,
    required double strokeWidth,
  }) {
    final normalizedText = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final isBubble = layer.isBubble || layer.balloonContour.length >= 3;
    final inset = isBubble ? _bubbleInset : 0.0;
    final availW = math.max(1.0, rect.width - inset * 2.0);
    final availH = math.max(1.0, rect.height - inset * 2.0);
    final isPointText = !isBubble && layer.layoutKind == 'point';

    TextStyle styleFor(double fontSize, {Paint? foreground, Color? color}) {
      return TextStyle(
        fontFamily: primaryFont,
        fontFamilyFallback: fallbacks,
        fontSize: fontSize,
        fontWeight: fontWeight,
        fontStyle: fontStyle,
        color: foreground == null ? color : null,
        foreground: foreground,
      );
    }

    TextPainter measureLine(String lineText, double fontSize) {
      return TextPainter(
        text: TextSpan(
          text: lineText,
          style: styleFor(fontSize, color: fillColor),
        ),
        textDirection: _detectTextDirection(lineText),
      )..layout();
    }

    if (isPointText) {
      final fontSize =
          (layer.fontSize != null && layer.fontSize! > 0)
              ? layer.fontSize!
              : _freeTextDefaultMaxFontSize;
      final lines = normalizedText.split('\n');
      final lineHeightPx = fontSize * _lineHeightRatio;
      final painters = [for (final l in lines) measureLine(l, fontSize)];
      final maxLineW = painters.fold<double>(
        0.0,
        (m, p) => math.max(m, p.width),
      );
      final firstBaseline = painters.isNotEmpty
          ? painters.first.computeDistanceToActualBaseline(
              TextBaseline.alphabetic,
            )
          : fontSize;

      for (var i = 0; i < lines.length; i++) {
        final lineText = lines[i];
        if (lineText.isEmpty) continue;
        final lp = painters[i];
        final lineBaseline = lp.computeDistanceToActualBaseline(
          TextBaseline.alphabetic,
        );
        final x = switch (textAlign) {
          TextAlign.center => rect.left + (maxLineW - lp.width) * 0.5,
          TextAlign.end || TextAlign.right => rect.left + (maxLineW - lp.width),
          _ => rect.left,
        };
        final y = rect.top + (firstBaseline + i * lineHeightPx) - lineBaseline;
        _paintLineWithOptionalStroke(
          canvas,
          lineText,
          Offset(x, y),
          fontSize: fontSize,
          styleFor: styleFor,
          fillColor: fillColor,
          strokeColor: strokeColor,
          strokeWidth: strokeWidth,
          fillPainter: lp,
        );
      }
      return;
    }

    final automaticMax = isBubble ? availW : _freeTextDefaultMaxFontSize;
    final maximum = layer.autoFit
        ? automaticMax
        : (layer.fontSize != null && layer.fontSize! > 0
            ? layer.fontSize!
            : automaticMax);
    final minimum = math.min(_minFontSize, maximum);

    if (isBubble) {
      final contour = [
        for (final pt in layer.balloonContour)
          KoharuPoint(pt.x - inset, pt.y - inset),
      ];
      final balloon = _ComicBalloon(
        width: availW,
        height: availH,
        contour: contour,
        minimumAir: _bubbleInset,
      );

      final layout = _solveComicBalloonHorizontalLayout(
        text: normalizedText,
        balloon: balloon,
        autoFit: layer.autoFit,
        fixedSize: layer.fontSize ?? maximum,
        minimum: minimum,
        maximum: maximum,
        measureWidth: (s, size) => measureLine(s, size).width,
      );

      final originX = rect.left + inset;
      final originY = rect.top + inset;
      final fontSize = layout.fontSize;
      final painters = [
        for (final line in layout.lines) measureLine(line.text, fontSize),
      ];
      final maxLineW = painters.fold<double>(
        0.0,
        (m, p) => math.max(m, p.width),
      );

      for (var i = 0; i < layout.lines.length; i++) {
        final line = layout.lines[i];
        if (line.text.isEmpty) continue;
        final lp = painters[i];
        final lineBaseline = lp.computeDistanceToActualBaseline(
          TextBaseline.alphabetic,
        );
        final sharedCenter = availW * 0.5 + line.centerOffset;
        final x = switch (textAlign) {
          TextAlign.start || TextAlign.left =>
            originX + sharedCenter - maxLineW * 0.5,
          TextAlign.end || TextAlign.right =>
            originX + sharedCenter + maxLineW * 0.5 - lp.width,
          _ => originX + sharedCenter - lp.width * 0.5,
        };
        final y = originY + line.blockBaseline - lineBaseline;
        _paintLineWithOptionalStroke(
          canvas,
          line.text,
          Offset(x, y),
          fontSize: fontSize,
          styleFor: styleFor,
          fillColor: fillColor,
          strokeColor: strokeColor,
          strokeWidth: strokeWidth,
          fillPainter: lp,
        );
      }
      return;
    }

    // Non-bubble box text (`FitsTo` / free paragraph box): balanced line wrapping
    // with binary search auto-fit in [minimum, maximum], centered vertically.
    final boxLayout = _solveBoxHorizontalLayout(
      text: normalizedText,
      availW: availW,
      availH: availH,
      autoFit: layer.autoFit,
      fixedSize: layer.fontSize ?? maximum,
      minimum: minimum,
      maximum: maximum,
      measureWidth: (s, size) => measureLine(s, size).width,
    );

    final fontSize = boxLayout.fontSize;
    final lineHeightPx = fontSize * _lineHeightRatio;
    final ink = _estimateHorizontalInkBand(normalizedText, fontSize);
    final blockH =
        ink.thickness + math.max(0, boxLayout.lines.length - 1) * lineHeightPx;
    final blockTop = rect.top + (availH - blockH) * 0.5;
    final painters = [
      for (final line in boxLayout.lines) measureLine(line, fontSize),
    ];
    final maxLineW = painters.fold<double>(
      0.0,
      (m, p) => math.max(m, p.width),
    );
    final blockLeft = rect.left + (availW - maxLineW) * 0.5;

    for (var i = 0; i < boxLayout.lines.length; i++) {
      final lineText = boxLayout.lines[i];
      if (lineText.isEmpty) continue;
      final lp = painters[i];
      final lineBaseline = lp.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      final x = switch (textAlign) {
        TextAlign.start || TextAlign.left => blockLeft,
        TextAlign.end || TextAlign.right => blockLeft + (maxLineW - lp.width),
        _ => rect.left + (availW - lp.width) * 0.5,
      };
      final baselineY = blockTop + ink.before + i * lineHeightPx;
      final y = baselineY - lineBaseline;
      _paintLineWithOptionalStroke(
        canvas,
        lineText,
        Offset(x, y),
        fontSize: fontSize,
        styleFor: styleFor,
        fillColor: fillColor,
        strokeColor: strokeColor,
        strokeWidth: strokeWidth,
        fillPainter: lp,
      );
    }
  }

  void _paintLineWithOptionalStroke(
    Canvas canvas,
    String lineText,
    Offset offset, {
    required double fontSize,
    required TextStyle Function(double fontSize, {Paint? foreground, Color? color})
    styleFor,
    required Color fillColor,
    required Color? strokeColor,
    required double strokeWidth,
    required TextPainter fillPainter,
  }) {
    if (strokeColor != null && strokeWidth > 0) {
      final strokePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth * 2.0
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..color = strokeColor;
      final strokePainter = TextPainter(
        text: TextSpan(
          text: lineText,
          style: styleFor(fontSize, foreground: strokePaint),
        ),
        textDirection: _detectTextDirection(lineText),
      )..layout();
      strokePainter.paint(canvas, offset);
    }
    fillPainter.paint(canvas, offset);
  }

  // ---------------------------------------------------------------------------
  // Vertical CJK layout & painting (columns right-to-left, chars top-to-bottom)
  // ---------------------------------------------------------------------------

  void _paintVerticalText(
    Canvas canvas,
    Rect rect, {
    required String text,
    required KoharuTextLayer layer,
    required String? primaryFont,
    required List<String> fallbacks,
    required FontWeight fontWeight,
    required FontStyle fontStyle,
    required TextAlign textAlign,
    required Color fillColor,
    required Color? strokeColor,
    required double strokeWidth,
  }) {
    final normalizedText = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final isBubble = layer.isBubble || layer.balloonContour.length >= 3;
    final inset = isBubble ? _bubbleInset : 0.0;
    final availW = math.max(1.0, rect.width - inset * 2.0);
    final availH = math.max(1.0, rect.height - inset * 2.0);
    final air = isBubble ? _bubbleInset : 0.0;

    final automaticMax = isBubble ? availH : _freeTextDefaultMaxFontSize;
    final maximum = layer.autoFit
        ? automaticMax
        : (layer.fontSize != null && layer.fontSize! > 0
            ? layer.fontSize!
            : automaticMax);
    final minimum = math.min(_minFontSize, maximum);

    List<List<int>> wrapVerticalColumns(double fontSize) {
      final colAir = isBubble ? math.max(air, fontSize) : 0.0;
      final usableH = math.max(fontSize, availH - colAir * 2.0);
      final rowStep = fontSize * 1.05;
      final maxRows = math.max(1, (usableH / rowStep).floor());
      final cols = <List<int>>[];
      for (final para in normalizedText.split('\n')) {
        final runes = para.runes.toList();
        if (runes.isEmpty) {
          cols.add(const []);
          continue;
        }
        for (var i = 0; i < runes.length; i += maxRows) {
          cols.add(runes.sublist(i, math.min(i + maxRows, runes.length)));
        }
      }
      return cols;
    }

    bool verticalFits(double fontSize) {
      final cols = wrapVerticalColumns(fontSize);
      final colAir = isBubble ? math.max(air, fontSize) : 0.0;
      final colStep = fontSize * _lineHeightRatio;
      final totalW = cols.length * colStep;
      final maxRows = cols.fold<int>(0, (m, c) => math.max(m, c.length));
      final totalH = maxRows * fontSize * 1.05;
      return totalW <= math.max(fontSize, availW - colAir * 2.0) + 0.5 &&
          totalH <= math.max(fontSize, availH - colAir * 2.0) + 0.5;
    }

    double fontSize;
    if (!layer.autoFit && layer.fontSize != null && layer.fontSize! > 0) {
      fontSize = layer.fontSize!;
    } else {
      var lo = minimum;
      var hi = math.max(minimum, maximum);
      var best = minimum;
      for (var iter = 0; iter < 14; iter++) {
        final mid = (lo + hi) * 0.5;
        if (verticalFits(mid)) {
          best = mid;
          lo = mid;
        } else {
          hi = mid;
        }
      }
      fontSize = best;
    }

    final cols = wrapVerticalColumns(fontSize);
    final colStep = fontSize * _lineHeightRatio;
    final rowStep = fontSize * 1.05;
    final totalW = cols.length * colStep;
    final startX = rect.center.dx + totalW * 0.5 - colStep * 0.5;

    for (var col = 0; col < cols.length; col++) {
      final runes = cols[col];
      final colH = runes.length * rowStep;
      final startY = switch (textAlign) {
        TextAlign.center => rect.top + inset + (availH - colH) * 0.5,
        TextAlign.end || TextAlign.right =>
          rect.top + inset + math.max(0.0, availH - colH),
        _ => rect.top + inset + math.max(0.0, (availH - colH) * 0.5),
      };
      final cx = startX - col * colStep;

      for (var r = 0; r < runes.length; r++) {
        final glyph = String.fromCharCode(runes[r]);
        final cy = startY + r * rowStep;

        if (strokeColor != null && strokeWidth > 0) {
          final sp = TextPainter(
            text: TextSpan(
              text: glyph,
              style: TextStyle(
                fontFamily: primaryFont,
                fontFamilyFallback: fallbacks,
                fontSize: fontSize,
                fontWeight: fontWeight,
                fontStyle: fontStyle,
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = strokeWidth * 2.0
                  ..strokeJoin = StrokeJoin.round
                  ..strokeCap = StrokeCap.round
                  ..color = strokeColor,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          sp.paint(canvas, Offset(cx - sp.width * 0.5, cy));
        }

        final fp = TextPainter(
          text: TextSpan(
            text: glyph,
            style: TextStyle(
              fontFamily: primaryFont,
              fontFamilyFallback: fallbacks,
              fontSize: fontSize,
              fontWeight: fontWeight,
              fontStyle: fontStyle,
              color: fillColor,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        fp.paint(canvas, Offset(cx - fp.width * 0.5, cy));
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Comic Balloon & Balanced Line Breaking Engine (port of Koharu v0.83.5)
  // ---------------------------------------------------------------------------

  static _ComicHorizontalLayout _solveComicBalloonHorizontalLayout({
    required String text,
    required _ComicBalloon balloon,
    required bool autoFit,
    required double fixedSize,
    required double minimum,
    required double maximum,
    required double Function(String s, double fontSize) measureWidth,
  }) {
    final wordSegments = _tokenizeSegments(text, allowHyphenation: false);
    final hyphenSegments = _tokenizeSegments(text, allowHyphenation: true);

    _ComicHorizontalLayout? layoutAt(
      double fontSize, {
      required bool allowHyphenation,
    }) {
      final rawSegments = allowHyphenation ? hyphenSegments : wordSegments;
      final measured = _measureSegments(
        rawSegments,
        fontSize,
        measureWidth: measureWidth,
      );
      final lineHeight = fontSize * _lineHeightRatio;
      final ink = _estimateHorizontalInkBand(text, fontSize);
      final air = balloon.air(ink.thickness);
      final broken = _comicLineBreaks(
        segments: measured,
        balloon: balloon,
        lineHeight: lineHeight,
        ink: ink,
        air: air,
        allowHyphenation: allowHyphenation,
      );
      final lines = _buildPlacedLines(
        rawSegments: rawSegments,
        breaks: broken.breaks,
        profiles: broken.profiles,
      );
      final maxLineW = lines.fold<double>(
        0.0,
        (m, l) => math.max(m, measureWidth(l.text, fontSize)),
      );
      final totalH = lines.isEmpty
          ? 0.0
          : ink.thickness + (lines.length - 1) * lineHeight;
      final overflowed = broken.overflowed ||
          maxLineW > balloon.width + 0.25 ||
          totalH > balloon.height + 0.25;
      return _ComicHorizontalLayout(
        fontSize: fontSize,
        lines: lines,
        overflowed: overflowed,
      );
    }

    if (!autoFit) {
      return layoutAt(fixedSize, allowHyphenation: false)!;
    }

    // Match Koharu v0.83.5 HyphenationPolicy::LastResort:
    // 1) Try clean word breaks (largest fitting font size via 8-probe + 10-step bisection).
    final clean = _largestFittingFontSize<_ComicHorizontalLayout>(
      minimum: minimum,
      maximum: maximum,
      layoutAt: (size) => layoutAt(size, allowHyphenation: false)!,
      fits: (l) => !l.overflowed,
    );
    if (clean != null && clean.fontSize.floor() > minimum.floor()) {
      return clean;
    }

    // 2) If clean word breaks couldn't exceed the readability floor, allow hyphenation.
    final hyphenated = _largestFittingFontSize<_ComicHorizontalLayout>(
      minimum: minimum,
      maximum: maximum,
      layoutAt: (size) => layoutAt(size, allowHyphenation: true)!,
      fits: (l) => !l.overflowed,
    );
    if (clean != null &&
        hyphenated != null &&
        hyphenated.fontSize.floor() > clean.fontSize.floor()) {
      return hyphenated;
    }
    if (clean != null) return clean;
    if (hyphenated != null) return hyphenated;
    return layoutAt(minimum, allowHyphenation: true)!;
  }

  static _BoxHorizontalLayout _solveBoxHorizontalLayout({
    required String text,
    required double availW,
    required double availH,
    required bool autoFit,
    required double fixedSize,
    required double minimum,
    required double maximum,
    required double Function(String s, double fontSize) measureWidth,
  }) {
    final rawSegments = _tokenizeSegments(text, allowHyphenation: false);

    _BoxHorizontalLayout layoutAt(double fontSize) {
      final measured = _measureSegments(
        rawSegments,
        fontSize,
        measureWidth: measureWidth,
      );
      final lines = _balancedUniformParagraphLines(
        rawSegments: rawSegments,
        measured: measured,
        maxExtent: availW,
      );
      final lineHeight = fontSize * _lineHeightRatio;
      final ink = _estimateHorizontalInkBand(text, fontSize);
      final maxW = lines.fold<double>(
        0.0,
        (m, l) => math.max(m, measureWidth(l, fontSize)),
      );
      final totalH = lines.isEmpty
          ? 0.0
          : ink.thickness + (lines.length - 1) * lineHeight;
      final overflowed = maxW > availW + 0.5 || totalH > availH + 0.5;
      return _BoxHorizontalLayout(
        fontSize: fontSize,
        lines: lines,
        overflowed: overflowed,
      );
    }

    if (!autoFit) {
      return layoutAt(fixedSize);
    }

    final maxLayout = layoutAt(maximum);
    if (!maxLayout.overflowed) return maxLayout;

    var best = layoutAt(minimum);
    if (best.overflowed) return best;

    var lo = minimum;
    var hi = maximum;
    for (var i = 0; i < 16 && (hi - lo) > 0.01; i++) {
      final mid = (lo + hi) * 0.5;
      final candidate = layoutAt(mid);
      if (!candidate.overflowed) {
        best = candidate;
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return best;
  }

  /// Non-monotonic search from largest to smallest (exact port of Koharu v0.83.5
  /// `largest_fitting_font_size`), because a balloon's usable line widths change
  /// discontinuously when text reflows across line counts.
  static T? _largestFittingFontSize<T>({
    required double minimum,
    required double maximum,
    required T Function(double size) layoutAt,
    required bool Function(T candidate) fits,
  }) {
    const probes = 8;
    if (maximum - minimum <= 1e-4) {
      final candidate = layoutAt(maximum);
      return fits(candidate) ? candidate : null;
    }
    final step = (maximum - minimum) / probes;
    double? largerNonFit;
    for (var probe = 0; probe <= probes; probe++) {
      final size = probe == probes ? minimum : maximum - step * probe;
      final candidate = layoutAt(size);
      if (fits(candidate)) {
        if (largerNonFit == null) return candidate;
        var low = size;
        var high = largerNonFit;
        var best = candidate;
        for (var iter = 0; iter < 10 && (high - low) > 0.01; iter++) {
          final mid = (low + high) * 0.5;
          final next = layoutAt(mid);
          if (fits(next)) {
            best = next;
            low = mid;
          } else {
            high = mid;
          }
        }
        return best;
      }
      largerNonFit = size;
    }
    return null;
  }

  static _InkBand _estimateHorizontalInkBand(String text, double fontSize) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return _InkBand(before: fontSize * 0.80, after: fontSize * 0.06);
    }
    // Punctuation-only short ellipses/dots (e.g. "...", "…") have small visual ink
    // height sitting near the baseline; using their compact ink band matches
    // Koharu's `shaped_block_extents` so "..." scales and centers cleanly inside lobes.
    final isDotsOrDashesOnly = RegExp(r'^[\.\u2026\u30FB\-—–\s]+$').hasMatch(trimmed);
    if (isDotsOrDashesOnly) {
      return _InkBand(before: fontSize * 0.17, after: fontSize * 0.02);
    }
    // CCWildWords and standard Latin comic faces have cap height ~0.80 em and
    // slight descender reach (~0.06-0.12 em for commas/Q/descenders).
    final hasCommaOrDescender = RegExp(r'[,;()\[\]QJgjpqy]').hasMatch(trimmed);
    return _InkBand(
      before: fontSize * 0.80,
      after: fontSize * (hasCommaOrDescender ? 0.12 : 0.04),
    );
  }

  static List<_RawSegment> _tokenizeSegments(
    String text, {
    required bool allowHyphenation,
  }) {
    final segments = <_RawSegment>[];
    final len = text.length;
    var i = 0;

    while (i < len) {
      if (text[i] == '\n') {
        if (segments.isNotEmpty) {
          final prev = segments.removeLast();
          segments.add(prev.copyWith(isMandatory: true));
        } else {
          segments.add(
            const _RawSegment(
              fullText: '',
              visibleText: '',
              isMandatory: true,
              breakPenalty: 0.0,
            ),
          );
        }
        i++;
        continue;
      }

      // Collect non-whitespace token (stopping at newline, whitespace, or CJK break boundary).
      final start = i;
      final firstCode = text.codeUnitAt(i);
      if (_isCjkCodeUnit(firstCode)) {
        i++;
        // Attach trailing closing punctuation to this CJK character.
        while (i < len &&
            text[i] != '\n' &&
            _isNonLineStartPunctuation(text[i])) {
          i++;
        }
      } else {
        while (i < len &&
            text[i] != '\n' &&
            text[i] != ' ' &&
            text[i] != '\t' &&
            !_isCjkCodeUnit(text.codeUnitAt(i))) {
          final ch = text[i];
          i++;
          // Allow natural line break after hyphens/dashes inside compound words.
          if ((ch == '-' || ch == '—' || ch == '–') &&
              i > start + 1 &&
              i < len &&
              text[i] != ' ' &&
              text[i] != '\n') {
            break;
          }
        }
      }

      final visibleEnd = i;
      // Attach trailing horizontal whitespace to this segment.
      while (i < len && (text[i] == ' ' || text[i] == '\t')) {
        i++;
      }

      final isMandatory = i < len && text[i] == '\n';
      if (isMandatory) {
        i++;
      }

      final fullToken = text.substring(start, visibleEnd);
      final trailingSpace = text.substring(
        visibleEnd,
        isMandatory ? i - 1 : i,
      );

      // Optional discretionary hyphenation inside long ASCII words when requested.
      if (allowHyphenation &&
          fullToken.length >= 6 &&
          RegExp(r'^[A-Za-z]+$').hasMatch(fullToken)) {
        final splits = _discretionaryHyphenSplitPoints(fullToken);
        if (splits.isNotEmpty) {
          var prev = 0;
          for (var sIdx = 0; sIdx < splits.length; sIdx++) {
            final cut = splits[sIdx];
            final part = fullToken.substring(prev, cut);
            segments.add(
              _RawSegment(
                fullText: part,
                visibleText: part,
                isMandatory: false,
                breakPenalty: 0.0,
                breakSuffix: '-',
              ),
            );
            prev = cut;
          }
          final tail = fullToken.substring(prev);
          final nextOffset = i;
          segments.add(
            _RawSegment(
              fullText: '$tail$trailingSpace',
              visibleText: tail,
              isMandatory: isMandatory,
              breakPenalty: _comicBreakPenalty(text, nextOffset),
            ),
          );
          continue;
        }
      }

      final nextOffset = i;
      segments.add(
        _RawSegment(
          fullText: '$fullToken$trailingSpace',
          visibleText: fullToken,
          isMandatory: isMandatory,
          breakPenalty: _comicBreakPenalty(text, nextOffset),
        ),
      );
    }

    if (segments.isEmpty) {
      segments.add(
        _RawSegment(
          fullText: text,
          visibleText: text.trimRight(),
          isMandatory: true,
          breakPenalty: 0.0,
        ),
      );
    }
    return segments;
  }

  /// Simple syllable-friendly split positions for fallback last-resort hyphenation.
  static List<int> _discretionaryHyphenSplitPoints(String word) {
    final splits = <int>[];
    const vowels = 'aeiouyAEIOUY';
    for (var i = 2; i <= word.length - 3; i++) {
      final prevIsVowel = vowels.contains(word[i - 1]);
      final curIsVowel = vowels.contains(word[i]);
      final nextIsVowel = vowels.contains(word[i + 1]);
      // Prefer VC-CV or V-CV boundaries.
      if ((prevIsVowel && !curIsVowel && nextIsVowel) ||
          (!prevIsVowel && !curIsVowel && nextIsVowel)) {
        if (splits.isEmpty || i - splits.last >= 2) {
          splits.add(i);
        }
      }
    }
    if (splits.isEmpty && word.length >= 6) {
      splits.add(word.length ~/ 2);
    }
    return splits;
  }

  static List<_MeasuredSegment> _measureSegments(
    List<_RawSegment> segments,
    double fontSize, {
    required double Function(String s, double fontSize) measureWidth,
  }) {
    final hyphenWidth = measureWidth('-', fontSize);
    return [
      for (final seg in segments)
        () {
          final fullW = seg.fullText.isEmpty
              ? 0.0
              : measureWidth(seg.fullText, fontSize);
          final visW = seg.visibleText.isEmpty
              ? 0.0
              : (seg.visibleText == seg.fullText
                  ? fullW
                  : measureWidth(seg.visibleText, fontSize));
          return _MeasuredSegment(
            advance: fullW,
            trailingAdvance: math.max(0.0, fullW - visW),
            breakSuffixAdvance: seg.breakSuffix != null ? hyphenWidth : 0.0,
            breakPenalty: seg.breakPenalty,
            isMandatory: seg.isMandatory,
          );
        }(),
    ];
  }

  static _LineBreakResult _comicLineBreaks({
    required List<_MeasuredSegment> segments,
    required _ComicBalloon balloon,
    required double lineHeight,
    required _InkBand ink,
    required double air,
    required bool allowHyphenation,
  }) {
    final availableBlock = math.max(0.0, balloon.height - air * 2.0);
    final rawMaxLines = ink.thickness <= availableBlock
        ? 1 + ((availableBlock - ink.thickness) / lineHeight).floor()
        : 0;
    final maxLines = math.min(
      math.min(rawMaxLines, _comicMaxLines),
      segments.length,
    );

    if (maxLines <= 0) {
      return _fallbackSingleOrUniformBreaks(
        segments: segments,
        balloon: balloon,
        lineHeight: lineHeight,
        ink: ink,
        air: air,
      );
    }

    _LineBreakResult? best;
    for (var lineCount = 1; lineCount <= maxLines; lineCount++) {
      final profiles = balloon.lineProfiles(
        lineCount: lineCount,
        lineHeight: lineHeight,
        ink: ink,
        air: air,
      );
      if (profiles == null) continue;
      final candidate = _exactProfiledLineBreaks(
        segments: segments,
        profiles: profiles,
        allowHyphenation: allowHyphenation,
      );
      if (candidate == null) continue;
      if (best == null || _isBetterBreakResult(candidate, best)) {
        best = candidate;
      }
    }

    return best ??
        _fallbackSingleOrUniformBreaks(
          segments: segments,
          balloon: balloon,
          lineHeight: lineHeight,
          ink: ink,
          air: air,
        );
  }

  static bool _isBetterBreakResult(_LineBreakResult a, _LineBreakResult b) {
    if (a.overflowed != b.overflowed) return !a.overflowed;
    if (a.profiles.length != b.profiles.length) {
      return a.profiles.length < b.profiles.length;
    }
    return a.cost < b.cost;
  }

  static _LineBreakResult? _exactProfiledLineBreaks({
    required List<_MeasuredSegment> segments,
    required List<_LineProfile> profiles,
    required bool allowHyphenation,
  }) {
    final len = segments.length;
    final lineCount = profiles.length;
    if (lineCount == 0 || lineCount > len) return null;

    final dp = List.generate(
      lineCount + 1,
      (_) => List<double>.filled(len + 1, double.infinity),
    );
    final previous = List.generate(
      lineCount + 1,
      (_) => List<int>.filled(len + 1, -1),
    );
    dp[0][0] = 0.0;

    for (var line = 0; line < lineCount; line++) {
      final remainingLines = lineCount - line - 1;
      for (var start = line; start < len; start++) {
        final baseCost = dp[line][start];
        if (!baseCost.isFinite) continue;
        var advance = 0.0;
        final lastEnd = len - remainingLines;
        for (var end = start + 1; end <= lastEnd; end++) {
          final seg = segments[end - 1];
          advance += seg.advance;
          final suffix = end < len ? seg.breakSuffixAdvance : 0.0;
          final hyphenatedBreak = end < len && suffix > 0.0;
          if (hyphenatedBreak && !allowHyphenation) {
            if (seg.isMandatory) break;
            continue;
          }
          final lineAdvance = advance - seg.trailingAdvance + suffix;
          final width = math.max(1.0, profiles[line].width);
          final overflow = math.max(0.0, lineAdvance - width) / width;
          final slack = math.max(0.0, width - lineAdvance) / width;
          var cost = baseCost +
              slack * slack * 1000.0 +
              overflow * overflow * _comicLineOverflowPenalty;
          if (hyphenatedBreak) {
            cost += _hyphenPenalty;
          }
          if (end < len) {
            cost += seg.breakPenalty;
          }
          if (cost < dp[line + 1][end]) {
            dp[line + 1][end] = cost;
            previous[line + 1][end] = start;
          }
          if (seg.isMandatory || advance > width) {
            break;
          }
        }
      }
    }

    var totalCost = dp[lineCount][len];
    if (!totalCost.isFinite) return null;
    totalCost = totalCost / lineCount + lineCount * 8.0;

    final breaks = List<int>.filled(lineCount, 0);
    var end = len;
    for (var line = lineCount; line >= 1; line--) {
      breaks[line - 1] = end;
      final prev = previous[line][end];
      if (prev < 0) return null;
      end = prev;
    }
    if (end != 0) return null;

    final overflowed = _breaksOverflow(segments, breaks, profiles);
    return _LineBreakResult(
      breaks: breaks,
      profiles: profiles,
      overflowed: overflowed,
      cost: totalCost,
    );
  }

  static bool _breaksOverflow(
    List<_MeasuredSegment> segments,
    List<int> breaks,
    List<_LineProfile> profiles,
  ) {
    var start = 0;
    for (var line = 0; line < breaks.length; line++) {
      final end = breaks[line];
      var advance = 0.0;
      for (var k = start; k < end; k++) {
        advance += segments[k].advance;
      }
      advance -= segments[end - 1].trailingAdvance;
      if (end < segments.length) {
        advance += segments[end - 1].breakSuffixAdvance;
      }
      final width = line < profiles.length
          ? profiles[line].width
          : (profiles.isNotEmpty ? profiles.first.width : 0.0);
      if (advance > width + 1e-3) return true;
      start = end;
    }
    return false;
  }

  static _LineBreakResult _fallbackSingleOrUniformBreaks({
    required List<_MeasuredSegment> segments,
    required _ComicBalloon balloon,
    required double lineHeight,
    required _InkBand ink,
    required double air,
  }) {
    final maxW = math.max(1.0, balloon.width - air * 2.0);
    final breaks = _greedyOrBalancedBreaks(segments, maxW);
    final blockH =
        ink.thickness + math.max(0, breaks.length - 1) * lineHeight;
    final top = (balloon.height - blockH) * 0.5;
    final profiles = [
      for (var i = 0; i < breaks.length; i++)
        _LineProfile(
          width: maxW,
          centerOffset: 0.0,
          blockBaseline: top + ink.before + i * lineHeight,
        ),
    ];
    return _LineBreakResult(
      breaks: breaks,
      profiles: profiles,
      overflowed: true,
      cost: double.infinity,
    );
  }

  static List<int> _greedyOrBalancedBreaks(
    List<_MeasuredSegment> segments,
    double maxWidth,
  ) {
    final len = segments.length;
    if (len == 0) return const [];
    final dp = List<double>.filled(len + 1, double.infinity);
    final nextBreak = List<int>.filled(len + 1, len);
    dp[len] = 0.0;

    for (var start = len - 1; start >= 0; start--) {
      var advance = 0.0;
      for (var end = start + 1; end <= len; end++) {
        final seg = segments[end - 1];
        advance += seg.advance;
        final lineAdvance = advance - seg.trailingAdvance;
        final isLastLine = end == len || seg.isMandatory;
        double badness;
        if (lineAdvance <= maxWidth) {
          final slack = maxWidth - lineAdvance;
          badness = isLastLine ? slack * slack * 0.1 : slack * slack * slack;
        } else {
          final over = lineAdvance - maxWidth;
          badness = over * over * over * 10000.0;
        }
        final total = badness + dp[end];
        if (total < dp[start]) {
          dp[start] = total;
          nextBreak[start] = end;
        }
        if (seg.isMandatory || lineAdvance > maxWidth) break;
      }
    }

    final breaks = <int>[];
    var cursor = 0;
    while (cursor < len) {
      final end = nextBreak[cursor];
      if (end <= cursor) {
        breaks.add(len);
        break;
      }
      breaks.add(end);
      cursor = end;
    }
    return breaks;
  }

  static List<String> _balancedUniformParagraphLines({
    required List<_RawSegment> rawSegments,
    required List<_MeasuredSegment> measured,
    required double maxExtent,
  }) {
    final lines = <String>[];
    var paraStart = 0;
    for (var i = 0; i < rawSegments.length; i++) {
      if (!rawSegments[i].isMandatory && i < rawSegments.length - 1) continue;
      final subRaw = rawSegments.sublist(paraStart, i + 1);
      final subMeas = measured.sublist(paraStart, i + 1);
      final breaks = _greedyOrBalancedBreaks(subMeas, maxExtent);
      var start = 0;
      for (final end in breaks) {
        lines.add(_joinLineSegments(subRaw, start, end));
        start = end;
      }
      paraStart = i + 1;
    }
    return lines;
  }

  static List<_PlacedTextLine> _buildPlacedLines({
    required List<_RawSegment> rawSegments,
    required List<int> breaks,
    required List<_LineProfile> profiles,
  }) {
    final lines = <_PlacedTextLine>[];
    var start = 0;
    for (var i = 0; i < breaks.length; i++) {
      final end = breaks[i];
      if (end <= start || end > rawSegments.length) continue;
      final joined = _joinLineSegments(rawSegments, start, end);
      final profile = i < profiles.length
          ? profiles[i]
          : (profiles.isNotEmpty
              ? profiles.last
              : const _LineProfile(width: 0, centerOffset: 0, blockBaseline: 0));
      lines.add(
        _PlacedTextLine(
          text: joined,
          centerOffset: profile.centerOffset,
          blockBaseline: profile.blockBaseline,
        ),
      );
      start = end;
    }
    return lines;
  }

  static String _joinLineSegments(
    List<_RawSegment> segments,
    int start,
    int end,
  ) {
    final buf = StringBuffer();
    for (var i = start; i < end - 1; i++) {
      buf.write(segments[i].fullText);
    }
    final last = segments[end - 1];
    buf.write(last.visibleText);
    if (end < segments.length &&
        !last.isMandatory &&
        last.breakSuffix != null) {
      buf.write(last.breakSuffix);
    }
    return buf.toString();
  }

  static double _comicBreakPenalty(String text, int boundary) {
    final clamped = boundary.clamp(0, text.length);
    final before = text.substring(0, clamped).trimRight();
    final after = text.substring(clamped).trimLeft();
    if (before.isNotEmpty) {
      final lastChar = before[before.length - 1];
      if ('.!?…‼⁇⁈⁉'.contains(lastChar)) return 0.0;
      if (',;:—–'.contains(lastChar)) return 20.0;
    }
    final nextWordMatch = RegExp(r'^[A-Za-z]+').firstMatch(after);
    final nextWord = (nextWordMatch?.group(0) ?? '').toLowerCase();
    if (const {
      'and',
      'but',
      'or',
      'so',
      'because',
      'although',
      'while',
      'then',
    }.contains(nextWord)) {
      return 40.0;
    }
    final prevWordMatch = RegExp(r'[A-Za-z]+$').firstMatch(before);
    final prevWord = (prevWordMatch?.group(0) ?? '').toLowerCase();
    if (const {
      'a',
      'an',
      'the',
      'to',
      'of',
      'for',
      'in',
      'on',
      'at',
      'with',
      'from',
    }.contains(prevWord)) {
      return 300.0;
    }
    return 100.0;
  }

  static bool _isCjkCodeUnit(int u) {
    return (u >= 0x3040 && u <= 0x30FF) ||
        (u >= 0x3400 && u <= 0x4DBF) ||
        (u >= 0x4E00 && u <= 0x9FFF) ||
        (u >= 0xF900 && u <= 0xFAFF);
  }

  static bool _isNonLineStartPunctuation(String ch) =>
      '。、！？….,!?:;」』）】〉》〕｝'.contains(ch);

  static TextDirection _detectTextDirection(String text) {
    for (final rune in text.runes) {
      if ((rune >= 0x0590 && rune <= 0x08FF) ||
          (rune >= 0xFB50 && rune <= 0xFDFF) ||
          (rune >= 0xFE70 && rune <= 0xFEFF)) {
        return TextDirection.rtl;
      }
      if ((rune >= 0x0041 && rune <= 0x005A) ||
          (rune >= 0x0061 && rune <= 0x007A) ||
          (rune >= 0x00C0 && rune <= 0x024F)) {
        return TextDirection.ltr;
      }
    }
    return TextDirection.ltr;
  }

  static Color _rgbaColor(
    List<int>? rgba, {
    required Color defaultColor,
    required double opacity,
  }) {
    final op = opacity.clamp(0.0, 1.0);
    if (rgba == null || rgba.length != 4) {
      return defaultColor.withValues(alpha: defaultColor.a * op);
    }
    return Color.fromARGB(
      ((rgba[3] * op).round()).clamp(0, 255),
      rgba[0],
      rgba[1],
      rgba[2],
    );
  }

  static FontWeight _mapFontWeight(int? weight) {
    if (weight == null) return FontWeight.w400;
    if (weight <= 150) return FontWeight.w100;
    if (weight <= 250) return FontWeight.w200;
    if (weight <= 350) return FontWeight.w300;
    if (weight <= 450) return FontWeight.w400;
    if (weight <= 550) return FontWeight.w500;
    if (weight <= 650) return FontWeight.w600;
    if (weight <= 750) return FontWeight.w700;
    if (weight <= 850) return FontWeight.w800;
    return FontWeight.w900;
  }

  static FontStyle _mapFontStyle(String? style) => switch (style) {
    'italic' || 'oblique' => FontStyle.italic,
    _ => FontStyle.normal,
  };

  static TextAlign _resolveTextAlign(
    String? alignment, {
    required bool isVertical,
  }) {
    final effective = alignment ?? (isVertical ? 'start' : 'center');
    return switch (effective) {
      'start' => TextAlign.start,
      'end' => TextAlign.end,
      'justify' => TextAlign.justify,
      _ => TextAlign.center,
    };
  }
}

// =============================================================================
// Internal Comic Balloon Geometry & Layout Data Structures
// =============================================================================

class _InkBand {
  const _InkBand({required this.before, required this.after});
  final double before;
  final double after;
  double get thickness => before + after;
}

class _RawSegment {
  const _RawSegment({
    required this.fullText,
    required this.visibleText,
    required this.isMandatory,
    required this.breakPenalty,
    this.breakSuffix,
  });

  final String fullText;
  final String visibleText;
  final bool isMandatory;
  final double breakPenalty;
  final String? breakSuffix;

  _RawSegment copyWith({bool? isMandatory}) => _RawSegment(
    fullText: fullText,
    visibleText: visibleText,
    isMandatory: isMandatory ?? this.isMandatory,
    breakPenalty: breakPenalty,
    breakSuffix: breakSuffix,
  );
}

class _MeasuredSegment {
  const _MeasuredSegment({
    required this.advance,
    required this.trailingAdvance,
    required this.breakSuffixAdvance,
    required this.breakPenalty,
    required this.isMandatory,
  });

  final double advance;
  final double trailingAdvance;
  final double breakSuffixAdvance;
  final double breakPenalty;
  final bool isMandatory;
}

class _LineProfile {
  const _LineProfile({
    required this.width,
    required this.centerOffset,
    required this.blockBaseline,
  });

  final double width;
  final double centerOffset;
  final double blockBaseline;
}

class _LineBreakResult {
  const _LineBreakResult({
    required this.breaks,
    required this.profiles,
    required this.overflowed,
    required this.cost,
  });

  final List<int> breaks;
  final List<_LineProfile> profiles;
  final bool overflowed;
  final double cost;
}

class _PlacedTextLine {
  const _PlacedTextLine({
    required this.text,
    required this.centerOffset,
    required this.blockBaseline,
  });

  final String text;
  final double centerOffset;
  final double blockBaseline;
}

class _ComicHorizontalLayout {
  const _ComicHorizontalLayout({
    required this.fontSize,
    required this.lines,
    required this.overflowed,
  });

  final double fontSize;
  final List<_PlacedTextLine> lines;
  final bool overflowed;
}

class _BoxHorizontalLayout {
  const _BoxHorizontalLayout({
    required this.fontSize,
    required this.lines,
    required this.overflowed,
  });

  final double fontSize;
  final List<String> lines;
  final bool overflowed;
}

/// Port of Koharu v0.83.5 `ComicBalloon` contour sampling & single-axis profiling.
class _ComicBalloon {
  const _ComicBalloon({
    required this.width,
    required this.height,
    required this.contour,
    required this.minimumAir,
  });

  final double width;
  final double height;
  final List<KoharuPoint> contour;
  final double minimumAir;

  double air(double inkHeight) => math.max(minimumAir, inkHeight);

  List<_LineProfile>? lineProfiles({
    required int lineCount,
    required double lineHeight,
    required _InkBand ink,
    required double air,
  }) {
    final inlineRadius = width * 0.5 - air;
    final blockSize = ink.thickness + math.max(0, lineCount - 1) * lineHeight;
    if (inlineRadius <= 0.0) return null;

    final blockOrigin = _centeredBlockOrigin(air, blockSize);
    if (blockOrigin == null) return null;

    final inlineCenter = width * 0.5;
    final spans = <({double left, double right, double baseline})>[];

    for (var line = 0; line < lineCount; line++) {
      final baseline = blockOrigin + ink.before + line * lineHeight;
      final bandStart = baseline - ink.before;
      var left = double.negativeInfinity;
      var right = double.infinity;

      // Sample 5 horizontal scanlines across the glyph ink band (matches layout.rs).
      for (var sample = 0; sample <= 4; sample++) {
        final y = bandStart + ink.thickness * sample / 4.0;
        final span = _inlineSpan(y, air);
        if (span == null) return null;
        left = math.max(left, span.left);
        right = math.min(right, span.right);
      }
      if (right <= left) return null;
      spans.add((left: left, right: right, baseline: baseline));
    }

    var commonLeft = double.negativeInfinity;
    var commonRight = double.infinity;
    var centerSum = 0.0;
    for (final s in spans) {
      commonLeft = math.max(commonLeft, s.left);
      commonRight = math.min(commonRight, s.right);
      centerSum += (s.left + s.right) * 0.5;
    }
    if (commonRight <= commonLeft) return null;

    final contourCenter = centerSum / spans.length;
    final sharedCenter = contourCenter.clamp(commonLeft, commonRight);
    final profiles = <_LineProfile>[];
    for (final s in spans) {
      final halfWidth = math.min(sharedCenter - s.left, s.right - sharedCenter);
      if (halfWidth <= 0.0) return null;
      profiles.add(
        _LineProfile(
          width: halfWidth * 2.0,
          centerOffset: sharedCenter - inlineCenter,
          blockBaseline: s.baseline,
        ),
      );
    }
    return profiles;
  }

  double? _centeredBlockOrigin(double blockAir, double blockSize) {
    var first = blockAir;
    var last = height - blockAir;
    if (contour.length >= 3) {
      var minY = double.infinity;
      var maxY = double.negativeInfinity;
      for (final pt in contour) {
        if (pt.y < minY) minY = pt.y;
        if (pt.y > maxY) maxY = pt.y;
      }
      first = math.max(first, minY + blockAir);
      last = math.min(last, maxY - blockAir);
    }
    if ((last - first) + 1e-4 < blockSize) return null;
    return first + (last - first - blockSize) * 0.5;
  }

  ({double left, double right})? _inlineSpan(double y, double air) {
    if (contour.length >= 3) {
      return _contourInlineSpan(y, air);
    }
    final blockRadius = height * 0.5 - air;
    final inlineRadius = width * 0.5 - air;
    if (blockRadius <= 0 || inlineRadius <= 0) return null;
    final normalized = ((y - height * 0.5) / blockRadius).clamp(-1.0, 1.0);
    final halfExtent = inlineRadius * math.sqrt(math.max(0.0, 1.0 - normalized * normalized));
    if (halfExtent <= 0.0) return null;
    return (left: width * 0.5 - halfExtent, right: width * 0.5 + halfExtent);
  }

  ({double left, double right})? _contourInlineSpan(double y, double inlineAir) {
    final intersections = <double>[];
    final n = contour.length;
    for (var i = 0; i < n; i++) {
      final a = contour[i];
      final b = contour[(i + 1) % n];
      if ((a.y <= y && b.y > y) || (b.y <= y && a.y > y)) {
        final t = (y - a.y) / (b.y - a.y);
        intersections.add(a.x + (b.x - a.x) * t);
      }
    }
    if (intersections.length < 2) return null;
    intersections.sort();

    ({double left, double right})? widest;
    var bestW = 0.0;
    for (var i = 0; i + 1 < intersections.length; i += 2) {
      final l = intersections[i] + inlineAir;
      final r = intersections[i + 1] - inlineAir;
      final w = r - l;
      if (w > bestW) {
        bestW = w;
        widest = (left: l, right: r);
      }
    }
    return widest;
  }
}
