import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/controllers/offline/offline_storage_controller.dart';
import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex/controllers/settings/methods.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/manga/reading_page.dart';
import 'package:anymex/screens/novel/reader/novel_reader.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/animation/widget_animations.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_button.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_progress.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/nested_screens/active_downloads/active_downloads.dart';
import 'package:anymex/screens/downloads/widgets/download_permission_dialog.dart';
import 'package:anymex/screens/downloads/widgets/manga_chapter_download_confirm.dart';
import 'package:anymex/utils/media_downloader.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex/widgets/helper/tv_wrapper.dart';
import 'package:anymex/controllers/track/track_binding_controller.dart';
import 'package:anymex/screens/manga/widgets/track_dialog.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_bottomsheet.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_tile_builder.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_popup_menu.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';

typedef _BatchOption = ({
  String title,
  String subtitle,
  IconData icon,
  bool enabled,
  VoidCallback onTap,
});

class _ChapterTileData {
  final double progressValue;
  final int progressPercentage;
  final bool isRead;
  final bool isSelected;

  const _ChapterTileData({
    required this.progressValue,
    required this.progressPercentage,
    required this.isRead,
    required this.isSelected,
  });
}

_ChapterTileData _computeTileData({
  required Chapter chapter,
  required List<Chapter> allChapters,
  required OfflineMedia? savedMedia,
  required int onlineProgress,
  required bool isLoggedInOnline,
}) {
  final readChaptersList = savedMedia?.readChapters ?? <Chapter>[];
  Chapter? savedChap;
  if (chapter.link != null && chapter.link!.isNotEmpty) {
    savedChap =
        readChaptersList.firstWhereOrNull((c) => c.link == chapter.link);
  }
  savedChap ??=
      readChaptersList.firstWhereOrNull((c) => c.number == chapter.number) ??
          chapter;

  final totalPages = savedChap.totalPages ?? 0;
  final currentPage = savedChap.pageNumber ?? 0;
  final progressValue =
      totalPages > 0 ? (currentPage / totalPages).clamp(0.0, 1.0) : 0.0;
  final progressPercentage = (progressValue * 100).toInt();

  final savedPage = savedChap.pageNumber;
  final savedTotal = savedChap.totalPages;
  final isPageComplete = savedPage != null &&
      savedTotal != null &&
      savedTotal > 0 &&
      (savedPage >= savedTotal ||
          savedPage >= savedTotal - 1 ||
          (savedPage / savedTotal) >= 0.95);

  final isReadInHistory = readChaptersList.any((c) =>
      (c.link != null && c.link!.isNotEmpty && c.link == chapter.link) ||
      (c.number != null && c.number == chapter.number));

  final bool isRead;
  if (isLoggedInOnline) {
    isRead = (chapter.number != null && chapter.number! <= onlineProgress) ||
        isPageComplete ||
        isReadInHistory;
  } else {
    isRead = isPageComplete || isReadInHistory;
  }

  final lastRead = savedMedia?.currentChapter;
  Chapter? continueChapter;
  if (lastRead != null) {
    if (lastRead.link != null && lastRead.link!.isNotEmpty) {
      continueChapter =
          allChapters.firstWhereOrNull((c) => c.link == lastRead.link);
    }
    continueChapter ??=
        allChapters.firstWhereOrNull((c) => c.number == lastRead.number);
  }
  continueChapter ??= allChapters.isNotEmpty ? allChapters.first : null;

  final isSelected = (continueChapter != null &&
          chapter.link != null &&
          chapter.link!.isNotEmpty &&
          continueChapter.link != null &&
          continueChapter.link!.isNotEmpty)
      ? chapter.link == continueChapter.link
      : (chapter.number == continueChapter?.number &&
          chapter.scanlator == continueChapter?.scanlator);

  return _ChapterTileData(
    progressValue: progressValue,
    progressPercentage: progressPercentage,
    isRead: isRead,
    isSelected: isSelected,
  );
}

class ChapterListBuilder extends StatefulWidget {
  final List<Chapter> chapterList;
  final Media? anilistData;
  final RxInt? selectedScanlatorIndex;
  final VoidCallback? onSettingsTap;

  const ChapterListBuilder({
    super.key,
    required this.chapterList,
    required this.anilistData,
    this.selectedScanlatorIndex,
    this.onSettingsTap,
  });

  @override
  State<ChapterListBuilder> createState() => _ChapterListBuilderState();
}

