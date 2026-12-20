import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/screens/downloads/services/download_paths.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_section_builder.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_tile.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:iconsax/iconsax.dart';

class SettingsDownloads extends StatefulWidget {
  const SettingsDownloads({super.key});

  @override
  State<SettingsDownloads> createState() => _SettingsDownloadsState();
}

class _SettingsDownloadsState extends State<SettingsDownloads> {
  static const _presets = <({
    String label,
    String subtitle,
    int series,
    int chapters,
    int pages,
    int hls,
    int chunks,
  })>[
    (
      label: 'Balanced',
      subtitle: '2 series · 4 chs',
      series: 2,
      chapters: 4,
      pages: 4,
      hls: 4,
      chunks: 2,
    ),
    (
      label: 'Fast',
      subtitle: '3 series · 6 chs',
      series: 3,
      chapters: 6,
      pages: 6,
      hls: 6,
      chunks: 4,
    ),
    (
      label: 'Instant Max',
      subtitle: '5 series · 12 chs',
      series: 5,
      chapters: 12,
      pages: 10,
      hls: 10,
      chunks: 6,
    ),
  ];

  Widget _buildSpeedPresetsCard(BuildContext context, Settings settings) {
    final theme = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(HugeIcons.strokeRoundedFlash,
                  size: 15, color: theme.primary),
              const SizedBox(width: 6),
              AnymeXText(
                'Speed Presets',
                size: 13,
                variant: TextVariant.semiBold,
                color: theme.onSurface,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: _presets.map((preset) {
              final isSelected =
                  settings.parallelSeries.value == preset.series &&
                      settings.concurrentDownloads.value == preset.chapters &&
                      settings.parallelPages.value == preset.pages &&
                      settings.hlsParallelSegments.value == preset.hls &&
                      settings.downloadChunks.value == preset.chunks;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: preset == _presets.last ? 0 : 8,
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => settings.applyDownloadSpeedPreset(
                      concurrentTasks: preset.chapters,
                      seriesConcurrency: preset.series,
                      pagesPerChapter: preset.pages,
                      hlsSegments: preset.hls,
                      chunks: preset.chunks,
                    ),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 10),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? theme.primary.opaque(0.16)
                            : theme.surfaceContainerHighest.opaque(0.28),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isSelected
                              ? theme.primary.opaque(0.6)
                              : theme.outline.opaque(0.14),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnymeXText(
                            preset.label,
                            size: 12.5,
                            variant: TextVariant.bold,
                            color: isSelected ? theme.primary : theme.onSurface,
                            maxLines: 1,
                          ),
                          const SizedBox(height: 2),
                          AnymeXText(
                            preset.subtitle,
                            size: 10.5,
                            color: isSelected
                                ? theme.primary.opaque(0.85)
                                : theme.onSurface.opaque(0.55),
                            maxLines: 1,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = Get.find<Settings>();

    return AnymeXScaffold(
      showHeader: true,
      headerTitle: context.l10n.downloadSettings,
      body: Builder(
        builder: (ctx) => SingleChildScrollView(
          padding:
              EdgeInsets.fromLTRB(16.0, AnymeXHeaderScope.of(ctx), 16.0, 30.0),
          child: Obx(
            () => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnymeXSectionBuilder(
                  title: context.l10n.storagePath,
                  children: [
                    AnymeXTile(
                      icon: Iconsax.folder_open,
                      title: context.l10n.downloadPath,
                      subtitle: settings.downloadPath.value.isEmpty
                          ? context.l10n.defaultInternalStorage
                          : settings.downloadPath.value,
                      onTap: () async {
                        String? result =
                            await FilePicker.platform.getDirectoryPath();
                        if (result != null) {
                          settings.saveDownloadPath(result);
                        }
                      },
                    ),
                    if (settings.downloadPath.value.isNotEmpty)
                      AnymeXTile(
                        icon: Icons.refresh_rounded,
                        title: context.l10n.resetDownloadPath,
                        subtitle: context.l10n.restoreToDefaultInternalStorage,
                        showChevron: false,
                        onTap: () => settings.saveDownloadPath(''),
                      ),
                    AnymeXTile.toggle(
                      icon: Icons.visibility_off_outlined,
                      title: 'Hide Anime from Gallery',
                      subtitle:
                          'Add a .nomedia file in the Anime downloads folder so videos stay hidden from your gallery',
                      value: DownloadKeys.hideAnimeFromGallery.get<bool>(true),
                      onChanged: (v) async {
                        DownloadKeys.hideAnimeFromGallery.set(v);
                        setState(() {});
                        final root = await DownloadPaths.getRootDir();
                        await DownloadPaths.ensureNoMediaInDownloadDirs(
                          root.path,
                          hideAnime: v,
                        );
                      },
                    ),
                  ],
                ),
                AnymeXSectionBuilder(
                  title: context.l10n.concurrencyLimits,
                  children: [
                    _buildSpeedPresetsCard(context, settings),
                    AnymeXTile.slider(
                      icon: Icons.collections_bookmark_rounded,
                      title: 'Parallel Series',
                      subtitle:
                          'Maximum series downloading simultaneously in parallel',
                      value:
                          settings.parallelSeries.value.clamp(1, 10).toDouble(),
                      min: 1,
                      max: 10,
                      divisions: 9,
                      valueTransformer: (v) => v.toInt().toString(),
                      onChanged: (v) => settings.saveParallelSeries(v.toInt()),
                    ),
                    AnymeXTile.slider(
                      icon: Iconsax.arrow_right_1,
                      title: context.l10n.globalConcurrencyLimit,
                      subtitle:
                          'Maximum chapters or episodes downloading in parallel',
                      value: settings.concurrentDownloads.value
                          .clamp(1, 20)
                          .toDouble(),
                      min: 1,
                      max: 20,
                      divisions: 19,
                      valueTransformer: (v) => v.toInt().toString(),
                      onChanged: (v) =>
                          settings.saveConcurrentDownloads(v.toInt()),
                    ),
                    AnymeXTile.slider(
                      icon: Icons.burst_mode_rounded,
                      title: 'Parallel Pages per Chapter',
                      subtitle:
                          'Simultaneous page downloads per manga chapter for instant speed',
                      value:
                          settings.parallelPages.value.clamp(1, 16).toDouble(),
                      min: 1,
                      max: 16,
                      divisions: 15,
                      valueTransformer: (v) => v.toInt().toString(),
                      onChanged: (v) => settings.saveParallelPages(v.toInt()),
                    ),
                    AnymeXTile.slider(
                      icon: Iconsax.video,
                      title: context.l10n.hlsParallelSegments,
                      subtitle: context.l10n.parallelSegmentsForVideoDownloader,
                      value: settings.hlsParallelSegments.value
                          .clamp(1, 16)
                          .toDouble(),
                      min: 1,
                      max: 16,
                      divisions: 15,
                      valueTransformer: (v) => v.toInt().toString(),
                      onChanged: (v) =>
                          settings.saveHlsParallelSegments(v.toInt()),
                    ),
                    AnymeXTile.slider(
                      icon: Iconsax.document_download,
                      title: context.l10n.downloadChunks,
                      subtitle: context.l10n.numberOfParallelChunksPerDownload,
                      value:
                          settings.downloadChunks.value.clamp(1, 8).toDouble(),
                      min: 1,
                      max: 8,
                      divisions: 7,
                      valueTransformer: (v) => v.toInt().toString(),
                      onChanged: (v) => settings.saveDownloadChunks(v.toInt()),
                    ),
                  ],
                ),
                AnymeXSectionBuilder(
                  title: context.l10n.notifications,
                  children: [
                    AnymeXTile.toggle(
                      icon: Icons.notifications_active_outlined,
                      title: context.l10n.downloadNotifications,
                      subtitle: context.l10n.showRichNotificationWithPoster,
                      value: KvHelper.get<bool>(
                          'download_notifications_enabled',
                          defaultVal: true),
                      onChanged: (v) {
                        KvHelper.set('download_notifications_enabled', v);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
