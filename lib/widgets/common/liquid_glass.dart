import 'dart:ui';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_border.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

/// Visual clarity presets mirroring Apple's NSGlassEffectView.Style /
/// UIGlassEffect.Style (.regular and .clear).
enum LiquidGlassStyle {
  regular,
  clear,
}

/// Rendering tier for [LiquidGlassSurface]:
/// - [native]: Real Apple NSGlassEffectView / UIGlassEffect platform view on
///   macOS/iOS (best for floating bars, headers, dialogs, sheets, menus,
///   overlays, player/reader controls), with refractive frosted fallback
///   elsewhere.
/// - [surface]: Lightweight optical Liquid Glass drawn purely on Flutter's
///   canvas (ideal for high-count in-scroll tiles, cards, inputs, chips, and
///   controls so scrolling stays locked at 120fps with zero z-fighting).
enum LiquidGlassTier {
  native,
  surface,
}

bool isLiquidGlassEnabled() {
  if (!Get.isRegistered<Settings>()) return true;
  return Get.find<Settings>().liquidGlassEnabled;
}

LiquidGlassStyle activeLiquidGlassStyle() {
  if (!Get.isRegistered<Settings>()) return LiquidGlassStyle.regular;
  return Get.find<Settings>().liquidGlassStyle == 1
      ? LiquidGlassStyle.clear
      : LiquidGlassStyle.regular;
}

/// Lightweight BoxDecoration helper for in-scroll cards, tiles, search bars,
/// chips, pills, and buttons when Liquid Glass is active.
class LiquidGlassDecoration {
  LiquidGlassDecoration._();

  static BoxDecoration surface(
    BuildContext context, {
    BorderRadius? borderRadius,
    BoxShape shape = BoxShape.rectangle,
    Color? tintColor,
    double? tintOpacity,
    bool elevated = false,
    bool highlighted = false,
    bool showBorder = true,
    double borderWidth = 0.8,
    Color? specularColor,
    List<BoxShadow>? boxShadow,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final style = activeLiquidGlassStyle();
    final isClear = style == LiquidGlassStyle.clear;

    final baseTint = tintColor ??
        (highlighted
            ? colors.primary
            : (isDark ? colors.surfaceContainerHigh : colors.surface));

    final resolvedOpacity = tintOpacity ??
        (highlighted
            ? (isDark ? 0.28 : 0.20)
            : isClear
                ? (isDark ? (elevated ? 0.30 : 0.22) : (elevated ? 0.44 : 0.34))
                : (isDark
                    ? (elevated ? 0.46 : 0.36)
                    : (elevated ? 0.62 : 0.50)));

    final topSheen = Colors.white.withValues(
      alpha: isDark
          ? (highlighted ? 0.14 : (isClear ? 0.10 : 0.08))
          : (highlighted ? 0.48 : (isClear ? 0.50 : 0.40)),
    );
    final bottomFill = baseTint.withValues(alpha: resolvedOpacity);

    final effectiveRadius = shape == BoxShape.circle
        ? null
        : (borderRadius ?? BorderRadius.circular(18));

    return BoxDecoration(
      shape: shape,
      borderRadius: effectiveRadius,
      color: bottomFill,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.alphaBlend(topSheen, bottomFill),
          bottomFill,
          Color.alphaBlend(
            (isDark ? Colors.black : colors.primary).withValues(
              alpha: isDark ? 0.08 : 0.03,
            ),
            bottomFill,
          ),
        ],
        stops: const [0.0, 0.48, 1.0],
      ),
      border: showBorder
          ? AnymeXBorder.boxBorder(
              context,
              width: borderWidth,
              lightSource: Alignment.topLeft,
              specularColor: specularColor ??
                  (highlighted
                      ? colors.primary.withValues(alpha: isDark ? 0.65 : 0.55)
                      : Colors.white.withValues(
                          alpha: isDark
                              ? (isClear ? 0.34 : 0.26)
                              : (isClear ? 0.85 : 0.72),
                        )),
              shadowColor:
                  Colors.black.withValues(alpha: isDark ? 0.22 : 0.07),
            )
          : null,
      boxShadow: boxShadow ??
          (elevated
              ? [
                  BoxShadow(
                    color:
                        Colors.black.withValues(alpha: isDark ? 0.26 : 0.09),
                    blurRadius: 24,
                    spreadRadius: -4,
                    offset: const Offset(0, 8),
                  ),
                ]
              : null),
    );
  }
}

