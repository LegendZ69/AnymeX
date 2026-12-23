import 'dart:async';
import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

class LiquidGlassService {
  LiquidGlassService._();

  static const MethodChannel _glassChannel =
      MethodChannel('anymex/liquid_glass');
  static const MethodChannel _windowChannel =
      MethodChannel('anymex/liquid_glass_window');

  static bool _initialized = false;
  static bool _nativeGlassSupported = false;
  static bool _interactiveGlassSupported = false;
  static bool _cornerConfigurationSupported = false;
  static bool _glassContainerSupported = false;
  static bool _backgroundExtensionSupported = false;
  static bool _scrollEdgeEffectSupported = false;
  static int _osMajorVersion = 0;
  static int _osMinorVersion = 0;
  static int _osPatchVersion = 0;
  static String _osBuild = '';
  static String _platformName = '';

  /// Reactive accessibility flags mirrored live from macOS `NSWorkspace` and
  /// iOS `UIAccessibility` per Apple's "Adopting Liquid Glass" guidelines.
  static final RxBool reduceTransparencyRx = false.obs;
  static final RxBool increaseContrastRx = false.obs;
  static final RxBool reduceMotionRx = false.obs;

  static bool get isApplePlatform =>
      !kIsWeb && (Platform.isMacOS || Platform.isIOS);

  static bool get isMacOS => !kIsWeb && Platform.isMacOS;

  static bool get isIOS => !kIsWeb && Platform.isIOS;

  /// True when running on macOS 26+ or iOS 26+ with real `NSGlassEffectView` /
  /// `UIGlassEffect` support (after [init] completes).
  static bool get isNativeLiquidGlassSupported => _nativeGlassSupported;

  /// True when interactive native glass (`effectIsInteractive` on macOS 27+ /
  /// `isInteractive` on iOS 26+) is supported by the host OS.
  static bool get isInteractiveGlassSupported => _interactiveGlassSupported;

  /// True when native `NSViewCornerConfiguration` (macOS 27+) /
  /// `UICornerConfiguration` (iOS 26+) is supported by the host OS.
  static bool get isCornerConfigurationSupported =>
      _cornerConfigurationSupported;

  /// True when native `NSGlassEffectContainerView` (macOS 26+) /
  /// `UIGlassContainerEffect` (iOS 26+) batching & proximity merging is
  /// supported by the host OS.
  static bool get isGlassContainerSupported => _glassContainerSupported;

  /// True when `NSBackgroundExtensionView` / `UIBackgroundExtensionView` is
  /// available on the host OS.
  static bool get isBackgroundExtensionSupported =>
      _backgroundExtensionSupported;

  /// True when `NSScrollEdgeEffectStyle` (macOS 26.1+) / `UIScrollEdgeEffect`
  /// (iOS 26+) is available on the host OS.
  static bool get isScrollEdgeEffectSupported => _scrollEdgeEffectSupported;

  static int get osMajorVersion => _osMajorVersion;
  static int get osMinorVersion => _osMinorVersion;
  static int get osPatchVersion => _osPatchVersion;
  static String get osBuild => _osBuild;

  static bool get reduceTransparency => reduceTransparencyRx.value;
  static bool get increaseContrast => increaseContrastRx.value;
  static bool get reduceMotion => reduceMotionRx.value;

  /// Concise capability summary for Theme Settings diagnostics.
  static String get capabilitySummary {
    if (!isApplePlatform) {
      return 'Optical frosted Liquid Glass fallback';
    }
    if (!_nativeGlassSupported) {
      return isMacOS
          ? 'Native AppKit vibrancy fallback (macOS < 26)'
          : 'Native UIKit blur fallback (iOS < 26)';
    }
    final osLabel = _platformName == 'ios' ? 'iOS' : 'macOS';
    final ver = _osPatchVersion > 0
        ? '$_osMajorVersion.$_osMinorVersion.$_osPatchVersion'
        : '$_osMajorVersion.$_osMinorVersion';
    final buildSuffix = _osBuild.isNotEmpty ? ' ($_osBuild)' : '';
    final features = <String>[
      isMacOS ? 'NSGlassEffectView' : 'UIGlassEffect',
      if (_glassContainerSupported)
        isMacOS ? 'NSGlassEffectContainerView' : 'UIGlassContainerEffect',
      if (_interactiveGlassSupported) 'Interactive',
      if (_cornerConfigurationSupported)
        isMacOS ? 'CornerConfig' : 'UICornerConfig',
      if (reduceTransparency) 'Reduce Transparency',
    ];
    return '$osLabel $ver$buildSuffix · ${features.join(' · ')}';
  }

