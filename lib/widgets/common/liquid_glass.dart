import 'dart:ui';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:anymex/services/liquid_glass_service.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_border.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

/// Visual clarity presets mirroring Apple's `NSGlassEffectView.Style` /
/// `UIGlassEffect.Style` (`.regular` and `.clear`).
enum LiquidGlassStyle {
  regular,
  clear,
}

/// Rendering tier for [LiquidGlassSurface]:
/// - [native]: True Apple `NSGlassEffectView` / `UIGlassEffect` platform view
///   on macOS 26+ / iOS 26+ (strictly reserved for the floating navigation and
///   control layer: floating nav bars, headers, titlebar pills, sidebars,
///   dialogs, sheets, popovers, menus, toasts, media/reader overlays), with
///   optical frosted fallback on non-Apple platforms.
/// - [surface]: Clean adaptive surface for content-layer cards, tiles, inputs,
///   and controls (never stacks glass-on-glass when inside a native glass
///   container, strictly obeying Apple's Human Interface Guidelines).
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

String _resolveNativeAppearanceMode(BuildContext context) {
  if (Get.isRegistered<ThemeController>()) {
    final themeCtrl = Get.find<ThemeController>();
    if (themeCtrl.isSystemMode) {
      return 'system';
    }
    return themeCtrl.isLightMode ? 'light' : 'dark';
  }
  return Theme.of(context).brightness == Brightness.dark ? 'dark' : 'light';
}

bool _isAppleTarget() {
  return !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.iOS);
}

/// Propagates whether the subtree is already hosted inside a native Liquid
/// Glass surface so child controls obey Apple's HIG rule: **never stack
/// glass on glass**.
class LiquidGlassScope extends InheritedWidget {
  final bool isInsideGlass;

  const LiquidGlassScope({
    super.key,
    required this.isInsideGlass,
    required super.child,
  });

  static bool isInside(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<LiquidGlassScope>()
            ?.isInsideGlass ??
        false;
  }

  @override
  bool updateShouldNotify(LiquidGlassScope oldWidget) =>
      oldWidget.isInsideGlass != isInsideGlass;
}

