import 'dart:async';
import 'dart:io';

import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/koharu/koharu_hub_page.dart';
import 'package:anymex/screens/library/local/local_library_page.dart';
import 'package:anymex/screens/manga/details_page.dart';
import 'package:anymex/screens/manga/reading_page.dart';
import 'package:anymex/services/koharu/koharu_bridge_service.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_font_loader.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_metadata_reader.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_native_reader_service.dart';
import 'package:anymex/services/koharu/koharu_settings_store.dart';
import 'package:anymex/services/koharu/koharu_sync_service.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

/// Permanent GetX controller coordinating live Better Koharu integration:
/// project discovery, disk watching, 2-second lock/mtime polling, shared
/// `last-pages.json` sync, bidirectional deletion, and `anymex://koharu/*` links.
class KoharuController extends GetxController with WidgetsBindingObserver {
  static KoharuController get to => Get.isRegistered<KoharuController>()
      ? Get.find<KoharuController>()
      : Get.put(KoharuController(), permanent: true);

  final KoharuSettingsStore store = KoharuSettingsStore();
  final KoharuNativeBridge native = const KoharuNativeBridge();
  final KoharuMetadataReader metadataReader = const KoharuMetadataReader();
  final KoharuMatcher matcher = const KoharuMatcher();
  final KoharuBridgeService bridge = const KoharuBridgeService();
  final KoharuSyncService syncService = const KoharuSyncService();
  final KoharuNativeReaderService nativeReader =
      const KoharuNativeReaderService();

  final Rx<KoharuSettings> settings = const KoharuSettings().obs;
  final RxList<KoharuProjectInfo> projects = <KoharuProjectInfo>[].obs;
  final Rx<KoharuAppSupportSnapshot> appSupport =
      const KoharuAppSupportSnapshot().obs;
  final Rxn<KoharuAppConfigInfo> appConfig = Rxn<KoharuAppConfigInfo>();
  final RxBool isLoading = false.obs;
  final RxBool isKoharuRunning = false.obs;
  final RxnString lastError = RxnString();

