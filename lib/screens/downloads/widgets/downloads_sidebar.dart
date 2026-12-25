import 'dart:math' as math;
import 'dart:ui';

import 'package:anymex/controllers/theme.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/downloads/download_screen.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/widgets/downloaded_media_view.dart';
import 'package:anymex/screens/downloads/widgets/koharu_transfer_card.dart';
import 'package:anymex/screens/settings/sub_settings/settings_downloads.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/popup_dismiss_manager.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_titlebar.dart';
import 'package:anymex/widgets/common/liquid_glass.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';

/// Global collapsible slide-over Downloads sidebar rendered above routes so
/// background downloads and Better Koharu transfers stay one click away on
/// every screen (including pushed media details and reader pages).
class DownloadsSidebarOverlay extends StatefulWidget {
  const DownloadsSidebarOverlay({
    super.key,
    this.onOpenFullDownloads,
    this.onOpenSettings,
  });

  final VoidCallback? onOpenFullDownloads;
  final VoidCallback? onOpenSettings;

  @override
  State<DownloadsSidebarOverlay> createState() =>
      _DownloadsSidebarOverlayState();
}

class _DownloadsSidebarOverlayState extends State<DownloadsSidebarOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  late final Animation<double> _curved;
  Worker? _openWorker;
  VoidCallback? _unregisterPopupDismiss;
  final Set<String> _expandedGroupKeys = {};

  DownloadsSidebarController get _sidebar => DownloadsSidebarController.to;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      reverseDuration: const Duration(milliseconds: 190),
      value: _sidebar.isOpen.value ? 1.0 : 0.0,
    );
    _curved = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _syncPopupDismiss(_sidebar.isOpen.value);
    _openWorker = ever<bool>(_sidebar.isOpen, (open) {
      _syncPopupDismiss(open);
      if (open &&
          AnymeXTitleBar.isBorderlessReading.value &&
          !AnymeXTitleBar.isFullScreen.value) {
        AnymeXTitleBar.setTitleBarRevealed(true);
      } else if (!open && AnymeXTitleBar.isBorderlessReading.value) {
        AnymeXTitleBar.handleBorderlessPointerExit();
      } else {
        AnymeXTitleBar.syncWindowControlsVisibility();
      }
      if (!mounted) return;
      if (open) {
        _animController.forward();
      } else {
        _animController.reverse();
      }
    });
  }

  void _syncPopupDismiss(bool open) {
    if (open) {
      _unregisterPopupDismiss ??= PopupDismissManager.instance.registerOverlay(
        _sidebar.close,
        isDownloadsSidebar: true,
      );
    } else {
      _unregisterPopupDismiss?.call();
      _unregisterPopupDismiss = null;
    }
  }

  @override
  void dispose() {
    _unregisterPopupDismiss?.call();
    _unregisterPopupDismiss = null;
    _openWorker?.dispose();
    _animController.dispose();
    super.dispose();
  }

  void _openFullDownloads() {
    _sidebar.close();
    if (widget.onOpenFullDownloads != null) {
      widget.onOpenFullDownloads!();
    } else {
      navigate(() => const DownloadScreen());
    }
  }

  void _openSettings() {
    _sidebar.close();
    if (widget.onOpenSettings != null) {
      widget.onOpenSettings!();
    } else {
      navigate(() => const SettingsDownloads());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AnymeXTitleBar.layoutListenable,
      builder: (context, _) {
        final isFullScreen = AnymeXTitleBar.isFullScreen.value;
        final isBorderless = AnymeXTitleBar.isBorderlessReading.value;
        return AnimatedBuilder(
          animation: _animController,
          builder: (context, _) {
            if (_animController.isDismissed && !_sidebar.isOpen.value) {
              return const IgnorePointer(child: SizedBox.shrink());
            }

            final mq = MediaQuery.of(context);
            final panelWidth = math.min(372.0, mq.size.width * 0.90);
            final isDesktopBar = AnymeXTitleBar.isSupported &&
                !isFullScreen &&
                (!isBorderless ||
                    AnymeXTitleBar.isTitleBarRevealed.value ||
                    _sidebar.isOpen.value);
            final topInset = isDesktopBar ? 40.0 : mq.padding.top;
            final t = _curved.value;

            return Padding(
              padding: EdgeInsets.only(top: topInset),
              child: Stack(
                children: [
                  // Click-outside scrim
                  Positioned.fill(
                    child: Listener(
                      key: const Key('downloads_sidebar_scrim'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (_) => _sidebar.close(),
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: 0.34 * t),
                      ),
                    ),
                  ),
                  // Slide-over right sidebar panel
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: panelWidth,
                    child: FractionalTranslation(
                      translation: Offset(1.0 - t, 0.0),
                      child: _buildPanel(context),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPanel(BuildContext context) {
    final theme = context.colors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isOled =
        Get.isRegistered<ThemeController>() && Get.find<ThemeController>().isOled;
    final useNativeGlass = isLiquidGlassEnabled() && !isOled;

    final panelBg = isOled
        ? const Color(0xFF0A0A0A).withValues(alpha: 0.96)
        : theme.surface.withValues(alpha: isDark ? 0.90 : 0.95);

    final innerContent = SafeArea(
      top: false,
      child: Column(
        children: [
          _buildHeader(context),
          Divider(height: 1, color: theme.outline.opaque(0.12)),
          Expanded(child: _buildBody(context)),
          Divider(height: 1, color: theme.outline.opaque(0.12)),
          _buildFooter(context),
        ],
      ),
    );

    if (useNativeGlass) {
      return _ScopedOverlay(
        child: Material(
          color: Colors.transparent,
          child: LiquidGlassSurface(
            tier: LiquidGlassTier.native,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(20),
              bottomLeft: Radius.circular(20),
            ),
            fallbackBlurSigma: 20,
            child: innerContent,
          ),
        ),
      );
    }

    return _ScopedOverlay(
      child: Material(
        color: Colors.transparent,
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              decoration: BoxDecoration(
                color: panelBg,
                border: Border(
                  left: BorderSide(
                    color: theme.outline.opaque(isDark ? 0.22 : 0.16),
                    width: 0.8,
                  ),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.16),
                    blurRadius: 28,
                    offset: const Offset(-6, 0),
                  ),
                ],
              ),
              child: innerContent,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Obx(() {
        final dl = Get.isRegistered<DownloadController>()
            ? Get.find<DownloadController>()
            : null;
        final koharu = Get.isRegistered<KoharuController>()
            ? Get.find<KoharuController>()
            : null;

        // Subscribe to observables for live updates.
        dl?.activeTasks.length;
        dl?.activeMangaTasks.length;
        dl?.taskSpeedBytesPerSec.length;
        koharu?.transfers.length;
        koharu?.transferSpeedBytesPerSec.length;

        final activeCount = _sidebar.activeDownloadCount;
        final speed = _sidebar.totalActiveSpeed;

        final canPauseAll = dl != null &&
            (dl.activeTasks.any((t) =>
                    t.status == DownloadStatus.downloading ||
                    t.status == DownloadStatus.queued) ||
                dl.activeMangaTasks.any((t) =>
                    t.status == MangaDownloadStatus.downloading ||
                    t.status == MangaDownloadStatus.fetchingPages ||
                    t.status == MangaDownloadStatus.queued));
        final canResumeAll = !canPauseAll &&
            dl != null &&
            (dl.activeTasks.any((t) => t.status == DownloadStatus.paused) ||
                dl.activeMangaTasks
                    .any((t) => t.status == MangaDownloadStatus.paused));

        return Row(
          children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                color: theme.primaryContainer.opaque(0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                HugeIcons.strokeRoundedDownload04,
                size: 16,
                color: theme.primary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      const AnymeXText(
                        'Downloads',
                        size: 15,
                        variant: TextVariant.bold,
                      ),
                      if (activeCount > 0) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: theme.primary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: AnymeXText(
                            '$activeCount',
                            size: 10,
                            variant: TextVariant.bold,
                            color: theme.onPrimary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (speed > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          HugeIcons.strokeRoundedFlash,
                          size: 11,
                          color: theme.primary,
                        ),
                        const SizedBox(width: 3),
                        AnymeXText(
                          DownloadSpeedTracker.formatSpeed(speed),
                          size: 11,
                          variant: TextVariant.semiBold,
                          color: theme.primary,
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (canPauseAll || canResumeAll)
              Tooltip(
                message: canPauseAll ? 'Pause all downloads' : 'Resume all downloads',
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    if (canPauseAll) {
                      dl.pauseAllDownloads();
                    } else {
                      dl.resumeAllDownloads();
                    }
                  },
                  icon: Icon(
                    canPauseAll
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                    size: 18,
                    color: theme.primary,
                  ),
                ),
              ),
            Tooltip(
              message: 'Close Downloads Sidebar',
              child: IconButton(
                key: const Key('downloads_sidebar_close_btn'),
                visualDensity: VisualDensity.compact,
                onPressed: _sidebar.close,
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: theme.onSurface.opaque(0.75),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = context.colors;
    return Obx(() {
      final dl = Get.isRegistered<DownloadController>()
          ? Get.find<DownloadController>()
          : null;
      final koharu = Get.isRegistered<KoharuController>()
          ? Get.find<KoharuController>()
          : null;

      final koharuTransfers =
          koharu?.transfers.toList(growable: false) ?? const <KoharuTransferTask>[];
      final animeTasks =
          dl?.activeTasks.toList(growable: false) ?? const <ActiveDownloadTask>[];
      final mangaTasks = dl?.activeMangaTasks.toList(growable: false) ??
          const <ActiveMangaDownloadTask>[];
      final recentDownloaded = dl?.downloadedMedia.toList(growable: false) ??
          const <DownloadedMediaSummary>[];
      // Subscribe to speed ticks
      dl?.taskSpeedBytesPerSec.length;
      koharu?.transferSpeedBytesPerSec.length;

      final groups = _groupActiveDownloads(dl, animeTasks, mangaTasks);
      final hasActivity = koharuTransfers.isNotEmpty || groups.isNotEmpty;

      if (!hasActivity) {
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              decoration: BoxDecoration(
                color: theme.surfaceContainer.opaque(0.35),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: theme.outline.opaque(0.12)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    HugeIcons.strokeRoundedDownload04,
                    size: 38,
                    color: theme.onSurface.opaque(0.22),
                  ),
                  const SizedBox(height: 10),
                  AnymeXText(
                    'No active downloads',
                    size: 14,
                    variant: TextVariant.semiBold,
                    color: theme.onSurface.opaque(0.65),
                  ),
                  const SizedBox(height: 4),
                  AnymeXText(
                    'Background chapter downloads and Better Koharu transfers appear here live while you browse.',
                    size: 11.5,
                    textAlign: TextAlign.center,
                    color: theme.onSurface.opaque(0.45),
                  ),
                ],
              ),
            ),
            if (recentDownloaded.isNotEmpty) ...[
              const SizedBox(height: 16),
              _buildSectionHeader(
                theme,
                title: 'Offline Library',
                count: recentDownloaded.length,
              ),
              const SizedBox(height: 8),
              for (final item in recentDownloaded.take(6))
                _buildRecentDownloadTile(context, item),
            ],
          ],
        );
      }

      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (koharu != null && koharuTransfers.isNotEmpty) ...[
            _buildSectionHeader(
              theme,
              title: 'Better Koharu',
              count: koharuTransfers.length,
              trailing: koharu.hasFinishedTransfers
                  ? TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: koharu.clearFinishedTransfers,
                      child: const Text(
                        'Clear finished',
                        style: TextStyle(fontSize: 11),
                      ),
                    )
                  : null,
            ),
            const SizedBox(height: 8),
            for (final task in koharuTransfers)
              KoharuTransferCard(
                task: task,
                koharu: koharu,
                compact: true,
              ),
            if (groups.isNotEmpty) const SizedBox(height: 8),
          ],
          if (dl != null && groups.isNotEmpty) ...[
            _buildSectionHeader(
              theme,
              title: 'Media Downloads',
              count: animeTasks.length + mangaTasks.length,
            ),
            const SizedBox(height: 8),
            for (final group in groups)
              _buildDownloadGroupCard(context, dl, group),
          ],
        ],
      );
    });
  }

  Widget _buildSectionHeader(
    ColorScheme theme, {
    required String title,
    required int count,
    Widget? trailing,
  }) {
    return Row(
      children: [
        AnymeXText(
          title,
          size: 12,
          variant: TextVariant.bold,
          color: theme.onSurface.opaque(0.75),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: theme.surfaceContainerHighest.opaque(0.5),
            borderRadius: BorderRadius.circular(999),
          ),
          child: AnymeXText(
            '$count',
            size: 10,
            variant: TextVariant.bold,
            color: theme.onSurface.opaque(0.65),
          ),
        ),
        const Spacer(),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _buildRecentDownloadTile(
    BuildContext context,
    DownloadedMediaSummary item,
  ) {
    final theme = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: theme.surfaceContainer.opaque(0.4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.outline.opaque(0.12)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          _sidebar.close();
          navigate(() => DownloadedMediaView(summary: item));
        },
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: item.poster != null && item.poster!.trim().isNotEmpty
                    ? AnymeXImage(
                        imageUrl: item.poster!,
                        width: 34,
                        height: 48,
                        radius: 8,
                        fit: BoxFit.cover,
                      )
                    : Container(
                        width: 34,
                        height: 48,
                        color: theme.primary.opaque(0.12),
                        child: Icon(
                          item.mediaType == 'Manga'
                              ? HugeIcons.strokeRoundedBook02
                              : HugeIcons.strokeRoundedPlay,
                          size: 16,
                          color: theme.primary,
                        ),
                      ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnymeXText(
                      item.title,
                      size: 12.5,
                      variant: TextVariant.semiBold,
                      maxLines: 1,
                    ),
                    const SizedBox(height: 2),
                    AnymeXText(
                      '${item.mediaType} · ${item.extensionName}',
                      size: 10.5,
                      color: theme.onSurface.opaque(0.55),
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: theme.onSurface.opaque(0.45),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDownloadGroupCard(
    BuildContext context,
    DownloadController dl,
    _SidebarDownloadGroup group,
  ) {
    final theme = context.colors;
    final isExpanded = _expandedGroupKeys.contains(group.key);
    final activeTasks = group.items.where((t) => t.isDownloading).toList();
    final groupSpeed = activeTasks.fold<double>(
      0.0,
      (sum, t) => sum + dl.getTaskSpeed(t.taskId),
    );
    final isDownloading = activeTasks.isNotEmpty;
    final hasPausedOnly = group.canResumeAny && !group.canPauseAny;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: theme.surfaceContainer.opaque(0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDownloading
              ? theme.primary.opaque(0.28)
              : theme.outline.opaque(0.14),
        ),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(14),
              bottom: Radius.circular(isExpanded ? 0 : 14),
            ),
            onTap: () {
              setState(() {
                if (isExpanded) {
                  _expandedGroupKeys.remove(group.key);
                } else {
                  _expandedGroupKeys.add(group.key);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: group.poster != null &&
                                group.poster!.trim().isNotEmpty
                            ? AnymeXImage(
                                imageUrl: group.poster!,
                                width: 38,
                                height: 52,
                                radius: 9,
                                fit: BoxFit.cover,
                              )
                            : Container(
                                width: 38,
                                height: 52,
                                color: theme.primary.opaque(0.14),
                                child: Icon(
                                  group.isManga
                                      ? HugeIcons.strokeRoundedBook02
                                      : HugeIcons.strokeRoundedPlayList,
                                  size: 18,
                                  color: theme.primary,
                                ),
                              ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AnymeXText(
                              group.mediaTitle,
                              size: 13,
                              variant: TextVariant.bold,
                              maxLines: 1,
                            ),
                            const SizedBox(height: 3),
                            AnymeXText(
                              '${group.isManga ? 'Manga' : 'Anime'} · ${group.extensionName} · ${group.items.length} ${group.isManga ? 'ch' : 'ep'}',
                              size: 10.5,
                              color: theme.onSurface.opaque(0.6),
                              maxLines: 1,
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                if (isDownloading && groupSpeed > 0) ...[
                                  Icon(
                                    HugeIcons.strokeRoundedFlash,
                                    size: 11,
                                    color: theme.primary,
                                  ),
                                  const SizedBox(width: 3),
                                  AnymeXText(
                                    DownloadSpeedTracker.formatSpeed(groupSpeed),
                                    size: 10.5,
                                    variant: TextVariant.bold,
                                    color: theme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                AnymeXText(
                                  '${(group.averageProgress * 100).round()}% · ${group.completedCount}/${group.items.length}',
                                  size: 10.5,
                                  color: hasPausedOnly
                                      ? theme.tertiary
                                      : theme.onSurface.opaque(0.65),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (group.canPauseAny || group.canResumeAny)
                            _smallIconCircle(
                              icon: group.canPauseAny
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              bg: theme.primaryContainer.opaque(0.35),
                              fg: theme.primary,
                              onTap: () {
                                if (group.canPauseAny) {
                                  for (final item in group.items) {
                                    if (item.isDownloading || item.isQueued) {
                                      dl.pauseDownload(item.taskId);
                                    }
                                  }
                                } else {
                                  for (final item in group.items) {
                                    if (item.isPaused) {
                                      dl.resumeDownload(item.taskId);
                                    }
                                  }
                                }
                              },
                            ),
                          if (group.failedCount > 0) ...[
                            const SizedBox(width: 4),
                            _smallIconCircle(
                              icon: Icons.refresh_rounded,
                              bg: theme.tertiaryContainer.opaque(0.4),
                              fg: theme.tertiary,
                              onTap: () => dl.retryFailedTasksForSeries(
                                mediaTitle: group.mediaTitle,
                                extensionName: group.extensionName,
                                isManga: group.isManga,
                              ),
                            ),
                          ],
                          const SizedBox(width: 4),
                          _smallIconCircle(
                            icon: Icons.close_rounded,
                            bg: theme.errorContainer.opaque(0.35),
                            fg: theme.error,
                            onTap: () {
                              setState(() => _expandedGroupKeys.remove(group.key));
                              dl.cancelAndRemoveTasks(
                                group.items.map((e) => e.taskId).toList(),
                                isManga: group.isManga,
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: group.averageProgress > 0
                          ? group.averageProgress
                          : null,
                      backgroundColor:
                          theme.surfaceContainerHighest.opaque(0.4),
                      valueColor: AlwaysStoppedAnimation(
                        hasPausedOnly
                            ? theme.primary.opaque(0.4)
                            : theme.primary,
                      ),
                      minHeight: 4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, color: theme.outline.opaque(0.1)),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Column(
                children: [
                  for (final item in group.items)
                    _buildCompactChildItem(theme, dl, item),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCompactChildItem(
    ColorScheme theme,
    DownloadController dl,
    _SidebarDownloadItem item,
  ) {
    final speed = dl.getTaskSpeed(item.taskId);
    final pct = '${(item.progress * 100).round()}%';
    final subtitle = item.isDownloading
        ? (item.isManga && item.totalPages > 0
            ? '${item.completedPages}/${item.totalPages} · $pct'
            : pct)
        : item.isPaused
            ? 'Paused · $pct'
            : item.isFailed
                ? 'Failed'
                : item.isCompleted
                    ? 'Completed'
                    : item.isCancelled
                        ? 'Cancelled'
                        : 'Queued';

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnymeXText(
                  item.displayTitle,
                  size: 11.5,
                  variant: TextVariant.semiBold,
                  maxLines: 1,
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    AnymeXText(
                      subtitle,
                      size: 10.5,
                      color: item.isFailed
                          ? theme.error
                          : item.isCompleted
                              ? Colors.green.shade400
                              : theme.onSurface.opaque(0.6),
                    ),
                    if (item.isDownloading && speed > 0) ...[
                      const SizedBox(width: 6),
                      AnymeXText(
                        DownloadSpeedTracker.formatSpeed(speed),
                        size: 10,
                        variant: TextVariant.bold,
                        color: theme.primary,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          if (item.isFailed)
            _smallIconCircle(
              icon: Icons.refresh_rounded,
              bg: theme.primaryContainer.opaque(0.35),
              fg: theme.primary,
              onTap: () => dl.retryTask(item.taskId),
            )
          else if (item.isDownloading || item.isQueued)
            _smallIconCircle(
              icon: Icons.pause_rounded,
              bg: theme.primaryContainer.opaque(0.35),
              fg: theme.primary,
              onTap: () => dl.pauseDownload(item.taskId),
            )
          else if (item.isPaused)
            _smallIconCircle(
              icon: Icons.play_arrow_rounded,
              bg: theme.primaryContainer.opaque(0.35),
              fg: theme.primary,
              onTap: () => dl.resumeDownload(item.taskId),
            ),
          const SizedBox(width: 4),
          _smallIconCircle(
            icon: Icons.close_rounded,
            bg: theme.surfaceContainerHighest.opaque(0.45),
            fg: item.isActive ? theme.error : theme.onSurface.opaque(0.6),
            onTap: () {
              if (item.isActive) {
                dl.cancelAndRemoveTasks([item.taskId], isManga: item.isManga);
              } else if (item.isManga) {
                dl.removeMangaTask(item.taskId);
              } else {
                dl.removeTask(item.taskId);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _smallIconCircle({
    required IconData icon,
    required Color bg,
    required Color fg,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(5.5),
        decoration: BoxDecoration(
          color: bg,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 13.5, color: fg),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final theme = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.tonalIcon(
              onPressed: _openFullDownloads,
              icon: const Icon(HugeIcons.strokeRoundedFolderLibrary, size: 15),
              label: const Text('Open Downloads'),
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: 'Download Settings',
            child: IconButton(
              onPressed: _openSettings,
              style: IconButton.styleFrom(
                backgroundColor: theme.surfaceContainerHighest.opaque(0.45),
              ),
              icon: Icon(
                Icons.tune_rounded,
                size: 18,
                color: theme.onSurface.opaque(0.8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<_SidebarDownloadGroup> _groupActiveDownloads(
    DownloadController? dl,
    List<ActiveDownloadTask> animeTasks,
    List<ActiveMangaDownloadTask> mangaTasks,
  ) {
    final map = <String, _SidebarDownloadGroup>{};

    void addItem(_SidebarDownloadItem item, String? mediaPoster) {
      final key =
          '${item.isManga ? 'manga' : 'anime'}_${item.mediaTitle}_${item.extensionName}';
      final existing = map[key];
      if (existing != null) {
        existing.items.add(item);
        return;
      }
      final poster = mediaPoster ??
          dl?.downloadedMedia
              .firstWhereOrNull(
                (s) => s.title.toLowerCase() == item.mediaTitle.toLowerCase(),
              )
              ?.poster;
      map[key] = _SidebarDownloadGroup(
        key: key,
        mediaTitle: item.mediaTitle,
        extensionName: item.extensionName,
        isManga: item.isManga,
        poster: poster,
        items: [item],
      );
    }

    for (final t in animeTasks) {
      addItem(
        _SidebarDownloadItem(
          taskId: t.taskId,
          mediaTitle: t.mediaTitle,
          extensionName: t.extensionName,
          displayTitle: t.episode.title?.isNotEmpty == true
              ? 'Ep ${t.episode.number} · ${t.episode.title}'
              : 'Episode ${t.episode.number}',
          progress: t.progress,
          isManga: false,
          completedPages: 0,
          totalPages: 0,
          isDownloading: t.status == DownloadStatus.downloading ||
              t.status == DownloadStatus.fetchingServer,
          isQueued: t.status == DownloadStatus.queued,
          isPaused: t.status == DownloadStatus.paused,
          isCompleted: t.status == DownloadStatus.completed,
          isFailed: t.status == DownloadStatus.failed,
          isCancelled: t.status == DownloadStatus.cancelled,
        ),
        t.media?.poster ?? t.media?.cover,
      );
    }

    for (final t in mangaTasks) {
      addItem(
        _SidebarDownloadItem(
          taskId: t.taskId,
          mediaTitle: t.mediaTitle,
          extensionName: t.extensionName,
          displayTitle: t.chapterDisplay,
          progress: t.progress,
          isManga: true,
          completedPages: t.completedPages,
          totalPages: t.totalPages,
          isDownloading: t.status == MangaDownloadStatus.downloading ||
              t.status == MangaDownloadStatus.fetchingPages,
          isQueued: t.status == MangaDownloadStatus.queued,
          isPaused: t.status == MangaDownloadStatus.paused,
          isCompleted: t.status == MangaDownloadStatus.completed,
          isFailed: t.status == MangaDownloadStatus.failed,
          isCancelled: t.status == MangaDownloadStatus.cancelled,
        ),
        t.media?.poster ?? t.media?.cover,
      );
    }

    return map.values.toList(growable: false);
  }
}

class _SidebarDownloadGroup {
  _SidebarDownloadGroup({
    required this.key,
    required this.mediaTitle,
    required this.extensionName,
    required this.isManga,
    required this.poster,
    required this.items,
  });

  final String key;
  final String mediaTitle;
  final String extensionName;
  final bool isManga;
  final String? poster;
  final List<_SidebarDownloadItem> items;

  double get averageProgress {
    if (items.isEmpty) return 0.0;
    return items.fold<double>(0.0, (sum, i) => sum + i.progress) / items.length;
  }

  int get completedCount => items.where((i) => i.isCompleted).length;
  int get failedCount => items.where((i) => i.isFailed).length;
  bool get canPauseAny => items.any((i) => i.isDownloading || i.isQueued);
  bool get canResumeAny => items.any((i) => i.isPaused);
}

class _SidebarDownloadItem {
  const _SidebarDownloadItem({
    required this.taskId,
    required this.mediaTitle,
    required this.extensionName,
    required this.displayTitle,
    required this.progress,
    required this.isManga,
    required this.completedPages,
    required this.totalPages,
    required this.isDownloading,
    required this.isQueued,
    required this.isPaused,
    required this.isCompleted,
    required this.isFailed,
    required this.isCancelled,
  });

  final String taskId;
  final String mediaTitle;
  final String extensionName;
  final String displayTitle;
  final double progress;
  final bool isManga;
  final int completedPages;
  final int totalPages;
  final bool isDownloading;
  final bool isQueued;
  final bool isPaused;
  final bool isCompleted;
  final bool isFailed;
  final bool isCancelled;

  bool get isActive => isDownloading || isQueued || isPaused;
}

/// Ensures an [Overlay] ancestor exists for [Tooltip] and other overlay-backed
/// widgets even when [DownloadsSidebarOverlay] is mounted inside
/// `GetMaterialApp.builder` above the app's root [Navigator].
class _ScopedOverlay extends StatefulWidget {
  const _ScopedOverlay({required this.child});

  final Widget child;

  @override
  State<_ScopedOverlay> createState() => _ScopedOverlayState();
}

class _ScopedOverlayState extends State<_ScopedOverlay> {
  OverlayEntry? _entry;

  void _ensureEntry() {
    _entry ??= OverlayEntry(builder: (_) => widget.child);
  }

  @override
  void didUpdateWidget(covariant _ScopedOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_entry != null && oldWidget.child != widget.child) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _entry?.markNeedsBuild();
        }
      });
    }
  }

  @override
  void dispose() {
    final entry = _entry;
    _entry = null;
    if (entry != null) {
      entry
        ..remove()
        ..dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Overlay.maybeOf(context) != null) {
      return widget.child;
    }
    _ensureEntry();
    return Overlay(initialEntries: [_entry!]);
  }
}
