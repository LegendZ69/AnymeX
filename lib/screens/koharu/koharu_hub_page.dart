import 'dart:io';

import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/screens/koharu/koharu_settings_page.dart';
import 'package:anymex/screens/library/local/local_library_page.dart';
import 'package:anymex/screens/manga/details_page.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';

enum _HubFilter {
  all('All'),
  translated('Translated'),
  inProgress('In Progress'),
  openNow('Open'),
  unexported('Unexported'),
  exported('Exported'),
  failed('Failed');

  const _HubFilter(this.label);
  final String label;
}

enum _HubSort {
  recent('Recently Modified'),
  name('Name'),
  progress('Progress'),
  pages('Page Count');

  const _HubSort(this.label);
  final String label;
}

class KoharuHubPage extends StatefulWidget {
  const KoharuHubPage({super.key, this.initialQuery = ''});

  final String initialQuery;

  @override
  State<KoharuHubPage> createState() => _KoharuHubPageState();
}

class _KoharuHubPageState extends State<KoharuHubPage> {
  final KoharuController _koharu = KoharuController.to;
  late final TextEditingController _searchController = TextEditingController(
    text: widget.initialQuery,
  );
  String _query = '';
  _HubFilter _filter = _HubFilter.all;
  _HubSort _sort = _HubSort.recent;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _koharu.refreshAll();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<KoharuProjectInfo> _filtered(List<KoharuProjectInfo> all) {
    final q = _query.trim().toLowerCase();
    final filtered = all.where((p) {
      if (q.isNotEmpty && !p.name.toLowerCase().contains(q)) return false;
      return switch (_filter) {
        _HubFilter.all => true,
        _HubFilter.translated =>
          p.pageCount > 0 && p.translatedPageCount >= p.pageCount,
        _HubFilter.inProgress =>
          p.translatedPageCount > 0 && p.translatedPageCount < p.pageCount,
        _HubFilter.openNow => p.isOpenInKoharu,
        _HubFilter.unexported => p.hasAnyTranslation && p.hasUnexportedChanges,
        _HubFilter.exported => p.isExported,
        _HubFilter.failed => p.lastRun?.isFailed == true,
      };
    }).toList();

    switch (_sort) {
      case _HubSort.recent:
        filtered.sort((a, b) => b.lastModifiedMs.compareTo(a.lastModifiedMs));
      case _HubSort.name:
        filtered.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
      case _HubSort.progress:
        filtered.sort(
          (a, b) => b.translationPercent.compareTo(a.translationPercent),
        );
      case _HubSort.pages:
        filtered.sort((a, b) => b.pageCount.compareTo(a.pageCount));
    }
    return filtered;
  }

  Future<void> _batchSyncUnexported() async {
    final targets = _koharu.projects
        .where((p) => p.hasAnyTranslation && p.hasUnexportedChanges)
        .toList();
    if (targets.isEmpty) {
      snackBar('All translated Koharu projects are already up to date.');
      return;
    }
    if (targets.length == 1) {
      await syncProjectToLocalLibraryWithUi(context, targets.first);
      return;
    }
    for (final proj in targets) {
      _koharu.startSyncProjectTransfer(
        project: proj,
        startInBackground: true,
      );
    }
    DownloadsSidebarController.to.open();
    snackBar(
      'Syncing ${targets.length} projects to Local Library in background.',
    );
  }