  final List<StreamSubscription<FileSystemEvent>> _watchers = [];
  Timer? _debounceTimer;
  Timer? _lockProbeTimer;
  bool _probingLocks = false;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _initAsync();
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopWatching();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && settings.value.enabled) {
      probeLocksNow();
    }
  }

  Future<void> _initAsync() async {
    final loaded = await store.load();
    settings.value = loaded;
    if (loaded.enabled) {
      await refreshAll();
      _restartWatching();
    }
  }

  Future<void> updateSettings(KoharuSettings next) async {
    settings.value = next;
    await store.save(next);
    if (next.enabled) {
      await refreshAll();
      _restartWatching();
    } else {
      _stopWatching();
      projects.clear();
    }
  }

  Future<void> linkMangaToProject(
    String mediaId,
    String title,
    String? projectName,
  ) async {
    final key = koharuMediaKey(mediaId, title);
    final updated = Map<String, String>.from(settings.value.mangaProjectLinks);
    if (projectName == null || projectName.trim().isEmpty) {
      updated.remove(key);
    } else {
      updated[key] = projectName.trim();
    }
    await updateSettings(settings.value.copyWith(mangaProjectLinks: updated));
  }

  Future<void> linkChapterToProject(
    String mangaTitle,
    Chapter chapter,
    String? projectName,
  ) async {
    final key = koharuChapterKey(mangaTitle, chapter);
    final updated =
        Map<String, String>.from(settings.value.chapterProjectLinks);
    if (projectName == null || projectName.trim().isEmpty) {
      updated.remove(key);
    } else {
      updated[key] = projectName.trim();
    }
    await updateSettings(settings.value.copyWith(chapterProjectLinks: updated));
  }

  List<String> get fallbackFonts => appConfig.value?.fontFamilies ?? const ['CCWildWords'];

  Future<void> refreshAll() async {
    final cfg = settings.value;
    if (!cfg.enabled) return;

    isLoading.value = true;
    lastError.value = null;
    try {
      final results = await Future.wait([
        _safeScanProjects(cfg.resolvedProjectsDirectory),
        metadataReader.readAppSupport(cfg.resolvedAppSupportDirectory),
        metadataReader.readConfigToml(cfg.resolvedConfigTomlPath),
        bridge.isKoharuRunning(),
      ]);

      final rawProjects = results[0] as List<KoharuProjectInfo>;
      final support = results[1] as KoharuAppSupportSnapshot;
      final configInfo = results[2] as KoharuAppConfigInfo?;
      final running = results[3] as bool;

      final enriched = rawProjects
          .map(support.enrich)
          .toList()
        ..sort((a, b) => b.lastModifiedMs.compareTo(a.lastModifiedMs));

      projects.assignAll(enriched);
      appSupport.value = support;
      appConfig.value = configInfo;
      isKoharuRunning.value = running;

      // Preload Koharu fonts in background so native reader is instant.
      if (configInfo != null && configInfo.fontFamilies.isNotEmpty) {
        unawaited(KoharuFontLoader.ensureFontsLoaded(configInfo.fontFamilies));
      }
    } catch (e) {
      lastError.value = e.toString();
      Logger.w('KoharuController.refreshAll failed: $e', 'KOHARU');
    } finally {
      isLoading.value = false;
    }
  }

  Future<List<KoharuProjectInfo>> _safeScanProjects(String dir) async {
    if (dir.isEmpty || !Directory(dir).existsSync()) return const [];
    return native.scanProjects(dir);
  }

  void _stopWatching() {
    for (final sub in _watchers) {
      sub.cancel();
    }
    _watchers.clear();
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _lockProbeTimer?.cancel();
    _lockProbeTimer = null;
  }

  void _restartWatching() {
    _stopWatching();
    final cfg = settings.value;
    if (!cfg.enabled || !cfg.autoWatchDisk) return;

    for (final dirPath in [
      cfg.resolvedProjectsDirectory,
      cfg.resolvedAppSupportDirectory,
    ]) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      try {
        final sub = dir.watch(recursive: true).listen((event) {
          final lower = event.path.toLowerCase();
          if (lower.endsWith('.khr') ||
              lower.endsWith('.khr-wal') ||
              lower.endsWith('.khrproj') ||
              lower.endsWith('.json') ||
              lower.endsWith('project.lock')) {
            _scheduleRefresh();
          }
        }, onError: (_) {});
        _watchers.add(sub);
      } catch (_) {}
    }

    _lockProbeTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => probeLocksNow(),
    );
  }

  void _scheduleRefresh() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 700), () {
      refreshAll();
    });
  }

  Future<void> probeLocksNow() async {
    if (_probingLocks || !settings.value.enabled) return;
    final dir = settings.value.resolvedProjectsDirectory;
    if (dir.isEmpty || !Directory(dir).existsSync()) return;

    _probingLocks = true;
    try {
      final probes = await native.probeProjectLocks(dir);
      final running = await bridge.isKoharuRunning();
      isKoharuRunning.value = running;

      if (probes.length != projects.length) {
        await refreshAll();
        return;
      }

      final byPath = {for (final p in probes) p.path: p};
      var needsFullScan = false;
      var changedLocks = false;
      final updated = <KoharuProjectInfo>[];

      for (final existing in projects) {
        final probe = byPath[existing.path];
        if (probe == null || probe.stateModifiedMs != existing.lastModifiedMs) {
          needsFullScan = true;
          break;
        }
        if (probe.isOpenInKoharu != existing.isOpenInKoharu) {
          changedLocks = true;
          updated.add(existing.copyWith(isOpenInKoharu: probe.isOpenInKoharu));
        } else {
          updated.add(existing);
        }
      }

      if (needsFullScan) {
        await refreshAll();
      } else if (changedLocks) {
        projects.assignAll(updated);
      }
    } catch (_) {
    } finally {
      _probingLocks = false;
    }
  }

  KoharuProjectInfo? matchForMedia(Media media) =>
      matcher.matchProjectForMedia(media, projects, settings.value);

  KoharuProjectInfo? matchForOfflineMedia(OfflineMedia media) =>
      matcher.matchProjectForOfflineMedia(media, projects, settings.value);

  KoharuProjectInfo? matchForChapter(String mangaTitle, Chapter chapter) =>
      matcher.matchProjectForChapter(
        mangaTitle,
        chapter,
        projects,
        settings.value,
      );

  /// Resolves the 1-based page number to open for [projectPath], honoring
  /// Koharu's `<appSupportDir>/last-pages.json` when available.
  Future<int> resolveInitialPage1Based(
    String projectPath, {
    int? explicitPage0Based,
  }) async {
    if (explicitPage0Based != null && explicitPage0Based >= 0) {
      return explicitPage0Based + 1;
    }
    try {
      final resolved = KoharuNativeReaderService.resolveExistingProjectPath(
        projectPath,
      );
      final support = await metadataReader.readAppSupport(
        settings.value.resolvedAppSupportDirectory,
      );
      final info = await native.inspectProject(resolved);
      final enriched = support.enrich(info);
      final lastPageId = enriched.lastPageId;
      if (lastPageId != null && lastPageId.isNotEmpty) {
        final idx = info.pages.indexWhere((pg) => pg.id == lastPageId);
        if (idx >= 0) return idx + 1;
      }
    } catch (_) {}
    return 1;
  }

  /// Writes the current 0-based page index back to Koharu's `last-pages.json`.
  Future<void> syncLastPageToKoharu(
    String projectPath,
    int pageIndex0Based,
  ) async {
    if (!settings.value.enabled) return;
    try {
      final resolved = KoharuNativeReaderService.resolveExistingProjectPath(
        projectPath,
      );
      KoharuProjectInfo? proj =
          projects.firstWhereOrNull((p) => p.path == resolved);
      proj ??= await native.inspectProject(resolved);
      if (pageIndex0Based < 0 || pageIndex0Based >= proj.pages.length) return;
      final pageId = proj.pages[pageIndex0Based].id;
      await metadataReader.writeLastPage(
        settings.value.resolvedAppSupportDirectory,
        resolved,
        pageId,
      );
    } catch (_) {}
  }

  /// Opens a Koharu `.khr` project directly inside AnymeX's native `ReadingPage`.
  Future<void> openProjectInNativeReader(
    KoharuProjectInfo project, {
    int? page0Based,
  }) async {
    final initialPage = await resolveInitialPage1Based(
      project.path,
      explicitPage0Based: page0Based,
    );
    final target = nativeReader.buildReaderTarget(
      project,
      initialPage1Based: initialPage,
    );
    navigate(
      () => ReadingPage(
        anilistData: target.media,
        chapterList: [target.chapter],
        currentChapter: target.chapter,
        shouldTrack: false,
      ),
    );
  }

  /// Deletes a `.khr` project (and optionally its matching local manga files in AnymeX).
  Future<void> deleteProject(
    KoharuProjectInfo project, {
    bool deleteMatchingLocalFiles = true,
  }) async {
    if (project.isOpenInKoharu) {
      throw const KoharuFfiException(
        'PROJECT_LOCKED: Close this project in Better Koharu before deleting.',
      );
    }

    final file = File(project.path);
    final dir = Directory(project.path);
    if (await file.exists()) {
      await file.delete();
      for (final suffix in const ['-wal', '-shm']) {
        final sidecar = File('${project.path}$suffix');
        if (await sidecar.exists()) await sidecar.delete();
      }
    } else if (await dir.exists()) {
      await dir.delete(recursive: true);
    }

    await metadataReader.removeLastPage(
      settings.value.resolvedAppSupportDirectory,
      project.path,
    );

    // Clean explicit links pointing to this project.
    final folded = KoharuMatcher.fold(project.name);
    final nextMangaLinks = Map<String, String>.from(
      settings.value.mangaProjectLinks,
    )..removeWhere((_, v) => KoharuMatcher.fold(v) == folded);
    final nextChapLinks = Map<String, String>.from(
      settings.value.chapterProjectLinks,
    )..removeWhere((_, v) => KoharuMatcher.fold(v) == folded);
    await store.save(
      settings.value.copyWith(
        mangaProjectLinks: nextMangaLinks,
        chapterProjectLinks: nextChapLinks,
      ),
    );
    settings.value = settings.value.copyWith(
      mangaProjectLinks: nextMangaLinks,
      chapterProjectLinks: nextChapLinks,
    );

    if (deleteMatchingLocalFiles) {
      await deleteMatchingLocalSourceEntries(project.name);
    }

    await refreshAll();
  }

  /// Removes local manga files/folders in AnymeX matching [projectName] and rescans.
  Future<int> deleteMatchingLocalSourceEntries(String projectName) async {
    var removed = 0;
    try {
      final scanDirs = await LocalLibraryPaths.getAllScanFolders(ItemType.manga);
      final root = await KoharuSettingsStore.resolveAnymexRootDir();
      final candidateDirs = <String>{
        ...scanDirs,
        p.join(root.path, 'koharu_translated'),
        if (settings.value.customOutputDirectory.trim().isNotEmpty)
          settings.value.customOutputDirectory.trim(),
      };

      final targetFold = KoharuMatcher.fold(projectName);
      final targetNorm = KoharuMatcher.normalizeTitle(projectName);
      final targetGallery = KoharuMatcher.extractGalleryId(projectName);

      for (final dirPath in candidateDirs) {
        final dir = Directory(dirPath);
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(followLinks: false)) {
          final stem = entity is File
              ? p.basenameWithoutExtension(entity.path)
              : p.basename(entity.path);
          final cleaned = KoharuMatcher.stripTranslatedSuffix(stem);
          final isMatch = KoharuMatcher.fold(cleaned) == targetFold ||
              (targetGallery != null &&
                  KoharuMatcher.extractGalleryId(stem) == targetGallery) ||
              (targetNorm.length >= 6 &&
                  KoharuMatcher.normalizeTitle(cleaned) == targetNorm);
          if (isMatch) {
            try {
              await entity.delete(recursive: true);
              removed++;
            } catch (_) {}
          }
        }
      }
      if (removed > 0 && Get.isRegistered<LocalLibraryController>()) {
        await LocalLibraryController.to.scanType(ItemType.manga);
      }
    } catch (_) {}
    return removed;
  }

  /// Handles `anymex://koharu/{read,locate,local,deleted}` deep links sent by Better Koharu.
  Future<void> handleDeepLink(Uri uri) async {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    String action = '';
    if (uri.host.toLowerCase() == 'koharu') {
      action = segments.isNotEmpty ? segments.first.toLowerCase() : 'hub';
    } else if (segments.isNotEmpty && segments.first.toLowerCase() == 'koharu') {
      action = segments.length > 1 ? segments[1].toLowerCase() : 'hub';
    }

    final name = (uri.queryParameters['name'] ?? '').trim();
    final pathParam = (uri.queryParameters['path'] ?? '').trim();
    final pageParam = int.tryParse(uri.queryParameters['page'] ?? '');

    if (action == 'deleted') {
      // Silent background sync without stealing focus.
      if (name.isNotEmpty) {
        await deleteMatchingLocalSourceEntries(name);
      }
      await refreshAll();
      return;
    }

    // Bring Better AnymeX window forward for interactive actions.
    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      try {
        await windowManager.show();
        await windowManager.focus();
      } catch (_) {}
    }

    if (projects.isEmpty) {
      await refreshAll();
    }

    KoharuProjectInfo? findProject() {
      if (pathParam.isNotEmpty) {
        final byPath = projects.firstWhereOrNull((p) => p.path == pathParam);
        if (byPath != null) return byPath;
      }
      if (name.isNotEmpty) {
        return matcher.matchProjectByTitle(name, projects);
      }
      return null;
    }

    switch (action) {
      case 'read':
        var proj = findProject();
        if (proj == null && pathParam.isNotEmpty) {
          final resolved =
              KoharuNativeReaderService.resolveExistingProjectPath(pathParam);
          if (File(resolved).existsSync() || Directory(resolved).existsSync()) {
            try {
              proj = await native.inspectProject(resolved);
            } catch (_) {}
          }
        }
        if (proj != null) {
          await openProjectInNativeReader(proj, page0Based: pageParam);
          return;
        }
        errorSnackBar('Could not locate Koharu project "$name".');
        navigate(() => const KoharuHubPage());
        return;

      case 'local':
        if (Get.isRegistered<LocalLibraryController>()) {
          final localCtrl = LocalLibraryController.to;
          await localCtrl.scanType(ItemType.manga);
          if (name.isNotEmpty) {
            localCtrl.searchQuery.value = name;
          }
        }
        navigate(
          () => LocalLibraryPage(
            initialType: ItemType.manga,
            initialQuery: name,
          ),
        );
        return;

      case 'locate':
        final proj = findProject();
        if (proj != null && Get.isRegistered<LocalLibraryController>()) {
          final localCtrl = LocalLibraryController.to;
          await localCtrl.ensureInitializedScan();
          final matches = matcher.matchOfflineMangasForProject(
            proj,
            localCtrl.mangaEntries,
            settings.value,
          );
          if (matches.isNotEmpty) {
            final match = matches.first;
            navigate(
              () => MangaDetailsPage(
                media: Media.fromOfflineMedia(match, ItemType.manga),
                tag: 'koharu-locate-${match.mediaId ?? match.displayTitle}',
              ),
            );
            return;
          }
        }
        navigate(() => KoharuHubPage(initialQuery: name));
        return;

      default:
        navigate(() => KoharuHubPage(initialQuery: name));
        return;
    }
  }
}