/// Content-layer adaptive surface decoration helper for in-scroll tiles, cards,
/// search bars, chips, pills, and buttons when Liquid Glass is active.
///
/// Strictly enforces Apple HIG layering:
/// - Inside a [LiquidGlassScope] (e.g. tiles inside a glass sheet/dialog/rail),
///   downgrades to a clean tonal fill with no bevel borders (zero glass-on-glass).
/// - When system Reduce Transparency is enabled, uses an opaque high-contrast
///   fill with crisp outline separation.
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
    final insideGlass = LiquidGlassScope.isInside(context);
    final reduceTransparency = LiquidGlassService.reduceTransparency;
    final increaseContrast = LiquidGlassService.increaseContrast;

    final effectiveRadius = shape == BoxShape.circle
        ? null
        : (borderRadius ?? BorderRadius.circular(18));

    // Apple HIG Accessibility: solid high-contrast surface when Reduce
    // Transparency is enabled.
    if (reduceTransparency) {
      final solidBase = tintColor ??
          (highlighted
              ? colors.primaryContainer
              : (isDark ? colors.surfaceContainerHigh : colors.surface));
      return BoxDecoration(
        shape: shape,
        borderRadius: effectiveRadius,
        color: solidBase,
        border: showBorder
            ? Border.all(
                color: highlighted
                    ? colors.primary.withValues(
                        alpha: increaseContrast ? 0.90 : 0.65,
                      )
                    : colors.outline.withValues(
                        alpha: increaseContrast ? 0.65 : 0.30,
                      ),
                width: increaseContrast ? 1.2 : borderWidth,
              )
            : null,
        boxShadow: boxShadow,
      );
    }

    // Apple HIG "Avoid Glass on Glass": elements inside a native Liquid Glass
    // sheet, dialog, popover, sidebar, or navigation bar use clean tonal fills
    // instead of secondary specular glass borders.
    if (insideGlass) {
      final fillColor = highlighted
          ? (tintColor ?? colors.primary).withValues(
              alpha: isDark ? 0.22 : 0.16,
            )
          : (tintColor ?? colors.onSurface).withValues(
              alpha: tintOpacity ?? (isDark ? 0.08 : 0.06),
            );
      return BoxDecoration(
        shape: shape,
        borderRadius: effectiveRadius,
        color: fillColor,
        border: (showBorder && increaseContrast)
            ? Border.all(
                color: colors.outline.withValues(alpha: 0.38),
                width: 0.8,
              )
            : null,
      );
    }

    final baseTint = tintColor ??
        (highlighted
            ? colors.primary
            : (isDark ? colors.surfaceContainerHigh : colors.surface));

    final resolvedOpacity = tintOpacity ??
        (highlighted
            ? (isDark ? 0.24 : 0.18)
            : isClear
                ? (isDark
                    ? (elevated ? 0.34 : 0.26)
                    : (elevated ? 0.54 : 0.44))
                : (isDark
                    ? (elevated ? 0.48 : 0.40)
                    : (elevated ? 0.68 : 0.58)));

    final topSheen = Colors.white.withValues(
      alpha: isDark
          ? (highlighted ? 0.10 : (isClear ? 0.07 : 0.05))
          : (highlighted ? 0.38 : (isClear ? 0.42 : 0.32)),
    );
    final bottomFill = baseTint.withValues(alpha: resolvedOpacity);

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
        ],
        stops: const [0.0, 1.0],
      ),
      border: showBorder
          ? Border.all(
              color: specularColor ??
                  (highlighted
                      ? colors.primary.withValues(alpha: isDark ? 0.55 : 0.45)
                      : (isDark ? Colors.white : colors.outline).withValues(
                          alpha: increaseContrast
                              ? (isDark ? 0.36 : 0.45)
                              : (isDark ? 0.12 : 0.16),
                        )),
              width: increaseContrast ? 1.0 : borderWidth,
            )
          : null,
      boxShadow: boxShadow ??
          (elevated
              ? [
                  BoxShadow(
                    color:
                        Colors.black.withValues(alpha: isDark ? 0.22 : 0.08),
                    blurRadius: 20,
                    spreadRadius: -4,
                    offset: const Offset(0, 6),
                  ),
                ]
              : null),
    );
  }
}