  Future<void> _importExternalExport() async {
    final result = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Select Koharu Export Folder',
    );
    if (result == null || result.isEmpty) return;
    try {
      final res = await _koharu.syncService.importExportsFromPath(
        sourcePath: result,
        settings: _koharu.settings.value,
      );
      successSnackBar(
        'Imported ${res.importedCount} item(s) (${res.skippedCount} unchanged).',
      );
    } catch (e) {
      errorSnackBar('Import failed: $e');
    }
  }

  Future<void> _syncWatchedFolder() async {
    final watched = _koharu.settings.value.watchedExportDirectory.trim();
    if (watched.isEmpty) {
      snackBar('Configure a Watched Export Folder in Koharu Settings first.');
      navigate(() => const KoharuSettingsPage());
      return;
    }
    try {
      final res = await _koharu.syncService.importExportsFromPath(
        sourcePath: watched,
        settings: _koharu.settings.value,
      );
      successSnackBar(
        'Watched folder sync: imported ${res.importedCount}, skipped ${res.skippedCount}.',
      );
    } catch (e) {
      errorSnackBar('Watched folder sync failed: $e');
    }
  }

  Future<void> _deleteProject(KoharuProjectInfo project) async {
    var deleteLocal = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text('Delete "${project.name}"?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This permanently deletes the .khr project from Better Koharu.',
              ),
              const SizedBox(height: 10),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: deleteLocal,
                title: const Text('Also delete matching Local Manga files'),
                onChanged: (v) => setDlgState(() => deleteLocal = v ?? true),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await _koharu.deleteProject(
        project,
        deleteMatchingLocalFiles: deleteLocal,
      );
      successSnackBar('Deleted "${project.name}".');
    } catch (e) {
      errorSnackBar('$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AnymeXScaffold(
      showHeader: true,
      headerTitle: 'Better Koharu Hub',
      body: Builder(
        builder: (ctx) => Obx(() {
          final allProjects = _koharu.projects.toList();
          final visible = _filtered(allProjects);
          final running = _koharu.isKoharuRunning.value;
          final cfg = _koharu.appConfig.value;
          final translatedCount =
              allProjects.where((p) => p.hasAnyTranslation).length;

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(height: AnymeXHeaderScope.of(ctx)),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Status summary card
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainer.opaque(0.55),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: running
                                ? Colors.green.withOpacity(0.5)
                                : cs.outlineVariant.opaque(0.3),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 10,
                                  color: running ? Colors.green : cs.outline,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    running
                                        ? 'Better Koharu is Running'
                                        : 'Better Koharu is Closed',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Refresh Projects',
                                  icon: _koharu.isLoading.value
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.refresh_rounded),
                                  onPressed: _koharu.refreshAll,
                                ),
                                IconButton(
                                  tooltip: 'Koharu Settings',
                                  icon: const Icon(Icons.settings_outlined),
                                  onPressed: () =>
                                      navigate(() => const KoharuSettingsPage()),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${allProjects.length} projects · $translatedCount with translations'
                              '${cfg?.translationProvider != null ? ' · ${cfg!.translationProvider}' : ''}'
                              '${cfg?.translationModel != null ? ' (${cfg!.translationModel})' : ''}'
                              '${cfg?.targetLanguage != null ? ' → ${cfg!.targetLanguage}' : ''}',
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton.tonalIcon(
                                  onPressed: () => _koharu.bridge
                                      .launchKoharu(_koharu.settings.value),
                                  icon: const Icon(Icons.open_in_new_rounded,
                                      size: 16),
                                  label: const Text('Open Better Koharu'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _batchSyncUnexported,
                                  icon: const Icon(Icons.sync_rounded, size: 16),
                                  label: const Text('Batch Sync Unexported'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _importExternalExport,
                                  icon: const Icon(Icons.folder_zip_outlined,
                                      size: 16),
                                  label: const Text('Import Export'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: _syncWatchedFolder,
                                  icon: const Icon(Icons.visibility_outlined,
                                      size: 16),
                                  label: const Text('Sync Watched Folder'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      // Search & sort row
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchController,
                              decoration: InputDecoration(
                                hintText: 'Search Koharu projects...',
                                prefixIcon: const Icon(Icons.search_rounded),
                                suffixIcon: _query.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded),
                                        onPressed: () {
                                          _searchController.clear();
                                          setState(() => _query = '');
                                        },
                                      )
                                    : null,
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onChanged: (v) => setState(() => _query = v),
                            ),
                          ),
                          const SizedBox(width: 8),
                          PopupMenuButton<_HubSort>(
                            tooltip: 'Sort Projects',
                            initialValue: _sort,
                            onSelected: (s) => setState(() => _sort = s),
                            itemBuilder: (_) => [
                              for (final s in _HubSort.values)
                                PopupMenuItem(value: s, child: Text(s.label)),
                            ],
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: cs.surfaceContainerHighest.opaque(0.6),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.sort_rounded, size: 18),
                                  const SizedBox(width: 6),
                                  Text(_sort.label,
                                      style: const TextStyle(fontSize: 12.5)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (final f in _HubFilter.values)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(f.label),
                                  selected: _filter == f,
                                  onSelected: (_) =>
                                      setState(() => _filter = f),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (visible.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.translate_rounded,
                            size: 42,
                            color: cs.onSurfaceVariant,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            allProjects.isEmpty
                                ? 'No Better Koharu projects found in:\n${_koharu.settings.value.resolvedProjectsDirectory}'
                                : 'No projects match the active filter.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                  sliver: SliverList.builder(
                    itemCount: visible.length,
                    itemBuilder: (_, idx) => _buildProjectCard(visible[idx], cs),
                  ),
                ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildProjectCard(KoharuProjectInfo proj, ColorScheme cs) {
    final pct = proj.pageCount > 0
        ? (proj.translatedPageCount / proj.pageCount).clamp(0.0, 1.0)
        : 0.0;
    final hasCover = proj.coverBlobPath != null &&
        File(proj.coverBlobPath!).existsSync();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainer.opaque(0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: proj.isOpenInKoharu
              ? Colors.amber.withOpacity(0.6)
              : cs.outlineVariant.opaque(0.3),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 64,
              height: 90,
              child: hasCover
                  ? Image.file(
                      File(proj.coverBlobPath!),
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _coverFallback(cs),
                    )
                  : _coverFallback(cs),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        proj.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    if (proj.isOpenInKoharu)
                      Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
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
                  '${proj.translatedPageCount}/${proj.pageCount} pages translated · '
                  '${proj.translatedTextBlocks}/${proj.totalTextBlocks} bubbles · '
                  '${DateFormat.MMMd().add_Hm().format(DateTime.fromMillisecondsSinceEpoch(proj.lastModifiedMs))}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(value: pct, minHeight: 5),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => _koharu.openProjectInNativeReader(proj),
                      icon: const Icon(Icons.menu_book_rounded, size: 15),
                      label: const Text('Read Native'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () =>
                          syncProjectToLocalLibraryWithUi(context, proj),
                      icon: const Icon(Icons.download_done_rounded, size: 15),
                      label: const Text('Sync'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _koharu.bridge.launchKoharu(
                        _koharu.settings.value,
                        projectPath: proj.path,
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 15),
                      label: const Text('Koharu'),
                    ),
                    IconButton(
                      tooltip: 'Show in Local Library',
                      icon: const Icon(Icons.library_books_outlined, size: 18),
                      onPressed: () async {
                        if (Get.isRegistered<LocalLibraryController>()) {
                          final local = LocalLibraryController.to;
                          await local.ensureInitializedScan();
                          final matches = _koharu.matcher
                              .matchOfflineMangasForProject(
                            proj,
                            local.mangaEntries,
                            _koharu.settings.value,
                          );
                          if (matches.isNotEmpty) {
                            final m = matches.first;
                            navigate(
                              () => MangaDetailsPage(
                                media: Media.fromOfflineMedia(m, ItemType.manga),
                                tag: 'koharu-hub-${m.mediaId ?? m.displayTitle}',
                              ),
                            );
                            return;
                          }
                          local.searchQuery.value = proj.name;
                        }
                        navigate(() => const LocalLibraryPage());
                      },
                    ),
                    IconButton(
                      tooltip: 'Reveal .khr File',
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      onPressed: () =>
                          _koharu.bridge.revealInFileManager(proj.path),
                    ),
                    IconButton(
                      tooltip: 'Delete Project',
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 18,
                        color: cs.error,
                      ),
                      onPressed: () => _deleteProject(proj),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverFallback(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: Icon(Icons.translate_rounded, color: cs.onSurfaceVariant),
    );
  }
}