/// Core Liquid Glass container used across Better AnymeX.
///
/// On macOS 26+ / iOS 26+ with [tier] == [LiquidGlassTier.native], embeds a
/// true native `NSGlassEffectView` / `UIGlassEffect` behind [child] with
/// zero hit-test interference. On older macOS/iOS it renders native vibrancy
/// (`NSVisualEffectView` / `UIBlurEffect`). On non-Apple platforms or when
/// [tier] == [LiquidGlassTier.surface] or [suspendNative] == true, it renders
/// optical Flutter Liquid Glass with specular bevel highlights and directional
/// rim lighting.
class LiquidGlassSurface extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final LiquidGlassTier tier;
  final LiquidGlassStyle? styleOverride;
  final Color? tintColor;
  final double? tintOpacity;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final bool isInteractive;
  final bool showSpecularBorder;
  final double borderWidth;
  final Color? specularColor;
  final List<BoxShadow>? boxShadow;
  final double fallbackBlurSigma;
  final bool enableBackdropBlur;
  final bool suspendNative;
  final bool forceGlass;
  final BoxDecoration? nonGlassDecoration;
  final Widget Function(BuildContext context, Widget child)? nonGlassBuilder;

  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.tier = LiquidGlassTier.surface,
    this.styleOverride,
    this.tintColor,
    this.tintOpacity,
    this.padding,
    this.margin,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.isInteractive = false,
    this.showSpecularBorder = true,
    this.borderWidth = 0.85,
    this.specularColor,
    this.boxShadow,
    this.fallbackBlurSigma = 22.0,
    this.enableBackdropBlur = false,
    this.suspendNative = false,
    this.forceGlass = false,
    this.nonGlassDecoration,
    this.nonGlassBuilder,
  });

  double _resolveUniformRadius() {
    final radii = [
      borderRadius.topLeft.x,
      borderRadius.topRight.x,
      borderRadius.bottomLeft.x,
      borderRadius.bottomRight.x,
    ];
    return radii.reduce((a, b) => a > b ? a : b);
  }

  @override
  Widget build(BuildContext context) {
    if (Get.isRegistered<Settings>()) {
      final settings = Get.find<Settings>();
      return Obx(() {
        final enabled = forceGlass || settings.liquidGlassEnabled;
        final style = styleOverride ??
            (settings.liquidGlassStyle == 1
                ? LiquidGlassStyle.clear
                : LiquidGlassStyle.regular);
        return _buildWithState(context, enabled: enabled, style: style);
      });
    }
    return _buildWithState(
      context,
      enabled: true,
      style: styleOverride ?? LiquidGlassStyle.regular,
    );
  }

  Widget _buildWithState(
    BuildContext context, {
    required bool enabled,
    required LiquidGlassStyle style,
  }) {
    if (!enabled) {
      if (nonGlassBuilder != null) {
        return nonGlassBuilder!(context, child);
      }
      return Container(
        width: width,
        height: height,
        margin: margin,
        padding: padding,
        constraints: constraints,
        alignment: alignment,
        decoration: nonGlassDecoration,
        child: child,
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isClear = style == LiquidGlassStyle.clear;

    final isAppleTarget = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final useNativePlatformView =
        tier == LiquidGlassTier.native && !suspendNative && isAppleTarget;

    final effectiveBorder = showSpecularBorder
        ? AnymeXBorder.boxBorder(
            context,
            width: borderWidth,
            lightSource: Alignment.topLeft,
            specularColor: specularColor ??
                Colors.white.withValues(
                  alpha: isDark
                      ? (isClear ? 0.34 : 0.28)
                      : (isClear ? 0.85 : 0.72),
                ),
            shadowColor: Colors.black.withValues(alpha: isDark ? 0.22 : 0.08),
          )
        : null;

    final effectiveShadows = boxShadow ??
        (tier == LiquidGlassTier.native
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.10),
                  blurRadius: 24,
                  spreadRadius: -4,
                  offset: const Offset(0, 8),
                ),
              ]
            : null);

    Widget contentChild = padding != null || alignment != null
        ? Container(
            padding: padding,
            alignment: alignment,
            child: child,
          )
        : child;

    if (useNativePlatformView) {
      final nativeTint = tintColor ??
          (isDark
              ? colors.surfaceContainer.withValues(
                  alpha: tintOpacity ?? (isClear ? 0.12 : 0.24),
                )
              : colors.surface.withValues(
                  alpha: tintOpacity ?? (isClear ? 0.14 : 0.28),
                ));

      final overlayScrimAlpha = isClear
          ? (isDark ? 0.06 : 0.08)
          : (isDark ? 0.14 : 0.16);

      return Container(
        width: width,
        height: height,
        margin: margin,
        constraints: constraints,
        decoration: BoxDecoration(
          borderRadius: borderRadius,
          boxShadow: effectiveShadows,
        ),
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: _NativeGlassBackdrop(
                  cornerRadius: _resolveUniformRadius(),
                  style: style,
                  tintColor: nativeTint,
                  isDark: isDark,
                  isInteractive: isInteractive,
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: borderRadius,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        Colors.white.withValues(
                          alpha: isDark ? 0.08 : 0.26,
                        ),
                        (tintColor ?? colors.surfaceContainer)
                            .withValues(alpha: overlayScrimAlpha),
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.5, 1.0],
                    ),
                    border: effectiveBorder,
                  ),
                ),
              ),
            ),
            contentChild,
          ],
        ),
      );
    }

    // Optical Flutter Liquid Glass (for `surface` tier, non-Apple platforms,
    // or suspended-native route animations).
    final shouldBlur =
        (tier == LiquidGlassTier.native || enableBackdropBlur) &&
            fallbackBlurSigma > 0;

    final baseFillColor = tintColor ??
        (isDark ? colors.surfaceContainerHigh : colors.surface);
    final resolvedOpacity = tintOpacity ??
        (tier == LiquidGlassTier.native
            ? (isClear
                ? (isDark ? 0.28 : 0.42)
                : (isDark ? 0.46 : 0.62))
            : (isClear
                ? (isDark ? 0.24 : 0.38)
                : (isDark ? 0.38 : 0.54)));

    final topHighlight = Colors.white.withValues(
      alpha: isDark ? (isClear ? 0.14 : 0.10) : (isClear ? 0.56 : 0.44),
    );
    final fillBase = baseFillColor.withValues(alpha: resolvedOpacity);

    final glassOverlay = Container(
      padding: padding,
      alignment: alignment,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        color: fillBase,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(topHighlight, fillBase),
            fillBase,
            Color.alphaBlend(
              (isDark ? Colors.black : colors.primary).withValues(
                alpha: isDark ? 0.10 : 0.04,
              ),
              fillBase,
            ),
          ],
          stops: const [0.0, 0.45, 1.0],
        ),
        border: effectiveBorder,
      ),
      child: child,
    );

    final body = shouldBlur
        ? ClipRRect(
            borderRadius: borderRadius,
            child: BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: fallbackBlurSigma,
                sigmaY: fallbackBlurSigma,
              ),
              child: glassOverlay,
            ),
          )
        : ClipRRect(
            borderRadius: borderRadius,
            child: glassOverlay,
          );

    return Container(
      width: width,
      height: height,
      margin: margin,
      constraints: constraints,
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: effectiveShadows,
      ),
      child: body,
    );
  }
}

