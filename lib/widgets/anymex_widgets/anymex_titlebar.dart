import 'dart:io';
import 'dart:ui';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/popup_dismiss_manager.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_animated_logo.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_border.dart';
import 'package:anymex/widgets/common/liquid_glass.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:iconsax/iconsax.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/controllers/discord/discord_rpc.dart';
import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:window_manager/window_manager.dart';
import 'package:win32/win32.dart';
import 'dart:ffi';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    hide isar;
import 'package:get/get.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';

class AnymeXTitleBar {
  static final ValueNotifier<bool> isFullScreen = ValueNotifier(false);
  static final ValueNotifier<bool> isMaximized = ValueNotifier(false);
  static final ValueNotifier<bool> isFocused = ValueNotifier(true);
  static final ValueNotifier<bool> isBorderlessReading = ValueNotifier(false);
  static final ValueNotifier<bool> isTitleBarRevealed = ValueNotifier(false);

  static const MethodChannel _windowControlsChannel =
      MethodChannel('anymex/window_controls');
  static const double _borderlessRevealTriggerY = 16.0;
  static const double _borderlessHideThresholdY = 48.0;
  static final Object _defaultBorderlessOwner = Object();
  static final Set<Object> _borderlessOwners = <Object>{};
  static bool _pointerInsideTitleBar = false;
  static bool _lastNativeControlsVisible = true;
  static bool _windowControlsHandlerRegistered = false;

  static bool get isSupported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  static Listenable get layoutListenable => Listenable.merge([
        isFullScreen,
        isBorderlessReading,
        isTitleBarRevealed,
      ]);

  static bool _isDownloadsSidebarOpen() {
    if (!Get.isRegistered<DownloadsSidebarController>()) return false;
    return Get.find<DownloadsSidebarController>().isOpen.value;
  }

  /// Extra top inset to add to floating reader top controls when borderless
  /// reading is active and the window titlebar is temporarily revealed on
  /// top-edge hover (so reader controls glide cleanly beneath it without
  /// shifting the underlying page).
  static double get activeTopOverlayInset {
    if (!isSupported || isFullScreen.value) return 0.0;
    if (!isBorderlessReading.value) return 0.0;
    return (isTitleBarRevealed.value || _isDownloadsSidebarOpen()) ? 40.0 : 0.0;
  }

  static final _WindowListener _listener = _WindowListener();

  static Future<void> initialize() async {
    if (!isSupported) return;

    if (Platform.isMacOS && !_windowControlsHandlerRegistered) {
      _windowControlsHandlerRegistered = true;
      _windowControlsChannel.setMethodCallHandler((call) async {
        if (call.method == 'onFullScreenChanged') {
          final args = call.arguments as Map?;
          final fullScreen = args?['isFullScreen'] as bool? ?? false;
          _applyFullScreenState(fullScreen);
        }
      });
    }

    final showNativeButtons = Platform.isMacOS;
    final windowOptions = WindowOptions(
      backgroundColor: null,
      skipTaskbar: false,
      titleBarStyle: TitleBarStyle.hidden,
      windowButtonVisibility: showNativeButtons,
    );

    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: showNativeButtons,
      );
      await windowManager.show();
      await windowManager.focus();