/// Core Liquid Glass container used across Better AnymeX.
///
/// Strictly follows Apple's official AppKit (`NSGlassEffectView`, macOS 26/27)
/// and UIKit (`UIGlassEffect` + `UICornerConfiguration`, iOS 26/27) guidelines:
/// - On macOS/iOS when [tier] == [LiquidGlassTier.native], renders a **pure**
///   native `NSGlassEffectView` / `UIGlassEffect` with zero fake Flutter
///   gradient overlays, zero duplicate specular borders, and `tintColor == nil`
///   unless a semantic tint was explicitly provided.
/// - Passes full corner geometry (`isCapsule` or per-corner radii) to native
///   macOS 27 `NSViewCornerConfiguration` / iOS 26 `UICornerConfiguration`.
/// - Respects macOS/iOS Reduce Transparency, Increase Contrast, and Reduce
///   Motion accessibility preferences live.
/// - Provides a [LiquidGlassScope] to descendants to prevent glass-on-glass.
class LiquidGlassSurface extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final bool isCapsule;
  final LiquidGlassTier tier;
  final LiquidGlassStyle? styleOverride;

  /// Optional semantic tint color passed to `NSGlassEffectView.tintColor` /
  /// `UIGlassEffect.tintColor`. Leave `null` (default) for standard adaptive
  /// Liquid Glass so underlying content shines through naturally.
  final Color? tintColor;
  final double? tintOpacity;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final bool isInteractive;
  final double opacity;
  final Duration animateDuration;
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
    this.isCapsule = false,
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
    this.opacity = 1.0,
    this.animateDuration = Duration.zero,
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

  Color? _resolveNativeSemanticTint() {
    if (tintColor == null) return null;
    if (tintOpacity != null) {
      return tintColor!.withValues(alpha: tintOpacity!.clamp(0.0, 1.0));
    }
    return tintColor;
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
        final reduceTransparency = LiquidGlassService.reduceTransparencyRx.value;
        final increaseContrast = LiquidGlassService.increaseContrastRx.value;
        return _buildWithState(
          context,
          enabled: enabled,
          style: style,
          reduceTransparency: reduceTransparency,
          increaseContrast: increaseContrast,
        );
      });
    }
    return Obx(() {
      final reduceTransparency = LiquidGlassService.reduceTransparencyRx.value;
      final increaseContrast = LiquidGlassService.increaseContrastRx.value;
      return _buildWithState(
        context,
        enabled: true,
        style: styleOverride ?? LiquidGlassStyle.regular,
        reduceTransparency: reduceTransparency,
        increaseContrast: increaseContrast,
      );
    });
  }

  Widget _buildWithState(
    BuildContext context, {
    required bool enabled,
    required LiquidGlassStyle style,
    required bool reduceTransparency,
    required bool increaseContrast,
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

    // Apple HIG Accessibility: when Reduce Transparency is active, replace
    // transparent glass with a solid, high-contrast adaptive surface.
    if (reduceTransparency) {
      final solidBg = tintColor != null
          ? Color.alphaBlend(
              tintColor!.withValues(alpha: tintOpacity ?? 0.24),
              isDark ? colors.surfaceContainerHigh : colors.surface,
            )
          : (isDark ? colors.surfaceContainerHigh : colors.surface);
      return Container(
        width: width,
        height: height,
        margin: margin,
        padding: padding,
        constraints: constraints,
        alignment: alignment,
        decoration: BoxDecoration(
          color: solidBg,
          borderRadius: borderRadius,
          border: Border.all(
            color: colors.outline.withValues(
              alpha: increaseContrast ? 0.65 : 0.28,
            ),
            width: increaseContrast ? 1.2 : 0.8,
          ),
          boxShadow: boxShadow ??
              (tier == LiquidGlassTier.native
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.30 : 0.12,
                        ),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null),
        ),
        child: LiquidGlassScope(
          isInsideGlass: true,
          child: child,
        ),
      );
    }

    final isApple = _isAppleTarget();
    final useNativePlatformView =
        tier == LiquidGlassTier.native && !suspendNative && isApple;

    Widget contentChild = padding != null || alignment != null
        ? Container(
            padding: padding,
            alignment: alignment,
            child: child,
          )
        : child;

    if (useNativePlatformView) {
      // Strictly native AppKit NSGlassEffectView / UIKit UIGlassEffect:
      // - No fake Flutter gradient scrim layered over the native material
      // - No duplicate AnymeXBorder stroke fighting native specular refraction
      // - No duplicate Flutter BoxShadow fighting native elevation shadow
      // - Semantic tintColor is null by default so glass adapts to content
      final semanticTint = _resolveNativeSemanticTint();
      final appearanceMode = _resolveNativeAppearanceMode(context);

      return Container(
        width: width,
        height: height,
        margin: margin,
        constraints: constraints,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: _NativeGlassBackdrop(
                  cornerRadius: _resolveUniformRadius(),
                  borderRadius: borderRadius,
                  isCapsule: isCapsule,
                  style: style,
                  tintColor: semanticTint,
                  isDark: isDark,
                  appearance: appearanceMode,
                  isInteractive: isInteractive,
                  opacity: opacity,
                  animateDurationMs: animateDuration.inMilliseconds,
                ),
              ),
            ),
            LiquidGlassScope(
              isInsideGlass: true,
              child: contentChild,
            ),
          ],
        ),
      );
    }

    // Optical Flutter Liquid Glass fallback (for non-Apple platforms,
    // `surface` tier, or suspended-native transitions).
    final effectiveBorder = showSpecularBorder
        ? AnymeXBorder.boxBorder(
            context,
            width: increaseContrast ? 1.15 : borderWidth,
            lightSource: Alignment.topLeft,
            specularColor: specularColor ??
                Colors.white.withValues(
                  alpha: isDark
                      ? (isClear ? 0.34 : 0.26)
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

    final shouldBlur =
        (tier == LiquidGlassTier.native || enableBackdropBlur) &&
            fallbackBlurSigma > 0;

    final baseFillColor = tintColor ??
        (isDark ? colors.surfaceContainerHigh : colors.surface);
    final resolvedOpacity = tintOpacity ??
        (tier == LiquidGlassTier.native
            ? (isClear
                ? (isDark ? 0.26 : 0.40)
                : (isDark ? 0.44 : 0.60))
            : (isClear
                ? (isDark ? 0.24 : 0.38)
                : (isDark ? 0.38 : 0.54)));

    final topHighlight = Colors.white.withValues(
      alpha: isDark ? (isClear ? 0.12 : 0.08) : (isClear ? 0.52 : 0.40),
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
      child: LiquidGlassScope(
        isInsideGlass: true,
        child: child,
      ),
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
/// player/reader circular controls). Uses native `.capsule` corner
/// configuration on macOS 27+ and iOS 26+.
class LiquidGlassCircle extends StatelessWidget {
  final Widget child;
  final double size;
  final LiquidGlassTier tier;
  final LiquidGlassStyle? styleOverride;
  final Color? tintColor;
  final double? tintOpacity;
  final bool isInteractive;
  final double opacity;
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
    this.opacity = 1.0,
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
      isCapsule: true,
      tier: tier,
      styleOverride: styleOverride,
      tintColor: tintColor,
      tintOpacity: tintOpacity,
      isInteractive: isInteractive,
      opacity: opacity,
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

// MARK: - Grouped Native Liquid Glass Container (`NSGlassEffectContainerView` / `UIGlassContainerEffect`)

class _GlassMemberRegistration {
  final String id;
  final GlobalKey key;
  final BorderRadius borderRadius;
  final bool isCapsule;
  final LiquidGlassStyle? styleOverride;
  final Color? tintColor;
  final double? tintOpacity;
  final bool isInteractive;
  final double opacity;
  final bool visible;

  const _GlassMemberRegistration({
    required this.id,
    required this.key,
    required this.borderRadius,
    required this.isCapsule,
    required this.styleOverride,
    required this.tintColor,
    required this.tintOpacity,
    required this.isInteractive,
    required this.opacity,
    required this.visible,
  });

  Color? resolvedTint() {
    if (tintColor == null) return null;
    if (tintOpacity != null) {
      return tintColor!.withValues(alpha: tintOpacity!.clamp(0.0, 1.0));
    }
    return tintColor;
  }
}

class _NativeGlassContainerScope extends InheritedWidget {
  final _NativeLiquidGlassContainerState? controller;
  final bool useNativeContainer;
  final LiquidGlassStyle containerStyle;
  final bool forceGlass;
  final bool suspendNative;

  const _NativeGlassContainerScope({
    required this.controller,
    required this.useNativeContainer,
    required this.containerStyle,
    required this.forceGlass,
    required this.suspendNative,
    required super.child,
  });

  static _NativeGlassContainerScope? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_NativeGlassContainerScope>();
  }

  @override
  bool updateShouldNotify(_NativeGlassContainerScope oldWidget) {
    return oldWidget.controller != controller ||
        oldWidget.useNativeContainer != useNativeContainer ||
        oldWidget.containerStyle != containerStyle ||
        oldWidget.forceGlass != forceGlass ||
        oldWidget.suspendNative != suspendNative;
  }
}

/// Groups multiple nearby [LiquidGlassMember] elements into a **single** native
/// `NSGlassEffectContainerView` (macOS 26+) or `UIGlassContainerEffect`
/// (iOS 26+) per Apple's official Liquid Glass documentation.
///
/// Benefits per Apple's AppKit/UIKit guides:
/// 1. Batch-renders all descendant glass elements in one compositor pass.
/// 2. Enables fluid proximity-based optical merging/morphing controlled by
///    [spacing] (`0.0` batches without merging; `10.0–24.0` blends nearby pills).
/// 3. Falls back cleanly to individual optical [LiquidGlassSurface] widgets on
///    non-Apple platforms or when Reduce Transparency is active.
class NativeLiquidGlassContainer extends StatefulWidget {
  final Widget child;

  /// Proximity threshold in logical points at which sibling glass surfaces
  /// begin to optically merge (`NSGlassEffectContainerView.spacing` /
  /// `UIGlassContainerEffect.spacing`).
  final double spacing;
  final LiquidGlassStyle? styleOverride;
  final double opacity;
  final Duration animateDuration;
  final bool suspendNative;
  final bool forceGlass;

  const NativeLiquidGlassContainer({
    super.key,
    required this.child,
    this.spacing = 0.0,
    this.styleOverride,
    this.opacity = 1.0,
    this.animateDuration = Duration.zero,
    this.suspendNative = false,
    this.forceGlass = false,
  });

  @override
  State<NativeLiquidGlassContainer> createState() =>
      _NativeLiquidGlassContainerState();
}

class _NativeLiquidGlassContainerState
    extends State<NativeLiquidGlassContainer> {
  final GlobalKey _containerKey = GlobalKey();
  final Map<String, _GlassMemberRegistration> _members = {};

  MethodChannel? _channel;
  bool _syncScheduled = false;
  String? _lastSentSignature;
  LiquidGlassStyle _activeStyle = LiquidGlassStyle.regular;
  String _activeAppearance = 'system';
  bool _activeIsDark = true;

  void _registerOrUpdate(_GlassMemberRegistration reg) {
    _members[reg.id] = reg;
    _scheduleSync();
  }

  void _unregister(String id, GlobalKey key) {
    final existing = _members[id];
    if (existing != null && identical(existing.key, key)) {
      _members.remove(id);
      _scheduleSync();
    }
  }

  void _scheduleSync() {
    if (_syncScheduled || !mounted) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      _syncGeometryToNative();
    });
  }

  void _onPlatformViewCreated(int viewId) {
    _channel = MethodChannel('anymex/native_glass_container_$viewId');
    _lastSentSignature = null;
    _scheduleSync();
  }

  List<Map<String, dynamic>> _collectItemPayloads() {
    final containerRender =
        _containerKey.currentContext?.findRenderObject() as RenderBox?;
    if (containerRender == null || !containerRender.hasSize) {
      return const [];
    }

    final items = <Map<String, dynamic>>[];
    for (final reg in _members.values) {
      if (!reg.visible) continue;
      final memberBox =
          reg.key.currentContext?.findRenderObject() as RenderBox?;
      if (memberBox == null || !memberBox.hasSize) continue;
      final size = memberBox.size;
      if (size.width <= 0.5 || size.height <= 0.5) continue;

      final offset =
          memberBox.localToGlobal(Offset.zero, ancestor: containerRender);
      final effectiveStyle = reg.styleOverride ?? _activeStyle;
      final radii = reg.borderRadius;
      final maxRadius = [
        radii.topLeft.x,
        radii.topRight.x,
        radii.bottomLeft.x,
        radii.bottomRight.x,
      ].reduce((a, b) => a > b ? a : b);

      items.add(<String, dynamic>{
        'id': reg.id,
        'x': _quantize(offset.dx),
        'y': _quantize(offset.dy),
        'width': _quantize(size.width),
        'height': _quantize(size.height),
        'cornerRadius': _quantize(maxRadius),
        'topLeft': _quantize(radii.topLeft.x),
        'topRight': _quantize(radii.topRight.x),
        'bottomLeft': _quantize(radii.bottomLeft.x),
        'bottomRight': _quantize(radii.bottomRight.x),
        'isCapsule': reg.isCapsule,
        'style': effectiveStyle == LiquidGlassStyle.clear ? 'clear' : 'regular',
        'tintColor': reg.resolvedTint()?.toARGB32(),
        'isInteractive': reg.isInteractive,
        'opacity': reg.opacity.clamp(0.0, 1.0),
      });
    }
    return items;
  }

  double _quantize(double value) => (value * 2.0).roundToDouble() / 2.0;

  void _syncGeometryToNative() {
    final channel = _channel;
    if (channel == null) return;

    final items = _collectItemPayloads();
    final payload = <String, dynamic>{
      'spacing': widget.spacing,
      'appearance': _activeAppearance,
      'isDark': _activeIsDark,
      'opacity': widget.opacity.clamp(0.0, 1.0),
      'animateDurationMs': widget.animateDuration.inMilliseconds,
      'items': items,
    };

    final signature = _buildSignature(payload, items);
    if (signature == _lastSentSignature) return;
    _lastSentSignature = signature;

    channel.invokeMethod('syncItems', payload).catchError((_) {});
  }

  String _buildSignature(
    Map<String, dynamic> payload,
    List<Map<String, dynamic>> items,
  ) {
    final buf = StringBuffer()
      ..write(payload['spacing'])
      ..write('|')
      ..write(payload['appearance'])
      ..write('|')
      ..write(payload['isDark'])
      ..write('|')
      ..write(payload['opacity'])
      ..write('|');
    for (final item in items) {
      buf
        ..write(item['id'])
        ..write(':')
        ..write(item['x'])
        ..write(',')
        ..write(item['y'])
        ..write(',')
        ..write(item['width'])
        ..write(',')
        ..write(item['height'])
        ..write(',')
        ..write(item['cornerRadius'])
        ..write(',')
        ..write(item['topLeft'])
        ..write(',')
        ..write(item['topRight'])
        ..write(',')
        ..write(item['bottomLeft'])
        ..write(',')
        ..write(item['bottomRight'])
        ..write(',')
        ..write(item['isCapsule'])
        ..write(',')
        ..write(item['style'])
        ..write(',')
        ..write(item['tintColor'])
        ..write(',')
        ..write(item['isInteractive'])
        ..write(',')
        ..write(item['opacity'])
        ..write(';');
    }
    return buf.toString();
  }

  @override
  void didUpdateWidget(covariant NativeLiquidGlassContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleSync();
  }

  @override
  Widget build(BuildContext context) {
    Widget buildBody({
      required bool enabled,
      required LiquidGlassStyle style,
      required bool reduceTransparency,
    }) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      final appearanceMode = _resolveNativeAppearanceMode(context);
      _activeStyle = style;
      _activeAppearance = appearanceMode;
      _activeIsDark = isDark;

      final useNative = enabled &&
          !widget.suspendNative &&
          !reduceTransparency &&
          _isAppleTarget();

      if (!useNative) {
        return _NativeGlassContainerScope(
          controller: null,
          useNativeContainer: false,
          containerStyle: style,
          forceGlass: widget.forceGlass,
          suspendNative: widget.suspendNative,
          child: widget.child,
        );
      }

      _scheduleSync();

      final creationParams = <String, dynamic>{
        'spacing': widget.spacing,
        'appearance': appearanceMode,
        'isDark': isDark,
        'opacity': widget.opacity.clamp(0.0, 1.0),
        'animateDurationMs': widget.animateDuration.inMilliseconds,
        'items': const <Map<String, dynamic>>[],
      };

      final Widget platformContainer =
          defaultTargetPlatform == TargetPlatform.macOS
              ? AppKitView(
                  viewType: 'anymex/native_glass_container',
                  layoutDirection: TextDirection.ltr,
                  hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                  creationParams: creationParams,
                  creationParamsCodec: const StandardMessageCodec(),
                  onPlatformViewCreated: _onPlatformViewCreated,
                )
              : UiKitView(
                  viewType: 'anymex/native_glass_container',
                  layoutDirection: TextDirection.ltr,
                  hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                  creationParams: creationParams,
                  creationParamsCodec: const StandardMessageCodec(),
                  onPlatformViewCreated: _onPlatformViewCreated,
                );

      return NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          _scheduleSync();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          child: Stack(
            key: _containerKey,
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: platformContainer,
                ),
              ),
              _NativeGlassContainerScope(
                controller: this,
                useNativeContainer: true,
                containerStyle: style,
                forceGlass: widget.forceGlass,
                suspendNative: widget.suspendNative,
                child: LiquidGlassScope(
                  isInsideGlass: true,
                  child: widget.child,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (Get.isRegistered<Settings>()) {
      final settings = Get.find<Settings>();
      return Obx(() {
        final enabled = widget.forceGlass || settings.liquidGlassEnabled;
        final style = widget.styleOverride ??
            (settings.liquidGlassStyle == 1
                ? LiquidGlassStyle.clear
                : LiquidGlassStyle.regular);
        final reduceTransparency =
            LiquidGlassService.reduceTransparencyRx.value;
        return buildBody(
          enabled: enabled,
          style: style,
          reduceTransparency: reduceTransparency,
        );
      });
    }

    return Obx(() {
      final reduceTransparency = LiquidGlassService.reduceTransparencyRx.value;
      return buildBody(
        enabled: true,
        style: widget.styleOverride ?? LiquidGlassStyle.regular,
        reduceTransparency: reduceTransparency,
      );
    });
  }
}

/// An individual glass element inside a [NativeLiquidGlassContainer].
///
/// When inside an active native [NativeLiquidGlassContainer] on macOS/iOS,
/// registers its layout bounds with the parent `NSGlassEffectContainerView` /
/// `UIGlassContainerEffect` so all siblings batch-render and merge optically
/// without creating separate platform views.
///
/// When outside a native container (non-Apple platforms, Reduce Transparency,
/// or suspended animation), transparently renders as a [LiquidGlassSurface].
class LiquidGlassMember extends StatefulWidget {
  final String id;
  final Widget child;
  final BorderRadius borderRadius;
  final bool isCapsule;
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
  final double opacity;
  final bool visible;
  final bool forceGlass;
  final double fallbackBlurSigma;
  final List<BoxShadow>? boxShadow;
  final Color? specularColor;
  final Widget Function(BuildContext context, Widget child)? nonGlassBuilder;

  const LiquidGlassMember({
    super.key,
    required this.id,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
    this.isCapsule = false,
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
    this.opacity = 1.0,
    this.visible = true,
    this.forceGlass = false,
    this.fallbackBlurSigma = 22.0,
    this.boxShadow,
    this.specularColor,
    this.nonGlassBuilder,
  });

  @override
  State<LiquidGlassMember> createState() => _LiquidGlassMemberState();
}

class _LiquidGlassMemberState extends State<LiquidGlassMember> {
  final GlobalKey _memberKey = GlobalKey();
  _NativeLiquidGlassContainerState? _attachedController;
  String? _registeredId;

  void _syncRegistration(_NativeGlassContainerScope? scope) {
    final controller =
        (scope != null && scope.useNativeContainer) ? scope.controller : null;

    if (_attachedController != null &&
        (_attachedController != controller || _registeredId != widget.id)) {
      _attachedController!._unregister(_registeredId ?? widget.id, _memberKey);
      _attachedController = null;
      _registeredId = null;
    }

    if (controller != null) {
      _attachedController = controller;
      _registeredId = widget.id;
      controller._registerOrUpdate(
        _GlassMemberRegistration(
          id: widget.id,
          key: _memberKey,
          borderRadius: widget.borderRadius,
          isCapsule: widget.isCapsule,
          styleOverride: widget.styleOverride,
          tintColor: widget.tintColor,
          tintOpacity: widget.tintOpacity,
          isInteractive: widget.isInteractive,
          opacity: widget.opacity,
          visible: widget.visible,
        ),
      );
    }
  }

  @override
  void dispose() {
    _attachedController?._unregister(_registeredId ?? widget.id, _memberKey);
    _attachedController = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = _NativeGlassContainerScope.maybeOf(context);
    _syncRegistration(scope);

    if (scope != null && scope.useNativeContainer) {
      final inner = Container(
        key: _memberKey,
        width: widget.width,
        height: widget.height,
        padding: widget.padding,
        constraints: widget.constraints,
        alignment: widget.alignment,
        child: widget.child,
      );
      if (widget.margin != null) {
        return Padding(padding: widget.margin!, child: inner);
      }
      return inner;
    }

    return LiquidGlassSurface(
      width: widget.width,
      height: widget.height,
      margin: widget.margin,
      padding: widget.padding,
      constraints: widget.constraints,
      alignment: widget.alignment,
      borderRadius: widget.borderRadius,
      isCapsule: widget.isCapsule,
      tier: LiquidGlassTier.native,
      styleOverride: widget.styleOverride ?? scope?.containerStyle,
      tintColor: widget.tintColor,
      tintOpacity: widget.tintOpacity,
      isInteractive: widget.isInteractive,
      opacity: widget.opacity,
      forceGlass: widget.forceGlass || (scope?.forceGlass ?? false),
      suspendNative: scope?.suspendNative ?? false,
      fallbackBlurSigma: widget.fallbackBlurSigma,
      boxShadow: widget.boxShadow,
      specularColor: widget.specularColor,
      nonGlassBuilder: widget.nonGlassBuilder,
      child: widget.child,
    );
  }
}

/// Subtle soft scroll-edge feather matching Apple's `NSScrollEdgeEffectStyle.softStyle`
/// / `UIScrollEdgeEffect` so scrollable content dissolves smoothly beneath
/// floating Liquid Glass headers and bars instead of hitting a hard divider.
class LiquidGlassScrollEdgeMask extends StatelessWidget {
  final AlignmentGeometry begin;
  final AlignmentGeometry end;
  final double height;
  final double opacity;

  const LiquidGlassScrollEdgeMask.top({
    super.key,
    this.height = 36,
    this.opacity = 0.24,
  })  : begin = Alignment.topCenter,
        end = Alignment.bottomCenter;

  const LiquidGlassScrollEdgeMask.bottom({
    super.key,
    this.height = 44,
    this.opacity = 0.26,
  })  : begin = Alignment.bottomCenter,
        end = Alignment.topCenter;

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    return IgnorePointer(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: begin,
              end: end,
              colors: [
                surface.withValues(alpha: opacity),
                surface.withValues(alpha: opacity * 0.35),
                surface.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
  }
}

class _NativeGlassBackdrop extends StatefulWidget {
  final double cornerRadius;
  final BorderRadius borderRadius;
  final bool isCapsule;
  final LiquidGlassStyle style;
  final Color? tintColor;
  final bool isDark;
  final String appearance;
  final bool isInteractive;
  final double opacity;
  final int animateDurationMs;

  const _NativeGlassBackdrop({
    required this.cornerRadius,
    required this.borderRadius,
    required this.isCapsule,
    required this.style,
    required this.tintColor,
    required this.isDark,
    required this.appearance,
    required this.isInteractive,
    required this.opacity,
    required this.animateDurationMs,
  });

  @override
  State<_NativeGlassBackdrop> createState() => _NativeGlassBackdropState();
}

class _NativeGlassBackdropState extends State<_NativeGlassBackdrop> {
  MethodChannel? _channel;

  Map<String, dynamic> _buildParams() {
    return <String, dynamic>{
      'cornerRadius': widget.cornerRadius,
      'topLeft': widget.borderRadius.topLeft.x,
      'topRight': widget.borderRadius.topRight.x,
      'bottomLeft': widget.borderRadius.bottomLeft.x,
      'bottomRight': widget.borderRadius.bottomRight.x,
      'isCapsule': widget.isCapsule,
      'style': widget.style == LiquidGlassStyle.clear ? 'clear' : 'regular',
      'tintColor': widget.tintColor?.toARGB32(),
      'isDark': widget.isDark,
      'appearance': widget.appearance,
      'isInteractive': widget.isInteractive,
      'opacity': widget.opacity.clamp(0.0, 1.0),
      'animateDurationMs': widget.animateDurationMs,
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
        oldWidget.borderRadius != widget.borderRadius ||
        oldWidget.isCapsule != widget.isCapsule ||
        oldWidget.style != widget.style ||
        oldWidget.tintColor != widget.tintColor ||
        oldWidget.isDark != widget.isDark ||
        oldWidget.appearance != widget.appearance ||
        oldWidget.isInteractive != widget.isInteractive ||
        oldWidget.opacity != widget.opacity) {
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