/// Circular Liquid Glass surface (floating buttons, standalone nav orbs,
/// player/reader circular controls).
class LiquidGlassCircle extends StatelessWidget {
  final Widget child;
  final double size;
  final LiquidGlassTier tier;
  final LiquidGlassStyle? styleOverride;
  final Color? tintColor;
  final double? tintOpacity;
  final bool isInteractive;
  final bool showSpecularBorder;
  final Color? specularColor;
  final List<BoxShadow>? boxShadow;
  final double fallbackBlurSigma;
  final bool suspendNative;
  final bool forceGlass;

  const LiquidGlassCircle({
    super.key,
    required this.child,
    required this.size,
    this.tier = LiquidGlassTier.native,
    this.styleOverride,
    this.tintColor,
    this.tintOpacity,
    this.isInteractive = true,
    this.showSpecularBorder = true,
    this.specularColor,
    this.boxShadow,
    this.fallbackBlurSigma = 22.0,
    this.suspendNative = false,
    this.forceGlass = false,
  });

  @override
  Widget build(BuildContext context) {
    return LiquidGlassSurface(
      width: size,
      height: size,
      alignment: Alignment.center,
      borderRadius: BorderRadius.circular(size / 2),
      tier: tier,
      styleOverride: styleOverride,
      tintColor: tintColor,
      tintOpacity: tintOpacity,
      isInteractive: isInteractive,
      showSpecularBorder: showSpecularBorder,
      specularColor: specularColor,
      boxShadow: boxShadow,
      fallbackBlurSigma: fallbackBlurSigma,
      suspendNative: suspendNative,
      forceGlass: forceGlass,
      child: child,
    );
  }
}