      AnymeXTitleBar.isMaximized.value = await windowManager.isMaximized();
      AnymeXTitleBar.isFullScreen.value = await windowManager.isFullScreen();
      await windowManager.setPreventClose(true);
      windowManager.removeListener(_listener);
      windowManager.addListener(_listener);
      await syncWindowControlsVisibility(force: true);
    });
  }

  @visibleForTesting
  static void handleNativeFullScreenChanged(bool fullScreen) {
    _applyFullScreenState(fullScreen);
  }

  @visibleForTesting
  static void resetForTesting() {
    _borderlessOwners.clear();
    _pointerInsideTitleBar = false;
    _lastNativeControlsVisible = true;
    isFullScreen.value = false;
    isBorderlessReading.value = false;
    isTitleBarRevealed.value = false;
  }

  static void _applyFullScreenState(bool fullScreen) {
    if (isFullScreen.value != fullScreen) {
      isFullScreen.value = fullScreen;
    }
    if (fullScreen && isTitleBarRevealed.value) {
      isTitleBarRevealed.value = false;
      _pointerInsideTitleBar = false;
    }
    syncWindowControlsVisibility(force: true);
  }

  static void setBorderlessReading(bool enable, {Object? owner}) {
    if (!isSupported) return;
    final key = owner ?? _defaultBorderlessOwner;
    if (enable) {
      _borderlessOwners.add(key);
    } else {
      _borderlessOwners.remove(key);
    }
    final next = _borderlessOwners.isNotEmpty;
    if (isBorderlessReading.value != next) {
      isBorderlessReading.value = next;
    }
    if (!next) {
      _pointerInsideTitleBar = false;
      if (isTitleBarRevealed.value) {
        isTitleBarRevealed.value = false;
      }
    }
    syncWindowControlsVisibility();
  }

  static void setTitleBarRevealed(bool revealed) {
    if (!isSupported) return;
    final effective = revealed && isBorderlessReading.value && !isFullScreen.value;
    if (isTitleBarRevealed.value != effective) {
      isTitleBarRevealed.value = effective;
    }
    syncWindowControlsVisibility();
  }

  static void handleBorderlessPointerHover(Offset globalPosition) {
    if (!isSupported || !isBorderlessReading.value || isFullScreen.value) {
      return;
    }
    if (globalPosition.dy <= _borderlessRevealTriggerY) {
      setTitleBarRevealed(true);
    } else if (globalPosition.dy > _borderlessHideThresholdY &&
        !_pointerInsideTitleBar &&
        !_isDownloadsSidebarOpen()) {
      setTitleBarRevealed(false);
    }
  }

  static void handleBorderlessPointerExit() {
    if (!isSupported || !isBorderlessReading.value || isFullScreen.value) {
      return;
    }
    if (!_pointerInsideTitleBar && !_isDownloadsSidebarOpen()) {
      setTitleBarRevealed(false);
    }
  }

  static bool get shouldShowNativeWindowControls {
    if (isFullScreen.value) return true;
    if (!isBorderlessReading.value) return true;
    return isTitleBarRevealed.value || _isDownloadsSidebarOpen();
  }

  static Future<void> syncWindowControlsVisibility({bool force = false}) async {
    if (!Platform.isMacOS) return;
    final visible = shouldShowNativeWindowControls;
    if (!force && visible == _lastNativeControlsVisible) return;
    _lastNativeControlsVisible = visible;
    try {
      await _windowControlsChannel.invokeMethod('setVisible', {
        'visible': visible,
      });
    } catch (_) {
      // Ignore in widget tests or platforms without the macOS runner channel.
    }
  }

  static void listenToWin32() {
    final hwnd = GetForegroundWindow();

    final placement = calloc<WINDOWPLACEMENT>();
    GetWindowPlacement(hwnd, placement);

    final isMaximized = placement.ref.showCmd == SW_SHOWMAXIMIZED;
    AnymeXTitleBar.isMaximized.value = isMaximized;

    calloc.free(placement);
  }

  static Widget titleBar() => const _BorderlessAwareTitleBarHost();

  static Future<void> setFullScreen(bool enable) async {
    await windowManager.setFullScreen(enable);
    _applyFullScreenState(enable);
  }

  static Future<void> toggleFullScreen() async {
    final next = !isFullScreen.value;
    await windowManager.setFullScreen(next);
    _applyFullScreenState(next);
  }
}

class _BorderlessAwareTitleBarHost extends StatelessWidget {
  const _BorderlessAwareTitleBarHost();

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AnymeXTitleBar.layoutListenable,
      builder: (context, _) {
        if (AnymeXTitleBar.isFullScreen.value) {
          return const SizedBox.shrink();
        }
        final borderless = AnymeXTitleBar.isBorderlessReading.value;
        if (!borderless) {
          return const _TitleBarWidget(floatingBorderless: false);
        }

        Widget buildOverlay(bool sidebarOpen) {
          final visible =
              AnymeXTitleBar.isTitleBarRevealed.value || sidebarOpen;
          return MouseRegion(
            opaque: false,
            onEnter: (_) {
              AnymeXTitleBar._pointerInsideTitleBar = true;
              if (visible) {
                AnymeXTitleBar.setTitleBarRevealed(true);
              }
            },
            onExit: (_) {
              AnymeXTitleBar._pointerInsideTitleBar = false;
              if (!AnymeXTitleBar._isDownloadsSidebarOpen()) {
                AnymeXTitleBar.setTitleBarRevealed(false);
              }
            },
            child: IgnorePointer(
              ignoring: !visible,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                offset: visible ? Offset.zero : const Offset(0, -1),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 150),
                  curve: Curves.easeOut,
                  opacity: visible ? 1.0 : 0.0,
                  child: const _TitleBarWidget(floatingBorderless: true),
                ),
              ),
            ),
          );
        }

        if (Get.isRegistered<DownloadsSidebarController>()) {
          final sidebar = Get.find<DownloadsSidebarController>();
          return Obx(() => buildOverlay(sidebar.isOpen.value));
        }
        return buildOverlay(false);
      },
    );
  }
}

