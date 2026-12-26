import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/anime/details/controller/media_details_controller.dart';
import 'package:anymex/screens/extensions/ExtensionSettings/ExtensionSettings.dart';
import 'package:anymex/screens/manga/widgets/chapter_list_builder.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_progress.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_dialog.dart';
import 'package:anymex/screens/anime/widgets/wrongtitle_modal.dart';
import 'package:anymex/widgets/common/cloudflare_webview.dart';
import 'package:anymex/widgets/common/content_error_widget.dart';
import 'package:anymex/widgets/common/no_source.dart';
import 'package:anymex/widgets/common/unified_source_section.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/Services/CloudStream/CloudStreamSourceMethods.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class ChapterSection extends StatelessWidget {
  final dynamic searchedTitle;
  final dynamic anilistData;
  final RxList<Chapter>? chapterList;
  final RxBool chapterError;
  final String tag;

  const ChapterSection({
    super.key,
    required this.searchedTitle,
    required this.anilistData,
    required this.chapterList,
    required this.chapterError,
    required this.tag,
  });

  void openSourcePreferences(BuildContext context, Source active) async {
    if (active is CloudStreamSource) {
      if (active.hasSettings) {
        await CloudStreamSourceMethods(active).openNativeSettings();
      }
      return;
    }
    navigate(() => SourcePreferenceScreen(source: active));
  }

  Future<void> handleLanguageChange(BuildContext context, String? value,
      MediaDetailsController controller) async {
    if (value == null) return;
    final activeSource = controller.activeSource.value as ASource?;
    if (activeSource == null || activeSource.langs == null) return;

    final newSubSource =
        activeSource.langs!.firstWhere((s) => s.id.toString() == value);
    controller.switchSource(newSubSource);
  }

  bool get _isLocalMedia =>
      anilistData is Media &&
      LocalLibraryPaths.isLocalMediaId((anilistData as Media).id);

  Widget _buildHeader(BuildContext context) {
    if (_isLocalMedia) {
      final controller = Get.find<MediaDetailsController>(tag: tag);
      final colors = context.colors;
      final mediaType = (anilistData as Media).mediaType;
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surfaceContainer.opaque(0.55, iReallyMeanIt: true),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: colors.outlineVariant.opaque(0.2, iReallyMeanIt: true),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.folder_rounded, size: 20, color: colors.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Obx(() => AnymeXText(
                    controller.searchedTitle.value.isNotEmpty
                        ? controller.searchedTitle.value
                        : 'Local Source',
                    size: 13,
                    variant: TextVariant.semiBold,
                    color: colors.onSurface,
                  )),
            ),
            if (canRevealInFileManager)
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: revealInFileManagerLabel,
                icon: Icon(Icons.folder_open_rounded,
                    size: 20, color: colors.primary),
                onPressed: () async {
                  final path = await resolveSeriesLocalPath(
                    media: anilistData as Media,
                    chapters: chapterList?.toList() ??
                        controller.chapterList.toList(),
                  );
                  if (path != null) {
                    await revealInFileManager(path);
                  } else {
                    await revealInFileManager('');
                  }
                },
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Rescan Local Folder',
              icon: Icon(Icons.refresh_rounded, size: 20, color: colors.primary),
              onPressed: () async {
                await LocalLibraryController.to.scanType(mediaType);
                controller.retryFetch();
              },
            ),
          ],
        ),
      );
    }

    final sourceController = Get.find<SourceController>();
    final isNovel = anilistData is Media &&
        (anilistData as Media).mediaType == ItemType.novel;

    return Obx(() {
      final installed = isNovel
          ? sourceController.installedNovelExtensions
          : sourceController.installedMangaExtensions;

      if (installed.isEmpty) {
        return const NoSourceSelectedWidget();
      }

      final activeSource = (isNovel
              ? sourceController.activeNovelSource.value
              : sourceController.activeMangaSource.value) ??
          installed.first;

      final titleText = searchedTitle is RxString
          ? searchedTitle.value
          : searchedTitle.toString();
      final controller = Get.find<MediaDetailsController>(tag: tag);
      final matchedUrl = controller.matchedSourceUrl.value;
      final matchedWebUrl = controller.matchedWebUrl.value;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          UnifiedSourceSection(
            media: anilistData is Media
                ? anilistData
                : Media(serviceType: ServicesType.extensions),
            searchedTitle: titleText,
            activeSource: activeSource,
            installedSources: installed,
            seriesUrl: matchedUrl,
            webUrl: matchedWebUrl,
            onSourceSelected: (source) {
              controller.switchSource(source);
            },
            onSubSourceSelected: (sub) {
              handleLanguageChange(context, sub.id.toString(), controller);
            },
            onWrongTitleMapped: (manga) async {
              controller.chapterList.clear();
              await controller.fetchSourceDetailsFromMedia(
                Media.froDMedia(manga, (anilistData as Media).mediaType),
              );
            },
          ),
          const SizedBox(height: 12),
        ],
      );
    });
  }

  Widget _buildChapterListSliver(BuildContext context) {
    return Obx(() {
      final controller = Get.find<MediaDetailsController>(tag: tag);
      final chapters = chapterList ?? controller.chapterList;
      final isLoading = controller.isLoading.value;
      final hasError = chapterError.value || controller.episodeError.value;

      if (isLoading) {
        return const SliverToBoxAdapter(
          child: Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: AnymeXProgressIndicator(),
            ),
          ),
        );
      }

      if (hasError || chapters.isEmpty) {
        final isNovel = anilistData is Media &&
            (anilistData as Media).mediaType == ItemType.novel;
        final errLower = controller.errorMessage.value.toLowerCase();
        final isCloudflareErr = errLower.contains('cloudflare') ||
            errLower.contains('cf-mitigated') ||
            errLower.contains('http error 403') ||
            errLower.contains('status code 403');
        final verifyUrl = controller.resolvedBrowserUrl ??
            controller.activeSource.value?.baseUrl;
        return SliverToBoxAdapter(
          child: ContentErrorWidget(
            errorType: controller.errorType.value,
            errorMessage: controller.errorMessage.value,
            isManga: !isNovel,
            onVerify: (isCloudflareErr &&
                    verifyUrl != null &&
                    verifyUrl.isNotEmpty)
                ? () async {
                    await navigate(
                      () => CloudflareBypassWebView(
                        url: verifyUrl,
                        autoCloseOnClearance: true,
                      ),
                    );
                    controller.retryFetch();
                  }
                : null,
            onRetry: () => controller.retryFetch(),
            onWrongTitle: () {
              final media = anilistData is Media
                  ? anilistData as Media
                  : controller.media.value;
              showWrongTitleModal(
                context,
                media.title,
                (manga) async {
                  controller.chapterList.clear();
                  await controller.fetchSourceDetailsFromMedia(
                    Media.froDMedia(manga, media.mediaType),
                  );
                },
                isManga: !isNovel,
                isNovel: isNovel,
                mediaId: media.id.toString(),
                posterUrl: media.poster,
              );
            },
          ),
        );
      }

      return ChapterListBuilder(
        chapterList: chapters,
        anilistData: anilistData is Media ? anilistData : null,
        selectedScanlatorIndex: controller.selectedScanlatorIndex,
        onSettingsTap: () => _showChapterSettingsDialog(context),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final isNovel = anilistData is Media &&
        (anilistData as Media).mediaType == ItemType.novel;
    final installed = isNovel
        ? sourceController.installedNovelExtensions
        : sourceController.installedMangaExtensions;
    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          sliver: SliverToBoxAdapter(child: _buildHeader(context)),
        ),
        if (!isNovel && anilistData is Media)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            sliver: SliverToBoxAdapter(
              child: _buildKoharuBanner(context, anilistData as Media),
            ),
          ),
        if (installed.isNotEmpty || _isLocalMedia)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: _buildChapterListSliver(context),
          ),
      ],
    );
  }

  Widget _buildKoharuBanner(BuildContext context, Media media) {
    if (!Get.isRegistered<KoharuController>()) return const SizedBox.shrink();
    final koharu = KoharuController.to;
    final detailsController = Get.isRegistered<MediaDetailsController>(tag: tag)
        ? Get.find<MediaDetailsController>(tag: tag)
        : null;

    return Obx(() {
      if (!koharu.settings.value.enabled) return const SizedBox.shrink();
      final linked = koharu.matchForMedia(media);
      final activeTransfers = koharu.activeTransfersForSeries(
        media.title,
        mediaId: media.id,
      );
      final cs = Theme.of(context).colorScheme;
      final chapters = chapterList?.toList() ??
          detailsController?.chapterList.toList() ??
          const <Chapter>[];

      Widget buildActiveTransferStrip(KoharuTransferTask task) {
        final speed = koharu.getTransferSpeed(task.id);
        final pct = task.progress != null
            ? '${(task.progress! * 100).round().clamp(0, 100)}%'
            : null;
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => DownloadsSidebarController.to.open(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: cs.primary.opaque(0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.primary.opaque(0.28)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: task.progress,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: AnymeXText(
                          '${task.shortKindLabel}: ${task.statusText}',
                          size: 11.5,
                          variant: TextVariant.semiBold,
                          color: cs.onSurface,
                          maxLines: 1,
                        ),
                      ),
                      if (speed > 0) ...[
                        const SizedBox(width: 6),
                        AnymeXText(
                          DownloadSpeedTracker.formatSpeed(speed),
                          size: 11,
                          variant: TextVariant.bold,
                          color: cs.primary,
                        ),
                      ],
                      if (pct != null) ...[
                        const SizedBox(width: 6),
                        AnymeXText(
                          pct,
                          size: 11,
                          variant: TextVariant.semiBold,
                          color: cs.primary,
                        ),
                      ],
                      const SizedBox(width: 6),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => koharu.cancelTransfer(task.id),
                        child: Tooltip(
                          message: 'Cancel transfer',
                          child: Icon(
                            Icons.close_rounded,
                            size: 15,
                            color: cs.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: task.progress,
                      minHeight: 3.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      if (linked == null) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: cs.surfaceContainer.opaque(0.45),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant.opaque(0.25)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.translate_rounded, size: 18, color: cs.primary),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: AnymeXText(
                      'Better Koharu',
                      size: 13,
                      variant: TextVariant.semiBold,
                    ),
                  ),
                  if (chapters.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => showSeriesKoharuAndFinderSheet(
                        context: context,
                        media: media,
                        chapters: chapters,
                        extensionName:
                            detailsController?.activeSource.value?.name,
                        remoteSource: detailsController?.activeSource.value,
                      ),
                      icon: const Icon(Icons.send_rounded, size: 15),
                      label: const Text('Send'),
                    ),
                  TextButton.icon(
                    onPressed: () => showLinkKoharuProjectPicker(
                      context: context,
                      mediaId: media.id,
                      mangaTitle: media.title,
                    ),
                    icon: const Icon(Icons.link_rounded, size: 15),
                    label: const Text('Link'),
                  ),
                  if (canRevealInFileManager)
                    IconButton(
                      tooltip: revealInFileManagerLabel,
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      onPressed: () async {
                        final path = await resolveSeriesLocalPath(
                          media: media,
                          chapters: chapters,
                          extensionName:
                              detailsController?.activeSource.value?.name,
                        );
                        if (path != null) {
                          await revealInFileManager(path);
                        } else if (context.mounted) {
                          await showSeriesKoharuAndFinderSheet(
                            context: context,
                            media: media,
                            chapters: chapters,
                            extensionName:
                                detailsController?.activeSource.value?.name,
                            remoteSource: detailsController?.activeSource.value,
                          );
                        }
                      },
                    ),
                ],
              ),
              for (final task in activeTransfers)
                buildActiveTransferStrip(task),
            ],
          ),
        );
      }

      final pct = linked.pageCount > 0
          ? (linked.translatedPageCount / linked.pageCount).clamp(0.0, 1.0)
          : 0.0;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: cs.primaryContainer.opaque(0.22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: cs.primary.opaque(0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.translate_rounded, size: 18, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: AnymeXText(
                    'Koharu: ${linked.name}',
                    size: 13,
                    variant: TextVariant.bold,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (linked.isOpenInKoharu)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.amber.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'OPEN',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '${linked.translatedPageCount}/${linked.pageCount} pages translated · '
              '${linked.translatedTextBlocks}/${linked.totalTextBlocks} bubbles',
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: pct, minHeight: 4),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                FilledButton.tonalIcon(
                  onPressed: () => koharu.openProjectInNativeReader(linked),
                  icon: const Icon(Icons.menu_book_rounded, size: 15),
                  label: const Text('Read Translation'),
                ),
                OutlinedButton.icon(
                  onPressed: () =>
                      syncProjectToLocalLibraryWithUi(context, linked),
                  icon: const Icon(Icons.download_done_rounded, size: 15),
                  label: const Text('Sync'),
                ),
                OutlinedButton.icon(
                  onPressed: () => koharu.bridge.launchKoharu(
                    koharu.settings.value,
                    projectPath: linked.path,
                  ),
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: const Text('Koharu'),
                ),
                if (chapters.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => showSeriesKoharuAndFinderSheet(
                      context: context,
                      media: media,
                      chapters: chapters,
                      extensionName:
                          detailsController?.activeSource.value?.name,
                      remoteSource: detailsController?.activeSource.value,
                    ),
                    icon: const Icon(Icons.send_rounded, size: 15),
                    label: const Text('Send'),
                  ),
                if (canRevealInFileManager)
                  OutlinedButton.icon(
                    onPressed: () async {
                      final seriesPath = await resolveSeriesLocalPath(
                        media: media,
                        chapters: chapters,
                        extensionName:
                            detailsController?.activeSource.value?.name,
                      );
                      await revealInFileManager(seriesPath ?? linked.path);
                    },
                    icon: const Icon(Icons.folder_open_rounded, size: 15),
                    label: const Text('Finder'),
                  ),
                IconButton(
                  tooltip: 'Change Linked Project',
                  icon: const Icon(Icons.link_rounded, size: 18),
                  onPressed: () => showLinkKoharuProjectPicker(
                    context: context,
                    mediaId: media.id,
                    mangaTitle: media.title,
                  ),
                ),
              ],
            ),
            for (final task in activeTransfers) buildActiveTransferStrip(task),
          ],
        ),
      );
    });
  }

  void _showChapterSettingsDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) {
        final settings = Get.find<Settings>();
        return Obx(
          () => AnymeXDialog(
            title: context.l10n.chapterListSettings,
            onConfirm: () {},
            contentWidget: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnymeXText(
                  context.l10n.layoutStyle,
                  variant: TextVariant.bold,
                  size: 14,
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _ProviderOptionTile(
                    title: context.l10n.compact,
                    subtitle: context.l10n.simpleCompactListView,
                    isSelected: settings.chapterStyle == 'compact',
                    onTap: () {
                      settings.chapterStyle = 'compact';
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _ProviderOptionTile(
                    title: context.l10n.detailedClassic,
                    subtitle:
                        context.l10n.fullWidthDetailedCardsWithProgress,
                    isSelected: settings.chapterStyle == 'detailed',
                    onTap: () {
                      settings.chapterStyle = 'detailed';
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _ProviderOptionTile(
                    title: context.l10n.grid,
                    subtitle: context.l10n.compactGridOfChapterNumbers,
                    isSelected: settings.chapterStyle == 'grid',
                    onTap: () {
                      settings.chapterStyle = 'grid';
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ProviderOptionTile extends StatelessWidget {
  const _ProviderOptionTile({
    required this.title,
    required this.subtitle,
    required this.isSelected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isSelected
                ? colors.primaryContainer.opaque(0.35, iReallyMeanIt: true)
                : colors.surfaceContainerHighest
                    .opaque(0.3, iReallyMeanIt: true),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? colors.primary.opaque(0.4, iReallyMeanIt: true)
                  : colors.onSurface.opaque(0.1, iReallyMeanIt: true),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnymeXText(
                      title,
                      variant: TextVariant.semiBold,
                      size: 13,
                    ),
                    const SizedBox(height: 2),
                    AnymeXText(
                      subtitle,
                      size: 11,
                      color: colors.onSurface.opaque(0.6, iReallyMeanIt: true),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isSelected)
                Icon(
                  Icons.check_circle_rounded,
                  color: colors.primary,
                  size: 20,
                )
              else
                Icon(
                  Icons.circle_outlined,
                  color: colors.onSurface.opaque(0.4, iReallyMeanIt: true),
                  size: 20,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