class _NativeGlassBackdrop extends StatefulWidget {
  final double cornerRadius;
  final LiquidGlassStyle style;
  final Color? tintColor;
  final bool isDark;
  final bool isInteractive;

  const _NativeGlassBackdrop({
    required this.cornerRadius,
    required this.style,
    required this.tintColor,
    required this.isDark,
    required this.isInteractive,
  });

  @override
  State<_NativeGlassBackdrop> createState() => _NativeGlassBackdropState();
}

class _NativeGlassBackdropState extends State<_NativeGlassBackdrop> {
  MethodChannel? _channel;

  Map<String, dynamic> _buildParams() {
    return <String, dynamic>{
      'cornerRadius': widget.cornerRadius,
      'style': widget.style == LiquidGlassStyle.clear ? 'clear' : 'regular',
      'tintColor': widget.tintColor?.toARGB32(),
      'isDark': widget.isDark,
      'isInteractive': widget.isInteractive,
    };
  }

  void _onPlatformViewCreated(int viewId) {
    _channel = MethodChannel('anymex/native_glass_view_$viewId');
    _pushUpdate();
  }

  void _pushUpdate() {
    final channel = _channel;
    if (channel == null) return;
    channel.invokeMethod('update', _buildParams()).catchError((_) {});
  }

  @override
  void didUpdateWidget(covariant _NativeGlassBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cornerRadius != widget.cornerRadius ||
        oldWidget.style != widget.style ||
        oldWidget.tintColor != widget.tintColor ||
        oldWidget.isDark != widget.isDark ||
        oldWidget.isInteractive != widget.isInteractive) {
      _pushUpdate();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) return const SizedBox.shrink();

    final params = _buildParams();

    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return AppKitView(
        viewType: 'anymex/native_glass_view',
        layoutDirection: TextDirection.ltr,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      );
    }

    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return UiKitView(
        viewType: 'anymex/native_glass_view',
        layoutDirection: TextDirection.ltr,
        hitTestBehavior: PlatformViewHitTestBehavior.transparent,
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      );
    }

    return const SizedBox.shrink();
  }
}