class _WindowListener extends WindowListener {
  bool _isClosing = false;

  Future<void> _sync() async {
    AnymeXTitleBar.isMaximized.value = await windowManager.isMaximized();
    AnymeXTitleBar._applyFullScreenState(await windowManager.isFullScreen());
  }

  @override
  void onWindowMaximize() => _sync();

  @override
  void onWindowUnmaximize() => _sync();

  @override
  void onWindowEnterFullScreen() {
    AnymeXTitleBar._applyFullScreenState(true);
  }

  @override
  void onWindowLeaveFullScreen() {
    AnymeXTitleBar._applyFullScreenState(false);
  }

  @override
  void onWindowFocus() => AnymeXTitleBar.isFocused.value = true;

  @override
  void onWindowBlur() => AnymeXTitleBar.isFocused.value = false;

  @override
  void onWindowResized() async {
    if (Platform.isWindows) {
      AnymeXTitleBar.listenToWin32();
    }
  }

  @override
  void onWindowClose() async {
    if (_isClosing) return;
    _isClosing = true;

    try {
      await windowManager.hide();
      await windowManager.setSkipTaskbar(true);
    } catch (_) {}

    try {
      await Future.wait([
        () async {
          try {
            if (Get.isRegistered<DiscordRPCController>()) {
              await DiscordRPCController.instance
                  .pause()
                  .timeout(const Duration(seconds: 1));
            }
          } catch (e) {
            debugPrint('Error clearing Discord presence on close: $e');
          }
        }(),
        () async {
          try {
            if (Get.isRegistered<NetworkManager>()) {
              Get.find<NetworkManager>().flushPersistedStateNow();
            }
          } catch (e) {
            debugPrint('Error flushing NetworkManager state on close: $e');
          }
          try {
            await BridgeDispatcher()
                .disposeAsync()
                .timeout(const Duration(seconds: 2));
          } catch (_) {}
          try {
            AnymeXExtensionBridge.dispose();
          } catch (e) {
            debugPrint('Error disposing AnymeXExtensionBridge: $e');
          }
        }(),
        () async {
          try {
            if (Get.isRegistered<AddonManager>()) {
              await Get.find<AddonManager>()
                  .get<TorrServerAddon>()
                  .stop()
                  .timeout(const Duration(seconds: 1));
            }
          } catch (e) {
            debugPrint('Error disposing TorrServerAddon: $e');
          }
        }(),
      ]);
    } finally {
      try {
        await windowManager.setPreventClose(false);
      } catch (_) {}
      await windowManager.destroy();
    }
  }
}

class _TitleBarWidget extends StatefulWidget {
  final bool floatingBorderless;

  const _TitleBarWidget({this.floatingBorderless = false});

  @override
  State<_TitleBarWidget> createState() => _TitleBarWidgetState();
}

class _TitleBarWidgetState extends State<_TitleBarWidget> {
  bool _trafficLightsHovered = false;

  Future<void> _toggleMaximize() async {
    final maximized = await windowManager.isMaximized();
    if (maximized) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }

    AnymeXTitleBar.isMaximized.value = await windowManager.isMaximized();
  }

  Widget _buildTrafficLight({
    required Color color,
    required IconData icon,
    required VoidCallback onPressed,
    required bool isFocused,
    required bool isDark,
  }) {
    final active = isFocused || _trafficLightsHovered;
    final dotColor = active
        ? color
        : (isDark
            ? Colors.white.withValues(alpha: 0.22)
            : Colors.black.withValues(alpha: 0.18));

    return GestureDetector(
      onTap: () {
        PopupDismissManager.instance.dismissAll();
        onPressed();
      },
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: dotColor,
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.black.withValues(alpha: active ? 0.18 : 0.08),
              width: 0.5,
            ),
            boxShadow: _trafficLightsHovered
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: 0.35),
                      blurRadius: 4,
                    ),
                  ]
                : null,
          ),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 120),
            opacity: _trafficLightsHovered ? 1.0 : 0.0,
            child: Center(
              child: Icon(
                icon,
                size: 8.5,
                color: Colors.black.withValues(alpha: 0.72),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (Get.isRegistered<Settings>()) {
      return Obx(() {
        Get.find<Settings>().liquidGlassEnabled;
        Get.find<Settings>().liquidGlassStyle;
        return _buildTitleBar(context);
      });
    }
    return _buildTitleBar(context);
  }

  Widget _buildTitleBar(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOled = Get.find<ThemeController>().isOled;
    final defaultColor = context.colors.onSurface;
    final isLiquidGlass = Get.isRegistered<Settings>()
        ? Get.find<Settings>().liquidGlassEnabled
        : true;
    final isMacGlass =
        Platform.isMacOS && isLiquidGlass && !isOled && !widget.floatingBorderless;

    final barContent = Container(
      height: 40,
      decoration: BoxDecoration(
        color: isMacGlass
            ? Colors.transparent
            : widget.floatingBorderless
                ? (isDark
                    ? Colors.black.withValues(alpha: 0.64)
                    : Colors.white.withValues(alpha: 0.78))
                : isDark
                    ? Colors.black.withValues(alpha: isOled ? 0.42 : 0.22)
                    : Colors.white.withValues(alpha: 0.35),
        border: (isMacGlass || isOled) && !widget.floatingBorderless
            ? null
            : Border(
                bottom: BorderSide(
                  color: defaultColor.withValues(
                    alpha: widget.floatingBorderless
                        ? (isDark ? 0.14 : 0.12)
                        : (isDark ? 0.06 : 0.08),
                  ),
                  width: 0.5,
                ),
              ),
        boxShadow: widget.floatingBorderless
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.32 : 0.10),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => PopupDismissManager.instance.dismissAll(),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) {
                  windowManager.startDragging();
                },
                onDoubleTap: _toggleMaximize,
              ),
            ),
          ),
          IgnorePointer(
            child: AnymeXText(
              'AnymeX',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: defaultColor.withValues(alpha: 0.88),
                letterSpacing: 0.3,
              ),
            ),
          ),
          if (!Platform.isMacOS)
            Positioned(
              left: 14,
              child: IgnorePointer(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnymeXAnimatedLogo(
                      size: 26,
                      autoPlay: true,
                      color: defaultColor.withValues(alpha: 0.85),
                    ),
                    if (Get.isRegistered<Settings>())
                      Obx(() {
                        final isIncognito =
                            Get.find<Settings>().isIncognito.value;
                        return AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          transitionBuilder: (child, anim) => FadeTransition(
                            opacity: anim,
                            child: ScaleTransition(scale: anim, child: child),
                          ),
                          child: isIncognito
                              ? Container(
                                  key: const ValueKey('incognito_pill'),
                                  margin: const EdgeInsets.only(left: 10),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: context.colors.error
                                        .withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(20),
                                    border: AnymeXBorder.boxBorder(
                                      context,
                                      specularColor: context.colors.error
                                          .withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Iconsax.eye_slash,
                                        size: 11,
                                        color: context.colors.error,
                                      ),
                                      const SizedBox(width: 4),
                                      AnymeXText(
                                        'Incognito',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                          color: context.colors.error,
                                          letterSpacing: 0.2,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey('no_incognito'),
                                ),
                        );
                      }),
                  ],
                ),
              ),
            ),
          Positioned(
            right: Platform.isMacOS ? 12 : 94,
            child: const _TitleBarDownloadsButton(),
          ),
          if (!Platform.isMacOS)
            Positioned(
              right: 10,
              child: MouseRegion(
                onEnter: (_) => setState(() => _trafficLightsHovered = true),
                onExit: (_) => setState(() => _trafficLightsHovered = false),
                child: ValueListenableBuilder<bool>(
                  valueListenable: AnymeXTitleBar.isFocused,
                  builder: (_, isFocused, __) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildTrafficLight(
                          color: const Color(0xFFFEBC2E),
                          icon: Icons.remove_rounded,
                          onPressed: () => windowManager.minimize(),
                          isFocused: isFocused,
                          isDark: isDark,
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: AnymeXTitleBar.isMaximized,
                          builder: (_, isMaximized, __) {
                            return _buildTrafficLight(
                              color: const Color(0xFF28C840),
                              icon: isMaximized
                                  ? Icons.close_fullscreen_rounded
                                  : Icons.open_in_full_rounded,
                              onPressed: _toggleMaximize,
                              isFocused: isFocused,
                              isDark: isDark,
                            );
                          },
                        ),
                        _buildTrafficLight(
                          color: const Color(0xFFFF5F57),
                          icon: Icons.close_rounded,
                          onPressed: () => windowManager.close(),
                          isFocused: isFocused,
                          isDark: isDark,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );

    if (isMacGlass) {
      return Material(
        color: Colors.transparent,
        child: barContent,
      );
    }

    return Material(
      color: Colors.transparent,
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
          child: barContent,
        ),
      ),
    );
  }
}