  static Future<void> init() async {
    if (_initialized) {
      await syncFromControllers();
      return;
    }
    _initialized = true;

    if (isApplePlatform) {
      _glassChannel.setMethodCallHandler(_handleNativeCallback);
      try {
        final caps =
            await _glassChannel.invokeMapMethod<String, dynamic>('capabilities');
        if (caps != null) {
          _nativeGlassSupported = caps['nativeGlass'] == true;
          _interactiveGlassSupported = caps['interactive'] == true;
          _cornerConfigurationSupported = caps['cornerConfiguration'] == true;
          _glassContainerSupported =
              caps['glassContainer'] == true || _nativeGlassSupported;
          _backgroundExtensionSupported = caps['backgroundExtension'] == true;
          _scrollEdgeEffectSupported = caps['scrollEdgeEffect'] == true;
          _osMajorVersion = (caps['osMajor'] as num?)?.toInt() ?? 0;
          _osMinorVersion = (caps['osMinor'] as num?)?.toInt() ?? 0;
          _osPatchVersion = (caps['osPatch'] as num?)?.toInt() ?? 0;
          _osBuild = (caps['osBuild'] as String?) ?? '';
          _platformName = (caps['platform'] as String?) ??
              (isMacOS ? 'macos' : 'ios');
          _applyAccessibilityMap(caps);
        } else {
          _nativeGlassSupported =
              await _glassChannel.invokeMethod<bool>('isSupported') ?? false;
          _glassContainerSupported = _nativeGlassSupported;
        }
      } catch (_) {
        _nativeGlassSupported = false;
      }
    }

    await syncFromControllers();
  }

  static Future<dynamic> _handleNativeCallback(MethodCall call) async {
    if (call.method == 'accessibilityChanged' && call.arguments is Map) {
      final map = Map<String, dynamic>.from(call.arguments as Map);
      _applyAccessibilityMap(map);
      unawaited(syncFromControllers());
    }
    return null;
  }

  static void _applyAccessibilityMap(Map<String, dynamic> map) {
    if (map.containsKey('reduceTransparency')) {
      reduceTransparencyRx.value = map['reduceTransparency'] == true;
    }
    if (map.containsKey('increaseContrast')) {
      increaseContrastRx.value = map['increaseContrast'] == true;
    }
    if (map.containsKey('reduceMotion')) {
      reduceMotionRx.value = map['reduceMotion'] == true;
    }
  }

  @visibleForTesting
  static void setTestAccessibility({
    bool? reduceTransparency,
    bool? increaseContrast,
    bool? reduceMotion,
  }) {
    if (reduceTransparency != null) {
      reduceTransparencyRx.value = reduceTransparency;
    }
    if (increaseContrast != null) {
      increaseContrastRx.value = increaseContrast;
    }
    if (reduceMotion != null) {
      reduceMotionRx.value = reduceMotion;
    }
  }

  static Future<void> syncFromControllers() async {
    if (!isMacOS) return;

    bool enabled = true;
    bool vibrancy = true;
    bool isOled = false;
    String appearance = 'system';

    if (Get.isRegistered<Settings>()) {
      final settings = Get.find<Settings>();
      enabled = settings.liquidGlassEnabled;
      vibrancy = settings.liquidGlassWindowVibrancy;
    }

    if (Get.isRegistered<ThemeController>()) {
      final theme = Get.find<ThemeController>();
      isOled = theme.isOled;
      if (theme.isSystemMode) {
        appearance = 'system';
      } else {
        appearance = theme.isLightMode ? 'light' : 'dark';
      }
    }

    await configureMacWindow(
      enabled: enabled && vibrancy && !reduceTransparency,
      isOled: isOled,
      appearance: appearance,
    );
  }

  static Future<void> configureMacWindow({
    required bool enabled,
    required bool isOled,
    required String appearance,
    String material = 'underWindowBackground',
  }) async {
    if (!isMacOS) return;
    try {
      await _windowChannel.invokeMethod('configure', <String, dynamic>{
        'enabled': enabled,
        'isOled': isOled,
        'appearance': appearance,
        'material': material,
      });
    } catch (_) {
      // Safe no-op in unit tests or platforms without the native window channel.
    }
  }
}
