import 'package:anymex/l10n/l10n_extension.dart';
import 'dart:async';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/track/track_binding_controller.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/controller/download_search_controller.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/settings/sub_settings/settings_downloads.dart';
import 'package:anymex/widgets/header/header.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/screens/anime/widgets/episode_range.dart';
import 'package:anymex/screens/manga/widgets/scanlators_ranges.dart';
import 'package:anymex/screens/downloads/nested_screens/active_downloads/active_downloads.dart';
import 'package:anymex/screens/downloads/widgets/download_permission_dialog.dart';
import 'package:anymex/screens/downloads/widgets/download_server_selector.dart';
import 'package:anymex/screens/downloads/widgets/downloaded_media_view.dart';
import 'package:anymex/screens/downloads/widgets/manga_chapter_download_confirm.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/screens/other_features.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/language.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_bottomsheet.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_dialog.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_progress.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/helper/tv_wrapper.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:anymex/database/database.dart';
import 'dart:io';

Widget _buildDynamicTabBar({
  required ColorScheme colors,
  required List<({String label, IconData icon, int type})> tabs,
  required int currentTab,
  required ValueChanged<int> onChanged,
  double height = 54.0,
}) {
  final total = tabs.length;
  final alignX = total > 1 ? -1.0 + (2.0 * currentTab / (total - 1)) : 0.0;

  return LayoutBuilder(builder: (context, constraints) {
    const minTabWidth = 100.0;
    final naturalTabWidth = constraints.maxWidth / total;
    final tabWidth =
        naturalTabWidth < minTabWidth ? minTabWidth : naturalTabWidth;
    final totalWidth = tabWidth * total;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: totalWidth,
        child: Container(
          height: height,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withOpacity(0.4),
            borderRadius: BorderRadius.circular(height == 54 ? 20 : 16),
            border: Border.all(color: colors.outline.withOpacity(0.1)),
          ),
          child: Stack(children: [
            AnimatedAlign(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutQuint,
              alignment: Alignment(alignX, 0),
              child: FractionallySizedBox(
                widthFactor: 1 / total,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(height == 54 ? 16 : 12),
                    boxShadow: [
                      BoxShadow(
                          color: colors.primary.withOpacity(0.3),
                          blurRadius: 8,
                          offset: const Offset(0, 2))
                    ],
                  ),
                ),
              ),
            ),
            Row(
              children: tabs.map((t) {
                final selected = currentTab == t.type;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (!selected) {
                        HapticFeedback.lightImpact();
                        onChanged(t.type);
                      }
                    },
                    child: AnimatedScale(
                      scale: selected ? 1.05 : 1.0,
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeInOut,
                      child: AnimatedOpacity(
                        opacity: selected ? 1.0 : 0.7,
                        duration: const Duration(milliseconds: 200),
                        child: SizedBox.expand(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(t.icon,
                                  size: height == 54 ? 16 : 14,
                                  color: selected
                                      ? colors.onPrimary
                                      : colors.onSurfaceVariant),
                              const SizedBox(width: 6),
                              Flexible(
                                child: AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 200),
                                  style: TextStyle(
                                    fontSize: height == 54 ? 13 : 12,
                                    fontFamily: 'Linotte',
                                    fontWeight: selected
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                    color: selected
                                        ? colors.onPrimary
                                        : colors.onSurfaceVariant,
                                  ),
                                  child: AnymeXText(t.label,
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ]),
        ),
      ),
    );
  });
}

class DownloadScreen extends StatefulWidget {
  const DownloadScreen({
    super.key,
    this.isTabScreen = false,
    this.initialTab = 0,
  });

  final bool isTabScreen;
  final int initialTab;

  @override
  State<DownloadScreen> createState() => _DownloadScreenState();
}

class _DownloadScreenState extends State<DownloadScreen> {
  late int _currentTab;
  int _mediaTypeFilter = 0;
  bool _userPickedMediaType = false;
  final searchController = Get.put(DownloadSearchController());

  bool _isPermissionsGranted = false;
  bool _isCheckingPermissions = true;
  bool _hasDownloadDir = false;
  Worker? _downloadPathWorker;

  Settings get _settings => Get.find<Settings>();

  @override
  void initState() {
    super.initState();
    _currentTab = widget.initialTab.clamp(0, 2);
    _checkPermissions();
    _downloadPathWorker = ever<String>(_settings.downloadPath, (_) {
      if (mounted) _checkPermissions();
    });
  }

  @override
  void dispose() {
    _downloadPathWorker?.dispose();
    super.dispose();
  }

  Future<void> _checkPermissions() async {
    if (mounted) setState(() => _isCheckingPermissions = true);

    final savedPath = _settings.downloadPath.value;
    final dirAlreadySet =
        savedPath.isNotEmpty && await Directory(savedPath).exists();

    if (!Platform.isAndroid) {
      if (mounted) {
        setState(() {
          _isPermissionsGranted = true;
          _hasDownloadDir = true;
          _isCheckingPermissions = false;
        });
      }
      return;
    }

    bool hasStorage = await Permission.storage.isGranted ||
        await Permission.manageExternalStorage.isGranted ||
        await Permission.videos.isGranted ||
        await Permission.photos.isGranted;

    if (!hasStorage) {
      hasStorage = await Database().requestPermission();
      if (!hasStorage) {
        hasStorage = await Permission.storage.isGranted ||
            await Permission.manageExternalStorage.isGranted ||
            await Permission.videos.isGranted ||
            await Permission.photos.isGranted;
      }
    }

    bool hasNotifications = await Permission.notification.isGranted;
    if (!hasNotifications) {
      hasNotifications = (await Permission.notification.request()).isGranted;
    }

    if (await FlutterForegroundTask.isIgnoringBatteryOptimizations == false) {
      await FlutterForegroundTask.requestIgnoreBatteryOptimization();
    }

    if (mounted) {
      setState(() {
        _isPermissionsGranted = hasStorage && hasNotifications;
        _hasDownloadDir = dirAlreadySet;
        _isCheckingPermissions = false;
      });
    }
  }

  Future<void> _pickDownloadDirectory() async {
    final result = await FilePicker.platform.getDirectoryPath();
    if (result != null && mounted) {
      _settings.saveDownloadPath(result);
      setState(() => _hasDownloadDir = true);
    }
  }

  Widget _buildActiveSummaryAction(ColorScheme theme) {
    return Obx(() {
      final dl = Get.find<DownloadController>();
      final koharu = Get.isRegistered<KoharuController>()
          ? Get.find<KoharuController>()
          : null;
      dl.activeTasks.length;
      dl.activeMangaTasks.length;
      dl.taskSpeedBytesPerSec.length;
      koharu?.transfers.length;
      koharu?.transferSpeedBytesPerSec.length;

      final activeCount =
          dl.activeDownloadingCount + (koharu?.activeTransferCount ?? 0);
      final queuedCount = dl.pendingOrActiveTasks.length +
          dl.pendingOrActiveMangaTasks.length +
          (koharu?.activeTransferCount ?? 0);
      final speed = dl.totalActiveSpeed + (koharu?.totalTransferSpeed ?? 0.0);

      void jumpToActive() {
        if (_isPermissionsGranted) {
          setState(() => _currentTab = 1);
        } else {
          navigate(() => const ActiveDownloads());
        }
      }

      if (activeCount > 0 || queuedCount > 0) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: jumpToActive,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: theme.primaryContainer.opaque(0.4),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.primary.opaque(0.3)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  activeCount > 0 && speed > 0
                      ? HugeIcons.strokeRoundedFlash
                      : HugeIcons.strokeRoundedDownload04,
                  size: 14,
                  color: theme.primary,
                ),
                const SizedBox(width: 5),
                AnymeXText(
                  activeCount > 0
                      ? (speed > 0
                          ? '${DownloadController.formatSpeed(speed)} · $activeCount'
                          : '$activeCount active')
                      : '$queuedCount queued',
                  size: 11.5,
                  variant: TextVariant.bold,
                  color: theme.primary,
                ),
              ],
            ),
          ),
        );
      }

      return Tooltip(
        message: 'Downloads Sidebar',
        child: Container(
          decoration: BoxDecoration(
            color: theme.primaryContainer.opaque(0.3),
            borderRadius: BorderRadius.circular(12),
          ),
          child: IconButton(
            onPressed: () {
              if (Get.isRegistered<DownloadsSidebarController>()) {
                DownloadsSidebarController.to.toggle();
              } else {
                jumpToActive();
              }
            },
            icon: Icon(
              HugeIcons.strokeRoundedDownload04,
              color: theme.primary,
            ),
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.colors;
    final isDesktop = MediaQuery.sizeOf(context).width > 600;
    final statusBarHeight = MediaQuery.paddingOf(context).top;

    return AnymeXScaffold(
      disabled: widget.isTabScreen,
      isTabScreen: widget.isTabScreen,
      body: Column(
        children: [
          if (widget.isTabScreen && isDesktop) ...[
            SizedBox(height: statusBarHeight + 10),
            Header(
              title: context.l10n.downloads,
              subtitle: context.l10n.savedOfflineEpisodesChapters,
              actions: [
                _buildActiveSummaryAction(theme),
                const SizedBox(width: 6),
                HeaderActionButton(
                  icon: Icons.tune_rounded,
                  onTap: () => navigate(() => const SettingsDownloads()),
                ),
              ],
            ),
          ] else
            NestedHeader(
              title: context.l10n.downloads,
              disablePrefix: widget.isTabScreen,
              action: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildActiveSummaryAction(theme),
                  if (widget.isTabScreen) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: 'Download Settings',
                      onPressed: () =>
                          navigate(() => const SettingsDownloads()),
                      icon: Icon(
                        Icons.tune_rounded,
                        color: theme.primary,
                        size: 20,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          if (_isCheckingPermissions)
            const Expanded(
              child: Center(child: CircularProgressIndicator()),
            )
          else if (!_isPermissionsGranted)
            Expanded(child: _buildPermissionRoadblock(theme))
          else ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Obx(() {
                final dl = Get.find<DownloadController>();
                final koharu = Get.isRegistered<KoharuController>()
                    ? Get.find<KoharuController>()
                    : null;
                final pendingCount = dl.pendingOrActiveTasks.length +
                    dl.pendingOrActiveMangaTasks.length +
                    (koharu?.activeTransferCount ?? 0);
                final activeLabel = pendingCount > 0
                    ? '${context.l10n.downloadsActive} ($pendingCount)'
                    : context.l10n.downloadsActive;
                return _buildDynamicTabBar(
                  colors: theme,
                  tabs: [
                    (
                      label: context.l10n.downloadedMedia,
                      icon: HugeIcons.strokeRoundedFolderLibrary,
                      type: 0
                    ),
                    (
                      label: activeLabel,
                      icon: pendingCount > 0
                          ? HugeIcons.strokeRoundedFlash
                          : HugeIcons.strokeRoundedDownload04,
                      type: 1
                    ),
                    (
                      label: context.l10n.newDownload,
                      icon: HugeIcons.strokeRoundedAdd01,
                      type: 2
                    ),
                  ],
                  currentTab: _currentTab,
                  onChanged: (v) => setState(() => _currentTab = v),
                );
              }),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: IndexedStack(
                index: _currentTab,
                children: [
                  _hasDownloadDir
                      ? _buildMyDownloadsTab(context)
                      : _buildDirectoryPickerGate(theme),
                  const ActiveDownloads(embedded: true),
                  _hasDownloadDir
                      ? _buildNewDownloadTab(context)
                      : _buildDirectoryPickerGate(theme),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDirectoryPickerGate(ColorScheme theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(HugeIcons.strokeRoundedFolder01,
                size: 64, color: theme.primary),
            const SizedBox(height: 24),
            AnymeXText(
              context.l10n.chooseDownloadFolder,
              variant: TextVariant.bold,
              size: 20,
            ),
            const SizedBox(height: 12),
            AnymeXText(
              context.l10n.selectAFolderWhereAnymexWill,
              textAlign: TextAlign.center,
              color: theme.onSurface.opaque(0.7),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primary,
                  foregroundColor: theme.onPrimary,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: _pickDownloadDirectory,
                icon: const Icon(Icons.folder_open_rounded),
                label: AnymeXText(
                  context.l10n.selectFolder,
                  variant: TextVariant.semiBold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionRoadblock(ColorScheme theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(HugeIcons.strokeRoundedSecurityLock,
                size: 64, color: theme.primary),
            const SizedBox(height: 24),
            AnymeXText(
              context.l10n.permissionsRequired,
              variant: TextVariant.bold,
              size: 20,
            ),
            const SizedBox(height: 12),
            AnymeXText(
              context.l10n.manageDeviceStorageAndNotificationsTo,
              textAlign: TextAlign.center,
              color: theme.onSurface.opaque(0.7),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: theme.primary,
                  foregroundColor: theme.onPrimary,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _checkPermissions,
                child: AnymeXText(context.l10n.grantPermissions,
                    variant: TextVariant.semiBold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMyDownloadsTab(BuildContext context) {
    final theme = context.colors;
    final controller = Get.find<DownloadController>();
    return Obx(() {
      final allMedia = controller.downloadedMedia;
      final animeList = allMedia.where((m) => m.mediaType == 'Anime').toList();
      final mangaList = allMedia.where((m) => m.mediaType == 'Manga').toList();
      final effectiveFilter = (!_userPickedMediaType &&
              _mediaTypeFilter == 0 &&
              animeList.isEmpty &&
              mangaList.isNotEmpty)
          ? 1
          : _mediaTypeFilter;
      final media = effectiveFilter == 0 ? animeList : mangaList;

      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _buildDynamicTabBar(
              colors: theme,
              height: 46,
              tabs: [
                (label: context.l10n.anime, icon: Icons.movie_creation_outlined, type: 0),
                (label: context.l10n.manga, icon: Icons.menu_book_outlined, type: 1),
              ],
              currentTab: effectiveFilter,
              onChanged: (v) => setState(() {
                _mediaTypeFilter = v;
                _userPickedMediaType = true;
              }),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: media.isEmpty
                ? _buildEmptyState(
                    theme: theme,
                    icon: effectiveFilter == 0
                        ? HugeIcons.strokeRoundedFolderLibrary
                        : HugeIcons.strokeRoundedBookOpen01,
                    message: effectiveFilter == 0
                        ? context.l10n.noDownloadedAnime
                        : context.l10n.noDownloadedManga,
                    subtitle: effectiveFilter == 0
                        ? context.l10n.downloadedEpisodesAppearHere
                        : context.l10n.downloadedChaptersAppearHere,
                  )
                : Builder(builder: (ctx) {
                    final screenWidth = MediaQuery.of(ctx).size.width;
                    final crossCount = getResponsiveCrossAxisVal(screenWidth,
                        itemWidth: screenWidth > 600 ? 200 : 150);
                    return GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 80),
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossCount,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10,
                        childAspectRatio: 2 / 3,
                      ),
                      itemCount: media.length,
                      itemBuilder: (context, index) {
                        final item = media[index];
                        return _buildMediaCard(
                          context: context,
                          meta: item,
                          onTap: () => navigate(
                              () => DownloadedMediaView(summary: item)),
                        );
                      },
                    );
                  }),
          ),
        ],
      );
    });
  }

  Future<void> _showDownloadedSeriesActions(
    BuildContext context,
    DownloadedMediaSummary meta, {
    Offset? globalPosition,
  }) async {
    final overlaySize =
        (Overlay.of(context).context.findRenderObject() as RenderBox?)?.size;
    final isManga = meta.mediaType == 'Manga';
    final hasKoharu = isManga &&
        Get.isRegistered<KoharuController>() &&
        KoharuController.to.settings.value.enabled;
    final dir = await resolveDownloadedSeriesPath(meta);
    if (!context.mounted) return;

    Future<void> deleteSeries() async {
      await confirmDeleteDownloadedMedia(context, meta);
    }

    Future<void> openSeriesSheet() async {
      final dl = Get.find<DownloadController>();
      final chapters = isManga
          ? ((await dl.getMangaMeta(meta.extensionName, meta.folderName))
                      ?.chapters ??
                  const [])
              .map((c) {
              final ch = c.chapter;
              ch.localPath = c.imageDir;
              return ch;
            }).toList()
          : const <Chapter>[];
      final media = Media.fromOfflineMedia(
        OfflineMedia(
          mediaId: meta.folderName,
          name: meta.title,
          poster: meta.poster,
        ),
        isManga ? ItemType.manga : ItemType.anime,
      );
      if (!context.mounted) return;
      await showSeriesKoharuAndFinderSheet(
        context: context,
        media: media,
        chapters: chapters,
        seriesLocalPath: dir,
        extensionName: meta.extensionName,
        onDeleteDownload: () {
          unawaited(deleteSeries());
        },
      );
    }

    if (globalPosition != null) {
      if (overlaySize == null) return;
      final hasFinder = canRevealInFileManager && dir != null;
      final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
          Offset.zero & overlaySize,
        ),
        items: [
          if (hasFinder)
            PopupMenuItem<String>(
              value: 'finder',
              child: Row(
                children: [
                  const Icon(Icons.folder_open_rounded, size: 18),
                  const SizedBox(width: 10),
                  Text(revealInFileManagerLabel),
                ],
              ),
            ),
          if (hasKoharu)
            const PopupMenuItem<String>(
              value: 'koharu',
              child: Row(
                children: [
                  Icon(Icons.translate_rounded, size: 18),
                  SizedBox(width: 10),
                  Text('Better Koharu...'),
                ],
              ),
            ),
          if (hasFinder || hasKoharu) const PopupMenuDivider(height: 8),
          PopupMenuItem<String>(
            value: 'delete',
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 10),
                Text(
                  'Delete Download',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ),
          ),
        ],
      );
      if (!context.mounted) return;
      if (selected == 'finder' && dir != null) {
        await revealInFileManager(dir);
      } else if (selected == 'koharu') {
        await openSeriesSheet();
      } else if (selected == 'delete') {
        await deleteSeries();
      }
      return;
    }

    await openSeriesSheet();
  }

  Widget _buildMediaCard({
    required BuildContext context,
    required DownloadedMediaSummary meta,
    required VoidCallback onTap,
  }) {
    final theme = context.colors;
    final isManga = meta.mediaType == 'Manga';
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => _showDownloadedSeriesActions(
        context,
        meta,
        globalPosition: d.globalPosition,
      ),
      onLongPress: () => _showDownloadedSeriesActions(context, meta),
      child: AnymexOnTap(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: theme.surfaceContainer.opaque(0.3),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.outline.opaque(0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(16)),
                    child: meta.poster != null && meta.poster!.isNotEmpty
                        ? AnymeXImage(
                            imageUrl: meta.poster!,
                            width: double.infinity,
                            fit: BoxFit.cover,
                            radius: 0,
                          )
                        : Container(
                            color: theme.primaryContainer.opaque(0.2),
                            child: Center(
                              child: Icon(
                                  isManga
                                      ? HugeIcons.strokeRoundedBook02
                                      : HugeIcons.strokeRoundedPlay,
                                  size: 40,
                                  color: theme.primary.opaque(0.4)),
                            ),
                          ),
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: _buildTrackBadge(meta.folderName),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnymeXText(meta.title,
                      variant: TextVariant.semiBold, size: 13, maxLines: 2),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.extension_rounded,
                          size: 11, color: theme.primary),
                      const SizedBox(width: 4),
                      Expanded(
                        child: AnymeXText(meta.extensionName,
                            size: 11, color: theme.primary, maxLines: 1),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: theme.primary.opaque(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Obx(() {
                      final dl = Get.find<DownloadController>();
                      if (isManga) {
                        final cached = dl.getCachedMangaMeta(
                          meta.extensionName,
                          meta.title,
                          folderName: meta.folderName,
                        );
                        if (cached != null) {
                          return AnymeXText(
                            context.l10n.ch(cached.chapters.length.toString()),
                            size: 11,
                            color: theme.primary,
                            variant: TextVariant.semiBold,
                          );
                        }
                        return FutureBuilder<DownloadedMangaMeta?>(
                          future: dl.ensureMangaMetaLoaded(
                            meta.extensionName,
                            meta.folderName,
                          ),
                          builder: (context, snapshot) {
                            final count = snapshot.data?.chapters.length ?? 0;
                            return AnymeXText(
                              context.l10n.ch(count.toString()),
                              size: 11,
                              color: theme.primary,
                              variant: TextVariant.semiBold,
                            );
                          },
                        );
                      }
                      final cached = dl.getCachedMediaMeta(
                        meta.extensionName,
                        meta.title,
                        folderName: meta.folderName,
                      );
                      if (cached != null) {
                        return AnymeXText(
                          context.l10n.eps(cached.episodes.length.toString()),
                          size: 11,
                          color: theme.primary,
                          variant: TextVariant.semiBold,
                        );
                      }
                      return FutureBuilder<DownloadedMediaMeta?>(
                        future: dl.ensureMediaMetaLoaded(
                          meta.extensionName,
                          meta.folderName,
                        ),
                        builder: (context, snapshot) {
                          final count = snapshot.data?.episodes.length ?? 0;
                          return AnymeXText(
                            context.l10n.eps(count.toString()),
                            size: 11,
                            color: theme.primary,
                            variant: TextVariant.semiBold,
                          );
                        },
                      );
                    }),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildTrackBadge(String folderName) {
    final trackCtrl = Get.find<TrackBindingController>();
    return Obx(() {
      trackCtrl.bindingsVersion.value;
      final bound = trackCtrl.bindingCount(folderName);
      if (bound == 0) return const SizedBox.shrink();

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.55),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white.withOpacity(0.15)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.track_changes_rounded,
                size: 10, color: Colors.white),
            const SizedBox(width: 3),
            AnymeXText(
              '$bound',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildNewDownloadTab(BuildContext context) {
    final controller = Get.find<DownloadSearchController>();
    return Obx(() {
      if (controller.step.value == 1) {
        return _buildEpisodeStep(context, controller);
      }

      final theme = context.colors;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _buildDynamicTabBar(
              colors: theme,
              height: 46,
              tabs: [
                (label: context.l10n.anime, icon: Icons.movie_creation_outlined, type: 0),
                (label: context.l10n.manga, icon: Icons.menu_book_outlined, type: 1),
              ],
              currentTab: controller.mediaType.value,
              onChanged: (v) {
                controller.mediaType.value = v;
                controller.clearSeriesSelection();
                controller.searchResults.clear();
              },
            ),
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: controller.searchController,
                    onSubmitted: controller.search,
                    style: TextStyle(fontSize: 15, color: theme.onSurface),
                    decoration: InputDecoration(
                      hintText: context.l10n.searchAcrossExtensions,
                      hintStyle: TextStyle(
                          color: theme.onSurface.opaque(0.4), fontSize: 14),
                      filled: true,
                      fillColor: theme.surfaceContainer.opaque(0.3),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                      prefixIcon: Icon(Icons.search_rounded,
                          color: theme.primary, size: 20),
                      suffixIcon: controller.isSearching.value
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: AnymeXProgressIndicator()),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (controller.mediaType.value == 1 &&
                    controller.searchResults.isNotEmpty) ...[
                  Tooltip(
                    message: controller.isSeriesSelectMode.value
                        ? 'Cancel multi-series selection'
                        : 'Select multiple series to download in parallel',
                    child: AnymexOnTap(
                      onTap: () {
                        if (controller.isSeriesSelectMode.value) {
                          controller.clearSeriesSelection();
                        } else {
                          controller.isSeriesSelectMode.value = true;
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: controller.isSeriesSelectMode.value
                              ? theme.primary.opaque(0.2)
                              : theme.surfaceContainer.opaque(0.3),
                          borderRadius: BorderRadius.circular(14),
                          border: controller.isSeriesSelectMode.value
                              ? Border.all(color: theme.primary.opaque(0.5))
                              : null,
                        ),
                        child: Icon(
                          controller.isSeriesSelectMode.value
                              ? Icons.close_rounded
                              : Icons.checklist_rounded,
                          color: theme.primary,
                          size: 20,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                AnymexOnTap(
                  onTap: () => _showExtensionSelector(context, controller),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.surfaceContainer.opaque(0.3),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Icon(HugeIcons.strokeRoundedFilter,
                            color: theme.primary, size: 20),
                        if (controller.disabledSourceIds.isNotEmpty)
                          Positioned(
                            right: -2,
                            top: -2,
                            child: Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: theme.error,
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: theme.surface, width: 1.5),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _buildSearchResults(context, controller),
          ),
          if (controller.mediaType.value == 1 &&
              controller.selectedSeries.isNotEmpty)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: AnymexOnTap(
                  onTap: controller.isQueueingSeriesBatch.value
                      ? null
                      : () => _startParallelSeriesDownload(context, controller),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: theme.primary,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (controller.isQueueingSeriesBatch.value)
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: theme.onPrimary,
                            ),
                          )
                        else
                          Icon(HugeIcons.strokeRoundedFlash,
                              size: 18, color: theme.onPrimary),
                        const SizedBox(width: 8),
                        AnymeXText(
                          controller.isQueueingSeriesBatch.value
                              ? 'Queueing ${controller.selectedSeries.length} series...'
                              : 'Download ${controller.selectedSeries.length} Series in Parallel',
                          size: 14.5,
                          variant: TextVariant.bold,
                          color: theme.onPrimary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    });
  }

  Widget _buildEmptyState({
    required ColorScheme theme,
    required IconData icon,
    required String message,
    required String subtitle,
  }) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 64, color: theme.onSurface.opaque(0.1)),
          const SizedBox(height: 16),
          AnymeXText(
            message,
            size: 16,
            variant: TextVariant.semiBold,
            color: theme.onSurface.opaque(0.5),
          ),
          const SizedBox(height: 4),
          AnymeXText(
            subtitle,
            size: 13,
            color: theme.onSurface.opaque(0.3),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchResults(
      BuildContext context, DownloadSearchController controller) {
    final theme = context.colors;
    final sources = controller.searchingSources;

    if (sources.isEmpty) {
      if (controller.isSearching.value) {
        return const Center(child: AnymeXProgressIndicator());
      }
      return _buildEmptyState(
        theme: theme,
        icon: Icons.search_off_rounded,
        message: context.l10n.searchForAnime,
        subtitle: context.l10n.resultsWillAppearGroupedByExtension,
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 80),
      itemCount: sources.length,
      itemBuilder: (context, index) {
        final source = sources[index];
        final medias = controller.searchResults[source] ?? [];
        final isLoading = controller.loadingSources.contains(source);
        final langStr = (source.lang ?? '').isNotEmpty
            ? completeLanguageName(source.lang!)
            : '';
        final sourceDisplayName = langStr.isNotEmpty
            ? "${source.name ?? 'Unknown'} ($langStr)"
            : (source.name ?? 'Unknown');

        if (isLoading && medias.isEmpty) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Icon(Icons.extension_rounded, size: 16, color: theme.primary),
                const SizedBox(width: 8),
                AnymeXText(sourceDisplayName,
                    variant: TextVariant.bold, size: 15),
                const SizedBox(width: 12),
                const SizedBox(
                    width: 14, height: 14, child: AnymeXProgressIndicator()),
              ],
            ),
          );
        }

        if (medias.isEmpty && !isLoading) {
          return const SizedBox.shrink();
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.extension_rounded, size: 16, color: theme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                      child: AnymeXText(
                    sourceDisplayName,
                    variant: TextVariant.bold,
                  )),
                  if (isLoading)
                    const SizedBox(
                        width: 14,
                        height: 14,
                        child: AnymeXProgressIndicator()),
                ],
              ),
            ),
            SizedBox(
              height: 180,
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                scrollDirection: Axis.horizontal,
                itemCount: medias.length,
                itemBuilder: (context, mIndex) {
                  final media = medias[mIndex];
                  return Obx(() {
                    final isMangaMode = controller.mediaType.value == 1;
                    final selectMode = controller.isSeriesSelectMode.value;
                    final isSelected = isMangaMode &&
                        controller.isSeriesSelected(media, source);
                    return GestureDetector(
                      onLongPress: isMangaMode
                          ? () =>
                              controller.toggleSeriesSelection(media, source)
                          : null,
                      child: AnymexOnTap(
                        onTap: () {
                          if (isMangaMode && selectMode) {
                            controller.toggleSeriesSelection(media, source);
                          } else {
                            controller.fetchDetail(media, source);
                          }
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 150),
                          width: 120,
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? theme.primaryContainer.opaque(0.35)
                                : theme.surfaceContainer.opaque(0.3),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isSelected
                                  ? theme.primary
                                  : theme.outline.opaque(0.15),
                              width: isSelected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    ClipRRect(
                                      borderRadius: const BorderRadius.vertical(
                                          top: Radius.circular(11)),
                                      child: AnymeXImage(
                                        imageUrl: media.cover ?? '',
                                        width: double.infinity,
                                        fit: BoxFit.cover,
                                        radius: 0,
                                      ),
                                    ),
                                    if (isMangaMode && selectMode)
                                      Positioned(
                                        top: 6,
                                        right: 6,
                                        child: Container(
                                          width: 22,
                                          height: 22,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: isSelected
                                                ? theme.primary
                                                : Colors.black
                                                    .withOpacity(0.55),
                                            border: Border.all(
                                              color: Colors.white,
                                              width: 1.5,
                                            ),
                                          ),
                                          child: isSelected
                                              ? Icon(Icons.check_rounded,
                                                  size: 14,
                                                  color: theme.onPrimary)
                                              : null,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8.0),
                                child: AnymeXText(media.title ?? 'Unknown',
                                    variant: TextVariant.semiBold,
                                    size: 12,
                                    maxLines: 2),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  });
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _startParallelSeriesDownload(
    BuildContext context,
    DownloadSearchController controller,
  ) async {
    if (!await DownloadPermissionDialog.checkAndPrompt(context)) {
      return;
    }
    final items = controller.selectedSeries.values.toList();
    if (items.isEmpty) return;

    controller.isQueueingSeriesBatch.value = true;
    try {
      final dl = Get.find<DownloadController>();
      final result = await dl.enqueueMangaSeriesBatch(items: items);
      controller.clearSeriesSelection();
      if (result.queuedChapters > 0) {
        final failedSuffix = result.failedSeries > 0
            ? ' (${result.failedSeries} failed)'
            : '';
        snackBar(
          'Queued ${result.queuedChapters} chapters across ${result.queuedSeries} series in parallel$failedSuffix',
        );
      } else {
        snackBar('No new chapters to download for selected series');
      }
    } finally {
      controller.isQueueingSeriesBatch.value = false;
    }
  }

  Widget _buildEpisodeStep(
      BuildContext context, DownloadSearchController controller) {
    final theme = context.colors;
    final media = controller.selectedMedia.value;
    final isManga = controller.mediaType.value == 1;

    if (isManga) {
      return _buildChapterStep(context, controller, theme, media);
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              AnymexOnTap(
                onTap: () => controller.resetDetail(),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.surfaceContainerHighest.opaque(0.4),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.arrow_back_ios_new_rounded,
                      size: 16, color: theme.onSurface),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AnymeXText(media?.title ?? 'Details',
                    variant: TextVariant.semiBold, size: 15, maxLines: 1),
              ),
            ],
          ),
        ),
        Expanded(
          child: Obx(() {
            if (controller.isFetchingDetail.value) {
              return const Center(child: AnymeXProgressIndicator());
            }
            if (controller.episodes.isEmpty) {
              return _buildEmptyState(
                theme: theme,
                icon: HugeIcons.strokeRoundedPlay,
                message: context.l10n.noEpisodesFound,
                subtitle: context.l10n.couldNotFetchEpisodesForThis,
              );
            }

            final sortSections = buildEpisodeSortSections(controller.episodes);
            final filteredList = controller.filteredEpisodes;
            final chunkedEpisodes = chunkEpisodes(
              filteredList,
              calculateChunkSize(filteredList),
            );

            final safeChunkIndex = chunkedEpisodes.isEmpty
                ? 0
                : controller.selectedChunkIndex.value
                    .clamp(0, chunkedEpisodes.length - 1);

            final currentBatch = chunkedEpisodes.isNotEmpty
                ? chunkedEpisodes[safeChunkIndex]
                : <Episode>[];

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
              children: [
                if (sortSections.isNotEmpty)
                  ...sortSections.map((section) {
                    final values = controller.episodes
                        .where((episode) {
                          final sortMap = episode.sortMap;
                          return controller.selectedSortValues.entries
                              .every((entry) {
                            if (entry.key == section.key) return true;
                            return sortMap[entry.key]?.trim() == entry.value;
                          });
                        })
                        .map((episode) => episode.sortMap[section.key]?.trim())
                        .whereType<String>()
                        .where((value) => value.isNotEmpty)
                        .toSet()
                        .toList()
                      ..sort(compareEpisodeSortValues);

                    if (values.length <= 1) {
                      return const SizedBox.shrink();
                    }
                    return EpisodeSortKeySelector(
                      title: section.title,
                      labelPrefix: section.labelPrefix != "Type"
                          ? section.labelPrefix
                          : "",
                      sortKeys: values,
                      selectedSortKey:
                          RxnString(controller.selectedSortValues[section.key]),
                      onSortKeySelected: (sortValue) {
                        if (controller.selectedSortValues[section.key] ==
                            sortValue) {
                          return;
                        }
                        controller.selectedSortValues[section.key] = sortValue;
                        controller.initSortGrouping(controller.episodes);
                        controller.selectedChunkIndex.value = 0;
                      },
                    );
                  }),
                if (chunkedEpisodes.isNotEmpty && chunkedEpisodes.length > 2)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AnymeXText(context.l10n.range,
                            variant: TextVariant.bold, size: 14),
                        EpisodeChunkSelector(
                          chunks: chunkedEpisodes,
                          selectedChunkIndex: controller.selectedChunkIndex,
                          onChunkSelected: (index) {
                            controller.selectedChunkIndex.value = index;
                          },
                        ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      Icon(HugeIcons.strokeRoundedPlay,
                          size: 14, color: theme.primary),
                      const SizedBox(width: 6),
                      AnymeXText(
                        context.l10n.episodesCount(filteredList.length),
                        size: 12,
                        color: theme.primary,
                      ),
                      const Spacer(),
                      AnymexOnTap(
                        onTap: () {
                          final allKeys = currentBatch
                              .map((e) => e.link ?? e.number)
                              .toSet();
                          if (allKeys.isNotEmpty &&
                              allKeys.every(
                                  controller.selectedEpisodes.contains)) {
                            controller.selectedEpisodes.removeAll(allKeys);
                          } else {
                            controller.selectedEpisodes.addAll(allKeys);
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                              color: theme.primaryContainer.opaque(0.3),
                              borderRadius: BorderRadius.circular(10)),
                          child: AnymeXText(
                            currentBatch.isNotEmpty &&
                                    currentBatch.every((e) => controller
                                        .selectedEpisodes
                                        .contains(e.link ?? e.number))
                                ? 'Deselect All'
                                : 'Select All',
                            size: 12,
                            color: theme.primary,
                            variant: TextVariant.semiBold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                ...currentBatch.map((ep) {
                  final key = ep.link ?? ep.number;
                  final isSelected = controller.selectedEpisodes.contains(key);
                  final validEntries = ep.sortMap.entries.where((e) =>
                      e.key.trim().isNotEmpty && e.value.trim().isNotEmpty);
                  final sortLabel = validEntries.isNotEmpty
                      ? validEntries
                          .map((e) => '${e.key}: ${e.value}')
                          .join(' · ')
                      : null;

                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: AnymexOnTap(
                      onTap: () {
                        if (isSelected) {
                          controller.selectedEpisodes.remove(key);
                        } else {
                          controller.selectedEpisodes.add(key);
                        }
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.primaryContainer.opaque(0.3)
                              : theme.surfaceContainer.opaque(0.25),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isSelected
                                ? theme.primary.opaque(0.5)
                                : theme.outline.opaque(0.12),
                          ),
                        ),
                        child: Row(
                          children: [
                            if (ep.thumbnail != null &&
                                ep.thumbnail!.isNotEmpty)
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: AnymeXImage(
                                  imageUrl: ep.thumbnail!,
                                  width: 60,
                                  height: 38,
                                  fit: BoxFit.cover,
                                  radius: 8,
                                ),
                              )
                            else
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: theme.primaryContainer.opaque(0.3),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Center(
                                  child: AnymeXText(ep.number,
                                      size: 12,
                                      variant: TextVariant.semiBold,
                                      color: theme.primary),
                                ),
                              ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AnymeXText(
                                    ep.title?.isNotEmpty == true
                                        ? ep.title!
                                        : 'Episode ${ep.number}',
                                    size: 13,
                                    maxLines: 1,
                                    variant: isSelected
                                        ? TextVariant.semiBold
                                        : TextVariant.regular,
                                  ),
                                  if (sortLabel != null)
                                    AnymeXText(sortLabel,
                                        size: 10,
                                        color: theme.primary.opaque(0.7)),
                                ],
                              ),
                            ),
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isSelected
                                      ? theme.primary
                                      : Colors.transparent,
                                  border: Border.all(
                                    color: isSelected
                                        ? theme.primary
                                        : theme.outline.opaque(0.4),
                                    width: 2,
                                  )),
                              child: isSelected
                                  ? Icon(Icons.check_rounded,
                                      size: 14, color: theme.onPrimary)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            );
          }),
        ),
        Obx(() => controller.selectedEpisodes.isEmpty ||
                controller.isFetchingDetail.value
            ? const SizedBox.shrink()
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: AnymexOnTap(
                    onTap: () async {
                      final episodes = controller.selectedEpisodesList;
                      final source = controller.selectedSource.value!;
                      final media = controller.selectedMedia.value;
                      final offlineMedia = OfflineMedia(
                        name: media?.title,
                        poster: media?.cover,
                        cover: media?.cover,
                      );

                      final started = await DownloadServerSelector.show(context,
                          episodes: episodes,
                          source: source,
                          media: offlineMedia,
                          isFromMetadataPage: false);

                      if (started) {
                        controller.selectedEpisodes.clear();
                        controller.resetDetail();
                      }
                    },
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(
                        color: theme.primary,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(HugeIcons.strokeRoundedDownload04,
                              size: 20, color: theme.onPrimary),
                          const SizedBox(width: 8),
                          AnymeXText(
                            context.l10n.downloadEpisodesCount(
                                controller.selectedEpisodes.length),
                            size: 15,
                            variant: TextVariant.semiBold,
                            color: theme.onPrimary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )),
      ],
    );
  }

  Widget _buildChapterStep(BuildContext context,
      DownloadSearchController controller, ColorScheme theme, DMedia? media) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              AnymexOnTap(
                onTap: () => controller.resetDetail(),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.surfaceContainerHighest.opaque(0.4),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.arrow_back_ios_new_rounded,
                      size: 16, color: theme.onSurface),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: AnymeXText(media?.title ?? 'Details',
                    variant: TextVariant.semiBold, size: 15, maxLines: 1),
              ),
            ],
          ),
        ),
        Expanded(
          child: Obx(() {
            if (controller.isFetchingDetail.value) {
              return const Center(child: AnymeXProgressIndicator());
            }
            if (controller.chapters.isEmpty) {
              return _buildEmptyState(
                theme: theme,
                icon: HugeIcons.strokeRoundedBookOpen01,
                message: context.l10n.noChaptersFound2,
                subtitle: context.l10n.couldNotFetchChaptersForThis,
              );
            }

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      Icon(HugeIcons.strokeRoundedBookOpen01,
                          size: 14, color: theme.primary),
                      const SizedBox(width: 6),
                      AnymeXText(
                        context.l10n.chaptersAvailableCount(
                            controller.filteredChapters.length),
                        size: 12,
                        color: theme.primary,
                      ),
                      const Spacer(),
                      AnymexOnTap(
                        onTap: () {
                          if (controller.selectedChapters.length ==
                              controller.filteredChapters.length) {
                            controller.deselectAllChapters();
                          } else {
                            controller.selectAllChapters();
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                              color: theme.primaryContainer.opaque(0.3),
                              borderRadius: BorderRadius.circular(10)),
                          child: AnymeXText(
                            controller.selectedChapters.length ==
                                    controller.filteredChapters.length
                                ? 'Deselect All'
                                : 'Select All',
                            size: 12,
                            color: theme.primary,
                            variant: TextVariant.semiBold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (controller.scanlators.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ScanlatorsRanges(
                      scanlators: controller.scanlators,
                      selectedScanIndex: controller.selectedScanlatorIndex,
                      onScanIndexChanged: () {},
                    ),
                  ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildQuickSelectBtn(context.l10n.next10,
                          () => controller.selectNextChapters(10)),
                      const SizedBox(width: 8),
                      _buildQuickSelectBtn(context.l10n.next20,
                          () => controller.selectNextChapters(20)),
                      const SizedBox(width: 8),
                      _buildQuickSelectBtn(context.l10n.next100,
                          () => controller.selectNextChapters(100)),
                      const SizedBox(width: 8),
                      _buildQuickSelectBtn(context.l10n.customRange,
                          () => _showRangeDialog(controller)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                ...controller.filteredChapters.map((chapter) {
                  final isSelected = controller.isChapterSelected(chapter);
                  final numDisplay = chapter.number != null
                      ? 'Chapter ${chapter.formattedNumber}'
                      : chapter.title ?? 'Chapter';

                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: AnymexOnTap(
                      onTap: () => controller.toggleChapter(chapter),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 12),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.primaryContainer.opaque(0.3)
                              : theme.surfaceContainer.opaque(0.25),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isSelected
                                ? theme.primary.opaque(0.5)
                                : theme.outline.opaque(0.12),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? theme.primary.opaque(0.15)
                                    : theme.primaryContainer.opaque(0.2),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Center(
                                child: Icon(
                                  HugeIcons.strokeRoundedBook02,
                                  size: 18,
                                  color: isSelected
                                      ? theme.primary
                                      : theme.primary.opaque(0.5),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AnymeXText(
                                    numDisplay,
                                    size: 13,
                                    maxLines: 1,
                                    variant: isSelected
                                        ? TextVariant.semiBold
                                        : TextVariant.regular,
                                  ),
                                  if (chapter.title != null &&
                                      chapter.title!.isNotEmpty &&
                                      chapter.title != numDisplay)
                                    AnymeXText(
                                      chapter.title!,
                                      size: 11,
                                      color: theme.onSurface.opaque(0.5),
                                      maxLines: 1,
                                    ),
                                  if (chapter.releaseDate != null &&
                                      chapter.releaseDate!.isNotEmpty)
                                    AnymeXText(
                                      chapter.releaseDate!,
                                      size: 10,
                                      color: theme.primary.opaque(0.6),
                                    ),
                                ],
                              ),
                            ),
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isSelected
                                      ? theme.primary
                                      : Colors.transparent,
                                  border: Border.all(
                                    color: isSelected
                                        ? theme.primary
                                        : theme.outline.opaque(0.4),
                                    width: 2,
                                  )),
                              child: isSelected
                                  ? Icon(Icons.check_rounded,
                                      size: 14, color: theme.onPrimary)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ],
            );
          }),
        ),
        Obx(() => controller.selectedChapters.isEmpty ||
                controller.isFetchingDetail.value
            ? const SizedBox.shrink()
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: AnymexOnTap(
                    onTap: () {
                      final chapters = controller.selectedChaptersList;
                      final source = controller.selectedSource.value!;
                      MangaChapterDownloadConfirm.show(
                        context,
                        chapters: chapters,
                        source: source,
                        media: OfflineMedia(
                          name: media?.title,
                          poster: media?.cover,
                          cover: media?.cover,
                        ),
                        isFromMetadataPage: false,
                      );
                    },
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(
                        color: theme.primary,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(HugeIcons.strokeRoundedDownload04,
                              size: 20, color: theme.onPrimary),
                          const SizedBox(width: 8),
                          AnymeXText(
                            context.l10n.downloadChaptersCount(
                                controller.selectedChapters.length),
                            size: 15,
                            variant: TextVariant.semiBold,
                            color: theme.onPrimary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )),
      ],
    );
  }

  void _showExtensionSelector(
      BuildContext context, DownloadSearchController controller) {
    final theme = context.colors;
    final sourceController = Get.find<SourceController>();
    final rawSources = controller.mediaType.value == 0
        ? sourceController.installedExtensions
        : sourceController.installedMangaExtensions;
    final allSources = rawSources.toList()
      ..sort((a, b) {
        final nameComp = (a.name ?? '')
            .toLowerCase()
            .compareTo((b.name ?? '').toLowerCase());
        if (nameComp != 0) return nameComp;
        return completeLanguageName(a.lang ?? '')
            .toLowerCase()
            .compareTo(completeLanguageName(b.lang ?? '').toLowerCase());
      });
    AnymeXSheet.custom(
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnymeXText(
                    context.l10n.searchExtensions,
                    variant: TextVariant.bold,
                    size: 20,
                  ),
                  AnymeXText(
                    context.l10n.available(allSources.length),
                    size: 13,
                    color: theme.onSurface.opaque(0.6),
                  ),
                ],
              ),
              TextButton(
                onPressed: () {
                  if (controller.disabledSourceIds.isEmpty) {
                    controller.disabledSourceIds
                        .addAll(allSources.map((s) => s.id ?? ''));
                  } else {
                    controller.disabledSourceIds.clear();
                  }
                },
                child: Obx(() => AnymeXText(
                      controller.disabledSourceIds.isEmpty
                          ? context.l10n.disableAll
                          : context.l10n.enableAll,
                      color: theme.primary,
                      variant: TextVariant.semiBold,
                    )),
              ),
            ],
          ),
          const SizedBox(height: 20),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.6,
            ),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: allSources.length,
              itemBuilder: (context, index) {
                final source = allSources[index];
                final sourceId = source.id ?? '';
                final langName = (source.lang ?? '').isNotEmpty
                    ? completeLanguageName(source.lang!)
                    : '';
                return Obx(() {
                  final isEnabled =
                      !controller.disabledSourceIds.contains(sourceId);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: isEnabled
                          ? theme.primaryContainer.opaque(0.15)
                          : theme.surfaceContainer.opaque(0.3),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isEnabled
                            ? theme.primary.opaque(0.3)
                            : theme.outline.opaque(0.1),
                      ),
                    ),
                    child: ListTile(
                      onTap: () => controller.toggleSource(sourceId),
                      leading: Icon(
                        Icons.extension_rounded,
                        color: isEnabled
                            ? theme.primary
                            : theme.onSurface.opaque(0.4),
                      ),
                      title: Row(
                        children: [
                          Expanded(
                            child: AnymeXText(
                              source.name ?? 'Unknown',
                              variant: TextVariant.semiBold,
                              color: isEnabled
                                  ? theme.onSurface
                                  : theme.onSurface.opaque(0.5),
                            ),
                          ),
                          if (langName.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2.5),
                              decoration: BoxDecoration(
                                color: isEnabled
                                    ? theme.primary.opaque(0.15)
                                    : theme.surfaceContainerHighest.opaque(0.3),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: AnymeXText(
                                langName,
                                size: 11,
                                variant: TextVariant.semiBold,
                                color: isEnabled
                                    ? theme.primary
                                    : theme.onSurface.opaque(0.5),
                              ),
                            ),
                          ],
                        ],
                      ),
                      trailing: Switch(
                        value: isEnabled,
                        activeColor: theme.primary,
                        onChanged: (_) => controller.toggleSource(sourceId),
                      ),
                    ),
                  );
                });
              },
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(context),
              style: ElevatedButton.styleFrom(
                backgroundColor: theme.primary,
                foregroundColor: theme.onPrimary,
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
              ),
              child: AnymeXText(
                context.l10n.done2,
                variant: TextVariant.bold,
              ),
            ),
          ),
        ],
      ),
      context,
      showDragHandle: true,
    );
  }

  Widget _buildQuickSelectBtn(String label, VoidCallback onTap) {
    final theme = context.colors;
    return AnymexOnTap(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: theme.surfaceContainer,
          borderRadius: BorderRadius.circular(10),
        ),
        child: AnymeXText(
          label,
          size: 12,
          color: theme.onSurface,
          variant: TextVariant.semiBold,
        ),
      ),
    );
  }

  void _showRangeDialog(DownloadSearchController controller) {
    double start = 1;
    double end = 10;

    AnymeXDialog(
      title: context.l10n.selectRange,
      contentWidget: Obx(() => Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _buildSelectionTypeBtn(
                      label: context.l10n.chapterNumber,
                      isSelected: !controller.selectByIndex.value,
                      onTap: () => controller.selectByIndex.value = false,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildSelectionTypeBtn(
                      label: context.l10n.byIndex,
                      isSelected: controller.selectByIndex.value,
                      onTap: () => controller.selectByIndex.value = true,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              _buildRoundedInput(
                label: controller.selectByIndex.value
                    ? context.l10n.startIndex
                    : 'Start Chapter',
                onChanged: (val) {
                  start = double.tryParse(val) ?? start;
                },
              ),
              const SizedBox(height: 12),
              _buildRoundedInput(
                label: controller.selectByIndex.value
                    ? context.l10n.endIndex
                    : 'End Chapter',
                onChanged: (val) {
                  end = double.tryParse(val) ?? end;
                },
              ),
            ],
          )),
      onConfirm: () {
        if (controller.selectByIndex.value) {
          controller.selectChapterByIndexRange(start.toInt(), end.toInt());
        } else {
          controller.selectChapterRange(start, end);
        }
      },
    ).show(context);
  }

  Widget _buildSelectionTypeBtn({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final theme = context.colors;
    return AnymexOnTap(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? theme.primary : theme.surfaceContainer,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: AnymeXText(
            label,
            size: 12,
            color: isSelected ? theme.onPrimary : theme.onSurface,
            variant: isSelected ? TextVariant.semiBold : TextVariant.regular,
          ),
        ),
      ),
    );
  }

  Widget _buildRoundedInput({
    required String label,
    required ValueChanged<String> onChanged,
  }) {
    final theme = context.colors;

    return TextField(
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        labelStyle: TextStyle(
          color: theme.onSurface.opaque(0.5),
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        filled: true,
        fillColor: theme.surfaceVariant.opaque(0.4),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: theme.outline.opaque(0.3),
            width: 1,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: theme.primary,
            width: 1.5,
          ),
        ),
      ),
      style: TextStyle(
        color: theme.onSurface,
        fontSize: 15,
        fontWeight: FontWeight.w500,
      ),
      onChanged: onChanged,
    );
  }
}
