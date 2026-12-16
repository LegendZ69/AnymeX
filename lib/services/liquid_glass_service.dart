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
  static int _osMajorVersion = 0;

  static bool get isApplePlatform =>
      !kIsWeb && (Platform.isMacOS || Platform.isIOS);

  static bool get isMacOS => !kIsWeb && Platform.isMacOS;

  static bool get isIOS => !kIsWeb && Platform.isIOS;

  /// True when running on macOS 26+ or iOS 26+ with real NSGlassEffectView /
  /// UIGlassEffect support (after [init] completes).
  static bool get isNativeLiquidGlassSupported => _nativeGlassSupported;

  /// True when interactive native glass (`effectIsInteractive` / `isInteractive`)
  /// is supported by the host OS.
  static bool get isInteractiveGlassSupported => _interactiveGlassSupported;

  static int get osMajorVersion => _osMajorVersion;

  static Future<void> init() async {
    if (_initialized) {
      await syncFromControllers();
      return;
    }
    _initialized = true;

    if (isApplePlatform) {
      try {
        final caps =
            await _glassChannel.invokeMapMethod<String, dynamic>('capabilities');
        if (caps != null) {
          _nativeGlassSupported = caps['nativeGlass'] == true;
          _interactiveGlassSupported = caps['interactive'] == true;
          _osMajorVersion = (caps['osMajor'] as num?)?.toInt() ?? 0;
        } else {
          _nativeGlassSupported =
              await _glassChannel.invokeMethod<bool>('isSupported') ?? false;
        }
      } catch (_) {
        _nativeGlassSupported = false;
      }
    }

    await syncFromControllers();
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
      enabled: enabled && vibrancy,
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