class _TitleBarDownloadsButton extends StatefulWidget {
  const _TitleBarDownloadsButton();

  @override
  State<_TitleBarDownloadsButton> createState() =>
      _TitleBarDownloadsButtonState();
}

class _TitleBarDownloadsButtonState extends State<_TitleBarDownloadsButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<DownloadsSidebarController>()) {
      return const SizedBox.shrink();
    }
    final sidebar = Get.find<DownloadsSidebarController>();

    return Obx(() {
      final isOpen = sidebar.isOpen.value;
      if (Get.isRegistered<DownloadController>()) {
        final dl = Get.find<DownloadController>();
        dl.activeTasks.length;
        dl.activeMangaTasks.length;
        dl.taskSpeedBytesPerSec.length;
      }
      if (Get.isRegistered<KoharuController>()) {
        final koharu = Get.find<KoharuController>();
        koharu.transfers.length;
        koharu.transferSpeedBytesPerSec.length;
      }

      final activeCount = sidebar.activeDownloadCount;
      final pendingCount = sidebar.totalPendingOrActiveCount;
      final speed = sidebar.totalActiveSpeed;
      final hasActivity = activeCount > 0 || pendingCount > 0;
      final theme = context.colors;
      final isDark = Theme.of(context).brightness == Brightness.dark;

      final label = activeCount > 0
          ? (speed > 0
              ? '${DownloadSpeedTracker.formatSpeed(speed)} · $activeCount'
              : '$activeCount active')
          : '$pendingCount queued';

      final bgColor = isOpen
          ? theme.primary.withValues(alpha: isDark ? 0.24 : 0.16)
          : hasActivity
              ? theme.primaryContainer.withValues(alpha: isDark ? 0.42 : 0.55)
              : _hovered
                  ? theme.onSurface.withValues(alpha: isDark ? 0.10 : 0.08)
                  : Colors.transparent;

      final borderColor = isOpen || hasActivity
          ? theme.primary.withValues(alpha: isOpen ? 0.5 : 0.3)
          : Colors.transparent;

      final fgColor = isOpen || hasActivity
          ? theme.primary
          : theme.onSurface.withValues(alpha: _hovered ? 0.92 : 0.68);

      final isMacGlass = Platform.isMacOS &&
          isLiquidGlassEnabled() &&
          !(Get.isRegistered<ThemeController>() &&
              Get.find<ThemeController>().isOled);

      final pillInner = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            activeCount > 0 && speed > 0
                ? HugeIcons.strokeRoundedFlash
                : HugeIcons.strokeRoundedDownload04,
            size: 13.5,
            color: fgColor,
          ),
          if (hasActivity) ...[
            const SizedBox(width: 5),
            AnymeXText(
              label,
              size: 10.5,
              variant: TextVariant.bold,
              color: fgColor,
            ),
          ],
        ],
      );

      final button = Semantics(
        label: 'Downloads Sidebar',
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const Key('titlebar_downloads_sidebar_btn'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              PopupDismissManager.instance.dismissAll(
                includeDownloadsSidebar: false,
              );
              sidebar.toggle();
            },
            child: isMacGlass
                ? LiquidGlassSurface(
                    tier: LiquidGlassTier.native,
                    isCapsule: true,
                    isInteractive: true,
                    height: 26,
                    padding: EdgeInsets.symmetric(
                      horizontal: hasActivity ? 10 : 8,
                    ),
                    borderRadius: BorderRadius.circular(13),
                    tintColor: isOpen
                        ? theme.primary.withValues(alpha: isDark ? 0.30 : 0.22)
                        : hasActivity
                            ? theme.primary
                                .withValues(alpha: isDark ? 0.20 : 0.14)
                            : null,
                    child: pillInner,
                  )
                : AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    height: 26,
                    padding: EdgeInsets.symmetric(
                      horizontal: hasActivity ? 9 : 7,
                    ),
                    decoration: BoxDecoration(
                      color: bgColor,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: borderColor, width: 0.7),
                    ),
                    child: pillInner,
                  ),
          ),
        ),
      );

      if (Overlay.maybeOf(context) != null) {
        return Tooltip(
          message: 'Downloads Sidebar',
          waitDuration: const Duration(milliseconds: 450),
          child: button,
        );
      }
      return button;
    });
  }
}