class _ChapterListBuilderState extends State<ChapterListBuilder>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  final RxInt selectedChunkIndex = 0.obs;
  final RxInt selectedViewTab = 0.obs;
  late final RxInt selectedScanlatorIndex;
  final _offlineStorage = Get.find<OfflineStorageController>();
  final _auth = Get.find<ServiceHandler>();
  final _sourceController = Get.find<SourceController>();
  late final DownloadController _downloadController;

  OfflineMedia? _savedMedia;
  int _onlineProgress = 0;
  bool _isLoggedInOnline = false;
  VoidCallback? _offlineStorageListener;
  Worker? _scanlatorWorker;

  List<String> _cachedScanlatorsList = const [];
  List<Chapter> _cachedFilteredChapters = const [];
  List<List<Chapter>> _cachedChunks = const [];
  int _cachedScanIndex = -1;

  @override
  void initState() {
    super.initState();
    selectedScanlatorIndex = widget.selectedScanlatorIndex ?? 0.obs;
    _downloadController = Get.isRegistered<DownloadController>()
        ? Get.find<DownloadController>()
        : Get.put(DownloadController());
    final mediaTitle = widget.anilistData?.title ?? '';
    final mediaId = widget.anilistData?.id ?? '';
    final isNovel = widget.anilistData?.mediaType == ItemType.novel;
    final extName = (isNovel
            ? _sourceController.activeNovelSource.value?.name
            : _sourceController.activeMangaSource.value?.name) ??
        '';
    if (mediaTitle.isNotEmpty) {
      _downloadController.ensureMangaMetaLoaded(
        extName.isNotEmpty ? extName : 'AnymeX',
        mediaTitle,
        mediaId: mediaId.isNotEmpty ? mediaId : null,
      );
    }
    _resolveComputedState();
    _scanlatorWorker = ever(selectedScanlatorIndex, (_) {
      _recomputeFilteredAndChunks();
      if (mounted) setState(() {});
    });
    _offlineStorageListener = () {
      _resolveComputedState();
      if (mounted) setState(() {});
    };
    _offlineStorage.addListener(_offlineStorageListener!);
  }

  @override
  void dispose() {
    _scanlatorWorker?.dispose();
    if (_offlineStorageListener != null) {
      _offlineStorage.removeListener(_offlineStorageListener!);
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(ChapterListBuilder old) {
    super.didUpdateWidget(old);
    if (old.chapterList != widget.chapterList ||
        old.anilistData != widget.anilistData) {
      final mediaTitle = widget.anilistData?.title ?? '';
      if (mediaTitle.isNotEmpty &&
          (old.anilistData?.title != widget.anilistData?.title ||
              old.anilistData?.id != widget.anilistData?.id)) {
        final isNovel = widget.anilistData?.mediaType == ItemType.novel;
        final extName = (isNovel
                ? _sourceController.activeNovelSource.value?.name
                : _sourceController.activeMangaSource.value?.name) ??
            '';
        _downloadController.ensureMangaMetaLoaded(
          extName.isNotEmpty ? extName : 'AnymeX',
          mediaTitle,
          mediaId: widget.anilistData?.id,
        );
      }
      _resolveComputedState();
    }
  }

  void _resolveComputedState() {
    final id = widget.anilistData?.id ?? '';
    _savedMedia =
        _offlineStorage.getMangaById(id) ?? _offlineStorage.getNovelById(id);

    _isLoggedInOnline = _auth.isLoggedIn.value &&
        _auth.serviceType.value != ServicesType.extensions;

    if (_isLoggedInOnline && widget.anilistData != null) {
      final item = _auth.onlineService.mangaList
          .firstWhereOrNull((e) => e.id == widget.anilistData!.id);
      _onlineProgress = double.tryParse(item?.episodeCount ?? '')?.toInt() ?? 0;
    } else {
      _onlineProgress = 0;
    }

    final Set<String> scanlatorsSet = {};
    for (final ch in widget.chapterList) {
      if (ch.scanlator?.isNotEmpty == true) {
        scanlatorsSet.add(ch.scanlator!);
      }
    }
    _cachedScanlatorsList = scanlatorsSet.toList();
    _recomputeFilteredAndChunks();
  }

  void _recomputeFilteredAndChunks() {
    final scanIndex = selectedScanlatorIndex.value;
    _cachedScanIndex = scanIndex;
    _cachedFilteredChapters = (scanIndex == 0 ||
            _cachedScanlatorsList.isEmpty ||
            scanIndex - 1 >= _cachedScanlatorsList.length)
        ? widget.chapterList
        : widget.chapterList
            .where((c) => c.scanlator == _cachedScanlatorsList[scanIndex - 1])
            .toList();

    final chunkSize = calculateChapterChunkSize(_cachedFilteredChapters);
    _cachedChunks = chunkChapter(_cachedFilteredChapters, chunkSize);
  }

  void _onTap(Chapter chapter) async {
    final isNovel = widget.anilistData?.mediaType == ItemType.novel;
    final isLocal =
        LocalLibraryPaths.isLocalMediaId(widget.anilistData?.id) ||
            chapter.sourceName == 'local';
    final activeSource = isNovel
        ? _sourceController.activeNovelSource.value
        : _sourceController.activeMangaSource.value;

    if (widget.anilistData == null) return;
    if (!isLocal && activeSource == null) return;

    if (isNovel) {
      await navigate(() => NovelReader(
            chapter: chapter,
            media: widget.anilistData!,
            chapters: widget.chapterList,
            source: activeSource,
          ));
      _resolveComputedState();
      if (mounted) setState(() {});
    } else {
      final mediaData = widget.anilistData!;
      final shouldTrackValue = await TrackBindingController.resolveShouldTrack(
        media: mediaData,
        context: context,
        askDialog: (ctx, id) => showTrackingDialog(ctx, dbId: id),
      );

      final filteredChapters = _cachedFilteredChapters.isNotEmpty
          ? _cachedFilteredChapters
          : widget.chapterList;

      await navigate(() => ReadingPage(
            anilistData: mediaData,
            chapterList: filteredChapters,
            currentChapter: chapter,
            shouldTrack: shouldTrackValue ?? false,
          ));
      _resolveComputedState();
      if (mounted) setState(() {});
    }
  }

  Widget _buildDropdownPill({
    required BuildContext context,
    required String label,
  }) {
    final colors = context.colors;
    final containerBg = Color.lerp(
            colors.surfaceContainerHighest, colors.primaryContainer, 0.1)!
        .opaque(0.3, iReallyMeanIt: true);
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: containerBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: colors.outline.opaque(0.12, iReallyMeanIt: true),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnymeXText(
            label,
            size: 12.5,
            variant: TextVariant.semiBold,
            color: colors.onSurface,
          ),
          const SizedBox(width: 5),
          Icon(
            Icons.keyboard_arrow_down_rounded,
            size: 16,
            color: colors.onSurface.opaque(0.7, iReallyMeanIt: true),
          ),
        ],
      ),
    );
  }

  Widget _buildSegmentedTabs({
    required BuildContext context,
    required int onlineCount,
    required int downloadedCount,
    required bool isDownloadedTab,
  }) {
    final colors = context.colors;
    final containerBg = Color.lerp(
            colors.surfaceContainerHighest, colors.primaryContainer, 0.1)!
        .opaque(0.3, iReallyMeanIt: true);
    final activeTabBg = Color.lerp(
            colors.surfaceContainerHighest, colors.primaryContainer, 0.15)!
        .opaque(0.65, iReallyMeanIt: true);

    return Container(
      height: 38,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: containerBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colors.outline.opaque(0.12, iReallyMeanIt: true),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => selectedViewTab.value = 0,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: !isDownloadedTab ? activeTabBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: AnymeXText(
                  context.l10n.onlineCount(onlineCount),
                  size: 12,
                  variant:
                      !isDownloadedTab ? TextVariant.bold : TextVariant.regular,
                  color: !isDownloadedTab
                      ? colors.onSurface
                      : colors.onSurface.opaque(0.5, iReallyMeanIt: true),
                ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => selectedViewTab.value = 1,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isDownloadedTab ? activeTabBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: AnymeXText(
                  context.l10n.downloadedCount(downloadedCount),
                  size: 12,
                  variant:
                      isDownloadedTab ? TextVariant.bold : TextVariant.regular,
                  color: isDownloadedTab
                      ? colors.onSurface
                      : colors.onSurface.opaque(0.5, iReallyMeanIt: true),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderActionButton({
    required BuildContext context,
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final colors = context.colors;
    final containerBg = Color.lerp(
            colors.surfaceContainerHighest, colors.primaryContainer, 0.1)!
        .opaque(0.3, iReallyMeanIt: true);
    final button = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 38,
          width: 38,
          decoration: BoxDecoration(
            color: containerBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: colors.outline.opaque(0.12, iReallyMeanIt: true),
            ),
          ),
          child: Icon(
            icon,
            size: 18,
            color: colors.onSurface.opaque(0.85, iReallyMeanIt: true),
          ),
        ),
      ),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      return Tooltip(message: tooltip, child: button);
    }
    return button;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.chapterList.isEmpty) {
      return SliverToBoxAdapter(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: AnymeXText(context.l10n.noChaptersFound2),
          ),
        ),
      );
    }

    final scanlatorsList = _cachedScanlatorsList;

    return Obx(() {
      if (_cachedScanIndex != selectedScanlatorIndex.value) {
        _recomputeFilteredAndChunks();
      }
      final isNovel = widget.anilistData?.mediaType == ItemType.novel;
      final extName = (isNovel
              ? _sourceController.activeNovelSource.value?.name
              : _sourceController.activeMangaSource.value?.name) ??
          '';
      final mediaTitle = widget.anilistData?.title ?? '';
      final mediaId = widget.anilistData?.id;
      final downloadedChapters = _downloadController.getDownloadedChapters(
        extName,
        mediaTitle,
        mediaId: mediaId,
      );
      final isDownloadedTab = selectedViewTab.value == 1;
      final sTitle =
          MediaDownloader.sanitizePathSegment(mediaTitle).toLowerCase();
      final seriesActiveTasks = mediaTitle.trim().isEmpty
          ? const <ActiveMangaDownloadTask>[]
          : _downloadController.activeMangaTasks
              .where((t) =>
                  t.mediaTitle.toLowerCase() == sTitle &&
                  (t.status == MangaDownloadStatus.downloading ||
                      t.status == MangaDownloadStatus.fetchingPages ||
                      t.status == MangaDownloadStatus.queued))
              .toList();
      final seriesDownloadingCount = seriesActiveTasks
          .where((t) =>
              t.status == MangaDownloadStatus.downloading ||
              t.status == MangaDownloadStatus.fetchingPages)
          .length;
      final seriesQueuedCount = seriesActiveTasks
          .where((t) => t.status == MangaDownloadStatus.queued)
          .length;
      final seriesInstantSpeed = seriesDownloadingCount > 0
          ? _downloadController.getSeriesSpeed(
              mediaTitle: mediaTitle,
              extensionName: extName.isEmpty ? 'AnymeX' : extName,
              isManga: true,
            )
          : 0.0;

      final filtered = _cachedFilteredChapters;
      final chunks = _cachedChunks;
      final validChunkIndex = selectedChunkIndex.value
          .clamp(0, chunks.isEmpty ? 0 : chunks.length - 1);
      final currentChapters =
          chunks.isNotEmpty ? chunks[validChunkIndex] : filtered;
      final settings = Get.find<Settings>();

      return SliverMainAxisGroup(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _buildSegmentedTabs(
                          context: context,
                          onlineCount: widget.chapterList.length,
                          downloadedCount: downloadedChapters.length,
                          isDownloadedTab: isDownloadedTab,
                        ),
                      ),
                      const SizedBox(width: 8),
                      _buildHeaderActionButton(
                        context: context,
                        icon: Icons.file_download_outlined,
                        tooltip: context.l10n.batchDownload,
                        onTap: () => _showBatchDownloadSheet(
                          context,
                          extName: extName,
                          mediaTitle: mediaTitle,
                          filteredChapters: filtered,
                          currentChunkChapters: currentChapters,
                        ),
                      ),
                      if (canRevealInFileManager &&
                          widget.anilistData != null &&
                          (downloadedChapters.isNotEmpty ||
                              LocalLibraryPaths.isLocalMediaId(
                                  widget.anilistData!.id))) ...[
                        const SizedBox(width: 8),
                        _buildHeaderActionButton(
                          context: context,
                          icon: Icons.folder_open_rounded,
                          tooltip: revealInFileManagerLabel,
                          onTap: () async {
                            final path = await resolveSeriesLocalPath(
                              media: widget.anilistData!,
                              chapters: widget.chapterList,
                              extensionName: extName,
                            );
                            if (path != null) {
                              await revealInFileManager(path);
                            } else {
                              await revealInFileManager('');
                            }
                          },
                        ),
                      ],
                      if (widget.onSettingsTap != null) ...[
                        const SizedBox(width: 8),
                        _buildHeaderActionButton(
                          context: context,
                          icon: Icons.tune_rounded,
                          tooltip: context.l10n.chapterListSettings,
                          onTap: widget.onSettingsTap!,
                        ),
                      ],
                    ],
                  ),
                  if (seriesActiveTasks.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        if (Get.isRegistered<DownloadsSidebarController>()) {
                          DownloadsSidebarController.to.open();
                        } else {
                          navigate(() => const ActiveDownloads());
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: context.colors.primary.opaque(0.12),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: context.colors.primary.opaque(0.28),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(HugeIcons.strokeRoundedFlash,
                                size: 14, color: context.colors.primary),
                            const SizedBox(width: 6),
                            AnymeXText(
                              seriesDownloadingCount > 0
                                  ? DownloadController.formatSpeed(
                                      seriesInstantSpeed)
                                  : 'Queued',
                              size: 12,
                              variant: TextVariant.bold,
                              color: context.colors.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AnymeXText(
                                [
                                  if (seriesDownloadingCount > 0)
                                    '$seriesDownloadingCount parallel',
                                  if (seriesQueuedCount > 0)
                                    '$seriesQueuedCount queued',
                                ].join(' · '),
                                size: 11.5,
                                color: context.colors.onSurface.opaque(0.75),
                                maxLines: 1,
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 16,
                              color: context.colors.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (!isDownloadedTab) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (scanlatorsList.length > 1) ...[
                                  Builder(builder: (context) {
                                    final safeScanIndex = selectedScanlatorIndex
                                        .value
                                        .clamp(0, scanlatorsList.length);
                                    final scanlatorLabel = safeScanIndex == 0
                                        ? context.l10n.all
                                        : scanlatorsList[safeScanIndex - 1];
                                    return AnymeXPopupMenuButton<int>(
                                      title: context.l10n.scanlators,
                                      theme: Theme.of(context),
                                      items: [
                                        AnymeXMenuItem<int>(
                                          title: context.l10n.all,
                                          value: 0,
                                          trailing: safeScanIndex == 0
                                              ? Icon(Icons.check_rounded,
                                                  size: 16,
                                                  color: context.colors.primary)
                                              : null,
                                          color: safeScanIndex == 0
                                              ? context.colors.primary
                                              : null,
                                          onTap: () {
                                            selectedScanlatorIndex.value = 0;
                                            selectedChunkIndex.value = 0;
                                          },
                                        ),
                                        ...List.generate(scanlatorsList.length,
                                            (i) {
                                          final menuIndex = i + 1;
                                          final isSelected =
                                              safeScanIndex == menuIndex;
                                          return AnymeXMenuItem<int>(
                                            title: scanlatorsList[i],
                                            value: menuIndex,
                                            trailing: isSelected
                                                ? Icon(Icons.check_rounded,
                                                    size: 16,
                                                    color:
                                                        context.colors.primary)
                                                : null,
                                            color: isSelected
                                                ? context.colors.primary
                                                : null,
                                            onTap: () {
                                              selectedScanlatorIndex.value =
                                                  menuIndex;
                                              selectedChunkIndex.value = 0;
                                            },
                                          );
                                        }),
                                      ],
                                      child: _buildDropdownPill(
                                        context: context,
                                        label: scanlatorLabel,
                                      ),
                                    );
                                  }),
                                  const SizedBox(width: 8),
                                ],
                                if (chunks.isNotEmpty) ...[
                                  Builder(builder: (context) {
                                    final safeChunkIndex = selectedChunkIndex
                                        .value
                                        .clamp(0, chunks.length - 1);
                                    final chunkLabel = safeChunkIndex == 0
                                        ? 'All'
                                        : context.l10n.chRange(
                                            chunks[safeChunkIndex]
                                                .first
                                                .formattedNumber,
                                            chunks[safeChunkIndex]
                                                .last
                                                .formattedNumber,
                                          );

                                    return AnymeXPopupMenuButton<int>(
                                      title: context.l10n.chapterRange,
                                      theme: Theme.of(context),
                                      items: List.generate(chunks.length,
                                          (index) {
                                        final isSelected =
                                            safeChunkIndex == index;
                                        final label = index == 0
                                            ? context.l10n
                                                .allWithCount('${filtered.length}')
                                            : context.l10n.chRangeWithCount(
                                                chunks[index]
                                                    .first
                                                    .formattedNumber,
                                                chunks[index]
                                                    .last
                                                    .formattedNumber,
                                                '${chunks[index].length}',
                                              );
                                        return AnymeXMenuItem<int>(
                                          title: label,
                                          value: index,
                                          trailing: isSelected
                                              ? Icon(Icons.check_rounded,
                                                  size: 16,
                                                  color: context.colors.primary)
                                              : null,
                                          color: isSelected
                                              ? context.colors.primary
                                              : null,
                                          onTap: () {
                                            selectedChunkIndex.value = index;
                                          },
                                        );
                                      }),
                                      child: _buildDropdownPill(
                                        context: context,
                                        label: chunkLabel,
                                      ),
                                    );
                                  }),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        AnymeXText(
                          context.l10n.chaptersCount(filtered.length),
                          size: 12,
                          variant: TextVariant.regular,
                          color: context.colors.primary
                              .opaque(0.85, iReallyMeanIt: true),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (isDownloadedTab)
            if (downloadedChapters.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_download_outlined,
                          size: 48,
                          color: context.colors.onSurface.opaque(0.4),
                        ),
                        const SizedBox(height: 12),
                        AnymeXText(
                          context.l10n.noDownloadedChaptersFoundForThis,
                          size: 14,
                          variant: TextVariant.semiBold,
                          color: context.colors.onSurface.opaque(0.7),
                        ),
                        const SizedBox(height: 16),
                        AnymeXContainerButton(
                          onTap: () => selectedViewTab.value = 0,
                          radius: 12,
                          color: context.colors.primary,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            child: AnymeXText(
                              context.l10n.switchToOnline,
                              color: context.colors.onPrimary,
                              variant: TextVariant.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (settings.chapterStyle == 'grid')
              SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 80,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  mainAxisExtent: 45,
                ),
                itemCount: downloadedChapters.length,
                itemBuilder: (context, index) {
                  final chMeta = downloadedChapters[index];
                  return _buildTile(
                    context,
                    index,
                    chMeta.chapter,
                    settings,
                    extName: extName,
                    mediaTitle: mediaTitle,
                    explicitLocalPath: chMeta.imageDir,
                    onDeleteDownload: () => _confirmDeleteChapter(
                        context, chMeta, extName, mediaTitle),
                    customOnTap: () =>
                        _playDownloadedChapter(chMeta, downloadedChapters),
                    downloadButton: IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: context.colors.error,
                        size: 14,
                      ),
                      onPressed: () => _confirmDeleteChapter(
                          context, chMeta, extName, mediaTitle),
                    ),
                  );
                },
              )
            else
              SliverList.builder(
                itemCount: downloadedChapters.length,
                itemBuilder: (context, index) {
                  final chMeta = downloadedChapters[index];
                  return _buildTile(
                    context,
                    index,
                    chMeta.chapter,
                    settings,
                    extName: extName,
                    mediaTitle: mediaTitle,
                    explicitLocalPath: chMeta.imageDir,
                    onDeleteDownload: () => _confirmDeleteChapter(
                        context, chMeta, extName, mediaTitle),
                    customOnTap: () =>
                        _playDownloadedChapter(chMeta, downloadedChapters),
                    downloadButton: IconButton(
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        color: context.colors.error,
                        size: 20,
                      ),
                      onPressed: () => _confirmDeleteChapter(
                          context, chMeta, extName, mediaTitle),
                    ),
                  );
                },
              )
          else if (settings.chapterStyle == 'grid')
            SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 80,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                mainAxisExtent: 45,
              ),
              itemCount: currentChapters.length,
              itemBuilder: (context, index) {
                final chapter = currentChapters[index];
                return _buildTile(
                  context,
                  index,
                  chapter,
                  settings,
                  extName: extName,
                  mediaTitle: mediaTitle,
                  onDownloadChapter: () =>
                      _startMangaDownload(context, [chapter], confirm: false),
                  downloadButton: _buildChapterDownloadButton(
                    context,
                    chapter,
                    extName,
                    mediaTitle,
                    isGrid: true,
                  ),
                );
              },
            )
          else
            SliverList.builder(
              itemCount: currentChapters.length,
              itemBuilder: (context, index) {
                final chapter = currentChapters[index];
                return _buildTile(
                  context,
                  index,
                  chapter,
                  settings,
                  extName: extName,
                  mediaTitle: mediaTitle,
                  onDownloadChapter: () =>
                      _startMangaDownload(context, [chapter], confirm: false),
                  downloadButton: _buildChapterDownloadButton(
                    context,
                    chapter,
                    extName,
                    mediaTitle,
                  ),
                );
              },
            ),
        ],
      );
    });
  }

  Widget _buildChapterQuickActions(
    BuildContext context, {
    required Chapter chapter,
    required String extName,
    required String mediaTitle,
    required bool isManga,
    String? explicitLocalPath,
    Widget? downloadButton,
  }) {
    final colors = context.colors;
    final mediaId = widget.anilistData?.id ?? '';
    final activeSource = isManga
        ? _sourceController.activeMangaSource.value
        : _sourceController.activeNovelSource.value;

    final localPath = (explicitLocalPath != null && explicitLocalPath.isNotEmpty)
        ? explicitLocalPath
        : resolveChapterLocalPathSync(
            chapter: chapter,
            extName: extName,
            mediaTitle: mediaTitle,
            mediaId: mediaId,
            downloadController: _downloadController,
          );

    final hasKoharu = isManga &&
        Get.isRegistered<KoharuController>() &&
        KoharuController.to.settings.value.enabled;

    Widget buildCompactActionIcon({
      required IconData icon,
      required String tooltip,
      required VoidCallback onTap,
      bool highlighted = false,
    }) {
      return Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onTap,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: highlighted
                    ? colors.primary.opaque(0.16, iReallyMeanIt: true)
                    : colors.surfaceContainerHighest
                        .opaque(0.3, iReallyMeanIt: true),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: highlighted
                      ? colors.primary.opaque(0.4, iReallyMeanIt: true)
                      : colors.outline.opaque(0.12, iReallyMeanIt: true),
                  width: 0.8,
                ),
              ),
              child: Icon(
                icon,
                color: highlighted
                    ? colors.primary
                    : colors.onSurface.opaque(0.75, iReallyMeanIt: true),
                size: 16,
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canRevealInFileManager && localPath != null) ...[
          buildCompactActionIcon(
            icon: Icons.folder_open_rounded,
            tooltip: revealInFileManagerLabel,
            onTap: () => revealInFileManager(localPath),
          ),
          const SizedBox(width: 4),
        ],
        if (hasKoharu) ...[
          Obx(() {
            final koharu = KoharuController.to;
            // Observe project list and active transfers so state updates live.
            koharu.projects.length;
            koharu.transfers.length;
            final chapForKoharu = localPath != null &&
                    (chapter.localPath == null || chapter.localPath!.isEmpty)
                ? Chapter(
                    number: chapter.number,
                    title: chapter.title,
                    link: chapter.link,
                    localPath: localPath,
                    sourceName: chapter.sourceName,
                    scanlator: chapter.scanlator,
                  )
                : chapter;
            final activeTransfer =
                koharu.activeTransferForChapter(mediaTitle, chapForKoharu);
            if (activeTransfer != null) {
              final pct = activeTransfer.progress != null
                  ? ' (${(activeTransfer.progress! * 100).round().clamp(0, 100)}%)'
                  : '';
              return Tooltip(
                message: 'Sending to Better Koharu$pct · Tap to cancel',
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => koharu.cancelTransfer(activeTransfer.id),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: colors.primary.opaque(0.1, iReallyMeanIt: true),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color:
                              colors.primary.opaque(0.25, iReallyMeanIt: true),
                          width: 0.8,
                        ),
                      ),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              value: activeTransfer.progress != null &&
                                      activeTransfer.progress! > 0
                                  ? activeTransfer.progress
                                  : null,
                              strokeWidth: 2,
                              color: colors.primary,
                            ),
                          ),
                          Icon(
                            Icons.close_rounded,
                            size: 12,
                            color: colors.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }
            final KoharuProjectInfo? matched =
                koharu.matchForChapter(mediaTitle, chapForKoharu);
            final tooltip = matched != null
                ? (matched.translatedPageCount > 0
                    ? 'Read Better Koharu translation: ${matched.name} (${matched.translationPercent}%)'
                    : 'Open in Better Koharu: ${matched.name}')
                : 'Send Chapter to Better Koharu';
            return buildCompactActionIcon(
              icon: Icons.translate_rounded,
              tooltip: tooltip,
              highlighted: matched != null,
              onTap: () {
                if (matched != null) {
                  openMatchedKoharuProjectDirectly(koharu, matched);
                } else {
                  sendChaptersToKoharuDirectly(
                    mangaTitle: mediaTitle,
                    mediaId: mediaId,
                    chapters: [chapForKoharu],
                    remoteSource: activeSource,
                    poster: widget.anilistData?.poster,
                    media: widget.anilistData?.toOfflineMedia(),
                  );
                }
              },
            );
          }),
          const SizedBox(width: 4),
        ],
        if (downloadButton != null) downloadButton,
      ],
    );
  }

  Widget _buildTile(
    BuildContext context,
    int index,
    Chapter chapter,
    Settings settings, {
    required String extName,
    required String mediaTitle,
    String? explicitLocalPath,
    VoidCallback? onDownloadChapter,
    VoidCallback? onDeleteDownload,
    Widget? downloadButton,
    VoidCallback? customOnTap,
  }) {
    final colors = context.colors;
    final isManga = widget.anilistData?.mediaType != ItemType.novel;
    final mediaId = widget.anilistData?.id ?? '';
    final activeSource = isManga
        ? _sourceController.activeMangaSource.value
        : _sourceController.activeNovelSource.value;

    final data = _computeTileData(
      chapter: chapter,
      allChapters: widget.chapterList,
      savedMedia: _savedMedia,
      onlineProgress: _onlineProgress,
      isLoggedInOnline: _isLoggedInOnline,
    );

    final onTap = customOnTap ?? () => _onTap(chapter);
    final isGrid = settings.chapterStyle == 'grid';
    final effectiveTrailing = isGrid
        ? downloadButton
        : _buildChapterQuickActions(
            context,
            chapter: chapter,
            extName: extName,
            mediaTitle: mediaTitle,
            isManga: isManga,
            explicitLocalPath: explicitLocalPath,
            downloadButton: downloadButton,
          );

    Widget tile;
    if (settings.chapterStyle == 'compact') {
      tile = _buildCompactTile(context, chapter, data, colors, onTap,
              downloadButton: effectiveTrailing)
          .animatePop(index: index, slideX: 0.0, slideY: 1.0);
    } else if (isGrid) {
      tile = _buildGridTile(chapter, data, colors, onTap,
              downloadButton: effectiveTrailing)
          .animatePop(index: index, isGrid: true, slideX: 0.0, slideY: 1.0);
    } else if (settings.chapterStyle == 'detailed') {
      tile = _buildDetailedTile(context, chapter, data, colors, onTap,
              downloadButton: effectiveTrailing)
          .animatePop(index: index, slideX: 0.0, slideY: 1.0);
    } else {
      tile = _buildDefaultTile(chapter, data, colors, onTap,
              downloadButton: effectiveTrailing)
          .animatePop(index: index, slideX: 0.0, slideY: 1.0);
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (details) => showChapterContextMenuAt(
        context: context,
        globalPosition: details.globalPosition,
        mangaTitle: mediaTitle,
        mediaId: mediaId,
        chapter: chapter,
        isManga: isManga,
        localPath: explicitLocalPath,
        remoteSource: activeSource,
        poster: widget.anilistData?.poster,
        media: widget.anilistData?.toOfflineMedia(),
        onDownload: onDownloadChapter,
        onDeleteDownload: onDeleteDownload,
      ),
      onLongPress: () => showChapterKoharuAndFinderSheet(
        context: context,
        mangaTitle: mediaTitle,
        mediaId: mediaId,
        chapter: chapter,
        isManga: isManga,
        localPath: explicitLocalPath,
        remoteSource: activeSource,
        poster: widget.anilistData?.poster,
        media: widget.anilistData?.toOfflineMedia(),
        onDownload: onDownloadChapter,
        onDeleteDownload: onDeleteDownload,
      ),
      child: tile,
    );
  }

  Widget _buildCompactTile(
    BuildContext context,
    Chapter chapter,
    _ChapterTileData data,
    ColorScheme colors,
    VoidCallback onTap, {
    Widget? downloadButton,
  }) {
    final chNum = chapter.formattedNumber;
    final chTitle = (chapter.title?.trim().isNotEmpty ?? false)
        ? chapter.title!.trim()
        : 'Chapter $chNum';

    return GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: data.isRead ? 0.5 : 1.0,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: data.isSelected
                ? colors.primaryContainer.opaque(0.4, iReallyMeanIt: true)
                : colors.surfaceContainerHighest
                    .opaque(0.35, iReallyMeanIt: true),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: data.isSelected
                  ? colors.primary.opaque(0.5, iReallyMeanIt: true)
                  : colors.onSurface.opaque(0.08, iReallyMeanIt: true),
            ),
          ),
          child: Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: data.isSelected
                      ? colors.primary
                      : colors.primaryContainer
                          .opaque(0.3, iReallyMeanIt: true),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: AnymeXText(
                  chNum,
                  size: 13,
                  variant: TextVariant.bold,
                  color: data.isSelected ? colors.onPrimary : colors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnymeXText(
                      chTitle,
                      size: 13,
                      variant: TextVariant.semiBold,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (chapter.scanlator?.isNotEmpty == true) ...[
                      const SizedBox(height: 2),
                      AnymeXText(
                        chapter.scanlator!,
                        size: 10,
                        color:
                            colors.onSurface.opaque(0.6, iReallyMeanIt: true),
                      ),
                    ],
                  ],
                ),
              ),
              if (downloadButton != null) ...[
                const SizedBox(width: 4),
                downloadButton,
              ],
              if (data.progressValue > 0 && data.progressValue < 0.95) ...[
                const SizedBox(width: 10),
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    value: data.progressValue,
                    strokeWidth: 2.0,
                    backgroundColor: colors.primary.withOpacity(0.15),
                    color: colors.primary,
                  ),
                ),
              ] else if (data.isRead || data.progressValue >= 0.95) ...[
                const SizedBox(width: 10),
                Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: colors.primary.opaque(0.7, iReallyMeanIt: true),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGridTile(
    Chapter chapter,
    _ChapterTileData data,
    ColorScheme colors,
    VoidCallback onTap, {
    Widget? downloadButton,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Opacity(
        opacity: data.isRead ? 0.5 : 1.0,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: data.isSelected
                ? colors.primary
                : colors.surfaceContainerHighest.opaque(0.4),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: data.isSelected
                  ? colors.primary
                  : colors.onSurface.opaque(0.08),
            ),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnymeXText(
                chapter.formattedNumber,
                variant: TextVariant.bold,
                size: 13,
                color: data.isSelected ? colors.onPrimary : colors.onSurface,
              ),
              if (downloadButton != null)
                Positioned(
                  top: 2,
                  right: 2,
                  child: downloadButton,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailedTile(
    BuildContext context,
    Chapter chapter,
    _ChapterTileData data,
    ColorScheme colors,
    VoidCallback onTap, {
    Widget? downloadButton,
  }) {
    final progressText = data.progressPercentage > 0
        ? ' (${(data.progressValue * 100).toInt()}%)'
        : '';
    final chapterMetaLabel = (chapter.scanlator?.isNotEmpty ?? false)
        ? chapter.scanlator!
        : (chapter.sourceName?.isNotEmpty ?? false)
            ? chapter.sourceName!
            : _sourceController.activeMangaSource.value?.name ?? '';
    final chapterMetaText = [
      if (chapter.releaseDate?.isNotEmpty ?? false) chapter.releaseDate!,
      if (chapterMetaLabel.isNotEmpty) chapterMetaLabel,
    ].join(' • ');

    return AnymexOnTap(
      onTap: onTap,
      child: Opacity(
        opacity: data.isRead ? 0.5 : 1,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: data.isSelected
                ? colors.secondary.withValues(alpha: 0.4)
                : colors.surfaceContainerHighest.opaque(0.4),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: colors.onSurface.opaque(0.08),
            ),
          ),
          child: Row(
            children: [
              if (data.progressPercentage > 0)
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16.multiplyRadius()),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.surfaceContainerHighest,
                        ),
                      ),
                      SizedBox(
                        width: 40,
                        height: 40,
                        child: AnymeXProgressIndicator(
                          value: data.progressValue,
                          strokeWidth: 4,
                          backgroundColor: colors.surfaceContainer,
                        ),
                      ),
                      AnymeXText(
                        '${data.progressPercentage}%',
                        size: 9,
                        variant: TextVariant.bold,
                      ),
                    ],
                  ),
                )
              else
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: BorderRadius.circular(16.multiplyRadius()),
                    boxShadow: [glowingShadow(context)],
                  ),
                  child: AnymeXText(
                    chapter.formattedNumber,
                    variant: TextVariant.bold,
                    color: colors.onPrimary,
                  ),
                ),
              const SizedBox(width: 15),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AnymeXText(
                      '${chapter.title}$progressText',
                      variant: TextVariant.semiBold,
                      size: 13,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 5),
                    AnymeXText(
                      chapterMetaText,
                      size: 11,
                      color: colors.inverseSurface.opaque(0.7),
                      fontStyle: FontStyle.italic,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (downloadButton != null) ...[
                const SizedBox(width: 8),
                downloadButton,
              ],
              const SizedBox(width: 8),
              Container(
                decoration: BoxDecoration(boxShadow: [glowingShadow(context)]),
                child: AnymeXContainerButton(
                  onTap: onTap,
                  radius: 12,
                  width: 90,
                  height: 38,
                  color: colors.primary,
                  child: AnymeXText(
                    context.l10n.read,
                    variant: TextVariant.semiBold,
                    color: colors.onPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDefaultTile(
    Chapter chapter,
    _ChapterTileData data,
    ColorScheme colors,
    VoidCallback onTap, {
    Widget? downloadButton,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: data.isRead
            ? colors.surfaceContainerHighest.opaque(0.2, iReallyMeanIt: true)
            : colors.surfaceContainerHighest.opaque(0.4, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.onSurface.opaque(0.08, iReallyMeanIt: true),
        ),
      ),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: data.progressPercentage > 0
            ? SizedBox(
                width: 32,
                height: 32,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CircularProgressIndicator(
                      value: data.progressValue,
                      strokeWidth: 3,
                      backgroundColor: colors.surfaceContainer,
                      color: colors.primary,
                    ),
                    AnymeXText(
                      '${data.progressPercentage}%',
                      size: 9,
                      variant: TextVariant.bold,
                    ),
                  ],
                ),
              )
            : Icon(
                HugeIcons.strokeRoundedBookOpen01,
                color: data.isRead
                    ? colors.onSurface.opaque(0.4, iReallyMeanIt: true)
                    : colors.primary,
                size: 20,
              ),
        title: AnymeXText(
          context.l10n.chapterNumberTitle(
            chapter.formattedNumber,
            chapter.title?.isNotEmpty == true
                ? chapter.title!
                : "Chapter ${chapter.formattedNumber}",
          ),
          size: 13,
          variant: TextVariant.semiBold,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          color: data.isSelected ? colors.primary : null,
        ),
        subtitle: chapter.scanlator?.isNotEmpty == true
            ? AnymeXText(
                chapter.scanlator!,
                size: 11,
                color: colors.onSurface.opaque(0.5, iReallyMeanIt: true),
              )
            : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (downloadButton != null) ...[
              downloadButton,
              const SizedBox(width: 4),
            ],
            data.isRead
                ? Icon(Icons.check_circle_rounded,
                    color: colors.primary, size: 20)
                : Icon(Icons.circle_outlined,
                    color: colors.onSurface.opaque(0.3, iReallyMeanIt: true),
                    size: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildChapterDownloadButton(
    BuildContext context,
    Chapter chapter,
    String extName,
    String mediaTitle, {
    bool isGrid = false,
  }) {
    if (extName.isEmpty || mediaTitle.isEmpty) {
      return const SizedBox.shrink();
    }
    return Obx(() {
      final state = _downloadController.getChapterState(
        extName,
        mediaTitle,
        chapter.number,
        chapterLink: chapter.link,
        chapterTitle: chapter.title,
        mediaId: widget.anilistData?.id,
      );
      final colors = context.colors;

      if (isGrid) {
        switch (state.status) {
          case DownloadItemStatus.downloaded:
            return Icon(
              Icons.check_circle_rounded,
              color: colors.primary,
              size: 12,
            );
          case DownloadItemStatus.downloading:
            return SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                value: state.progress > 0 ? state.progress : null,
                strokeWidth: 2,
                color: colors.primary,
              ),
            );
          case DownloadItemStatus.queued:
            return Icon(
              Icons.access_time_rounded,
              size: 12,
              color: colors.primary.opaque(0.7),
            );
          case DownloadItemStatus.failed:
            return GestureDetector(
              onTap: () {
                if (state.errorMessage != null &&
                    state.errorMessage!.isNotEmpty) {
                  snackBar(context.l10n.downloadFailed2(state.errorMessage.toString()));
                }
                _startMangaDownload(context, [chapter], confirm: false);
              },
              child: Tooltip(
                message: state.errorMessage != null &&
                        state.errorMessage!.isNotEmpty
                    ? context.l10n
                        .downloadFailedMessageTapRetry(state.errorMessage!)
                    : 'Download failed. Tap to retry.',
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 12,
                  color: colors.error,
                ),
              ),
            );
          case DownloadItemStatus.notDownloaded:
            return GestureDetector(
              onTap: () =>
                  _startMangaDownload(context, [chapter], confirm: false),
              child: Icon(
                Icons.download_for_offline_outlined,
                size: 12,
                color: colors.onSurface.opaque(0.4),
              ),
            );
        }
      }

      switch (state.status) {
        case DownloadItemStatus.downloaded:
          return Tooltip(
            message: context.l10n.downloaded2,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  snackBar(context.l10n.chapterIsDownloaded(chapter.formattedNumber.toString()));
                },
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.primary.opaque(0.15, iReallyMeanIt: true),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.primary.opaque(0.35, iReallyMeanIt: true),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    Icons.check_rounded,
                    color: colors.primary,
                    size: 16,
                  ),
                ),
              ),
            ),
          );
        case DownloadItemStatus.downloading:
          final chapterSpeed = state.taskId != null
              ? _downloadController.getTaskSpeed(state.taskId!)
              : 0.0;
          final speedSuffix = chapterSpeed > 0
              ? ' · ${DownloadController.formatSpeed(chapterSpeed)}'
              : '';
          return Tooltip(
            message:
                '${context.l10n.downloading2(((state.progress * 100).toInt()).toString())}$speedSuffix',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  if (state.taskId != null) {
                    _downloadController.cancelMangaDownload(state.taskId!);
                  }
                },
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.primary.opaque(0.1, iReallyMeanIt: true),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.primary.opaque(0.25, iReallyMeanIt: true),
                      width: 0.8,
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          value: state.progress > 0 ? state.progress : null,
                          strokeWidth: 2,
                          color: colors.primary,
                        ),
                      ),
                      Icon(
                        Icons.pause_rounded,
                        size: 12,
                        color: colors.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        case DownloadItemStatus.queued:
          return Tooltip(
            message: context.l10n.queuedForDownload,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  if (state.taskId != null) {
                    _downloadController.cancelMangaDownload(state.taskId!);
                  }
                },
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest
                        .opaque(0.3, iReallyMeanIt: true),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.outline.opaque(0.12, iReallyMeanIt: true),
                      width: 0.8,
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: colors.primary.opaque(0.6),
                        ),
                      ),
                      Icon(
                        Icons.access_time_rounded,
                        size: 11,
                        color: colors.primary.opaque(0.6),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        case DownloadItemStatus.failed:
          return Tooltip(
            message:
                state.errorMessage != null && state.errorMessage!.isNotEmpty
                    ? context.l10n
                        .downloadFailedMessageTapRetry(state.errorMessage!)
                    : 'Download failed. Tap to retry.',
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  if (state.errorMessage != null &&
                      state.errorMessage!.isNotEmpty) {
                    snackBar(context.l10n.downloadFailed2(state.errorMessage.toString()));
                  }
                  _startMangaDownload(context, [chapter], confirm: false);
                },
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.error.opaque(0.15, iReallyMeanIt: true),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.error.opaque(0.35, iReallyMeanIt: true),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    Icons.refresh_rounded,
                    color: colors.error,
                    size: 16,
                  ),
                ),
              ),
            ),
          );
        case DownloadItemStatus.notDownloaded:
          return Tooltip(
            message: context.l10n.downloadChapter,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  _startMangaDownload(context, [chapter], confirm: false);
                },
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest
                        .opaque(0.3, iReallyMeanIt: true),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.outline.opaque(0.12, iReallyMeanIt: true),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    Icons.download_rounded,
                    color: colors.onSurface.opaque(0.7),
                    size: 16,
                  ),
                ),
              ),
            ),
          );
      }
    });
  }

  Future<void> _startMangaDownload(
    BuildContext context,
    List<Chapter> chapters, {
    bool confirm = true,
  }) async {
    final isNovel = widget.anilistData?.mediaType == ItemType.novel;
    final activeSrc = isNovel
        ? _sourceController.activeNovelSource.value
        : _sourceController.activeMangaSource.value;
    if (activeSrc == null || widget.anilistData == null) {
      snackBar(context.l10n.noActiveSourceOrMediaFound);
      return;
    }
    final offlineMedia = widget.anilistData!.toOfflineMedia();
    if (confirm) {
      await MangaChapterDownloadConfirm.show(
        context,
        chapters: chapters,
        source: activeSrc,
        media: offlineMedia,
      );
      return;
    }
    if (!await DownloadPermissionDialog.checkAndPrompt(context)) {
      return;
    }
    if (!context.mounted) return;
    final downloadingMessage =
        context.l10n.downloadingChaptersCount(chapters.length);
    await _downloadController.enqueueMangaDownloadBatch(
      chapters: chapters,
      source: activeSrc,
      media: offlineMedia,
      isFromMetadataPage: true,
    );
    snackBar(downloadingMessage);
  }

  Future<void> _playDownloadedChapter(
    DownloadedChapterMeta ch,
    List<DownloadedChapterMeta> allDownloaded,
  ) async {
    final chapterList = allDownloaded.map((meta) {
      final baseChapter = meta.chapter;
      baseChapter.localPath = meta.imageDir;
      if (baseChapter.link == null || baseChapter.link!.isEmpty) {
        baseChapter.link = meta.imageDir;
      }
      return baseChapter;
    }).toList();

    final currentChapter = ch.chapter;
    currentChapter.localPath = ch.imageDir;
    if (currentChapter.link == null || currentChapter.link!.isEmpty) {
      currentChapter.link = ch.imageDir;
    }

    await navigate(() => ReadingPage(
          anilistData: widget.anilistData!,
          chapterList: chapterList,
          currentChapter: currentChapter,
          shouldTrack: false,
        ));
    _resolveComputedState();
    if (mounted) setState(() {});
  }

  Future<void> _confirmDeleteChapter(
    BuildContext context,
    DownloadedChapterMeta chMeta,
    String extName,
    String mediaTitle,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: AnymeXText(context.l10n.deleteChapter, variant: TextVariant.bold),
        content: AnymeXText(
            context.l10n.confirmDeleteChapter(chMeta.chapter.formattedNumber)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: AnymeXText(context.l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: AnymeXText(context.l10n.delete, color: ctx.colors.error),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _downloadController.deleteChapter(
        extName,
        mediaTitle,
        chMeta.chapter.number,
        chapterLink: chMeta.chapter.link,
        chapterTitle: chMeta.chapter.title,
        imageDir: chMeta.imageDir,
      );
    }
  }

  void _showBatchDownloadSheet(
    BuildContext context, {
    required String extName,
    required String mediaTitle,
    required List<Chapter> filteredChapters,
    required List<Chapter> currentChunkChapters,
  }) {
    final isNovel = widget.anilistData?.mediaType == ItemType.novel;
    final activeSrc = isNovel
        ? _sourceController.activeNovelSource.value
        : _sourceController.activeMangaSource.value;
    if (activeSrc == null || widget.anilistData == null) {
      snackBar(context.l10n.noActiveSourceSelected);
      return;
    }

    final unread = filteredChapters.where((c) {
      final tileData = _computeTileData(
        chapter: c,
        allChapters: widget.chapterList,
        savedMedia: _savedMedia,
        onlineProgress: _onlineProgress,
        isLoggedInOnline: _isLoggedInOnline,
      );
      final isDownloaded = _downloadController.isChapterDownloaded(
        extName,
        mediaTitle,
        c.number,
        chapterLink: c.link,
        chapterTitle: c.title,
        mediaId: widget.anilistData?.id,
      );
      return !tileData.isRead && !isDownloaded;
    }).toList();

    final chunkNotDownloaded = currentChunkChapters.where((c) {
      return !_downloadController.isChapterDownloaded(
        extName,
        mediaTitle,
        c.number,
        chapterLink: c.link,
        chapterTitle: c.title,
        mediaId: widget.anilistData?.id,
      );
    }).toList();

    final allNotDownloaded = filteredChapters.where((c) {
      return !_downloadController.isChapterDownloaded(
        extName,
        mediaTitle,
        c.number,
        chapterLink: c.link,
        chapterTitle: c.title,
        mediaId: widget.anilistData?.id,
      );
    }).toList();

    final options = <_BatchOption>[
      (
        title: context.l10n.downloadUnreadChapters,
        subtitle: context.l10n.chapters2(unread.length.toString()),
        icon: Icons.playlist_play_rounded,
        enabled: unread.isNotEmpty,
        onTap: () => _startMangaDownload(context, unread),
      ),
      (
        title: context.l10n.downloadCurrentSection,
        subtitle: context.l10n.chapters2(chunkNotDownloaded.length.toString()),
        icon: Icons.view_carousel_outlined,
        enabled: chunkNotDownloaded.isNotEmpty,
        onTap: () => _startMangaDownload(context, chunkNotDownloaded),
      ),
      (
        title: context.l10n.downloadAllChapters,
        subtitle: context.l10n.chapters2(allNotDownloaded.length.toString()),
        icon: Icons.file_download_outlined,
        enabled: allNotDownloaded.isNotEmpty,
        onTap: () => _startMangaDownload(context, allNotDownloaded),
      ),
    ];

    AnymeXSheet(
      title: context.l10n.batchDownload,
      message: mediaTitle,
      showDragHandle: true,
      contentWidget: AnymeXTileBuilder<_BatchOption>(
        items: options,
        isSelection: false,
        isEnabled: (item) => item.enabled,
        getTitle: (item) => item.title,
        getSubtitle: (item) => item.subtitle,
        getIcon: (item) => item.icon,
        showChevron: (item) => item.enabled,
        onItemPressed: (item) {
          if (item.enabled) {
            Navigator.pop(context);
            item.onTap();
          }
        },
      ),
    ).show(context);
  }
}
