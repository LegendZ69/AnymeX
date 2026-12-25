import 'dart:async';
import 'dart:io';

import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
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
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType, Source;
import 'package:flutter/services.dart';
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

  // Background Koharu transfer queue (send-to-Koharu & sync-to-local-library).
  final RxList<KoharuTransferTask> transfers = <KoharuTransferTask>[].obs;
  final RxMap<String, double> transferSpeedBytesPerSec =
      <String, double>{}.obs;
  final DownloadSpeedTracker _transferSpeedTracker = DownloadSpeedTracker();
  final Map<String, Completer<KoharuTransferTask>> _transferCompleters = {};
  Timer? _transferSpeedTicker;
  int _transferSeq = 0;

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
    _transferSpeedTicker?.cancel();
    _transferSpeedTicker = null;
    for (final task in transfers) {
      if (task.isActive) {
        task.cancelToken.cancel();
      }
    }
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && settings.value.enabled) {
      probeLocksNow();
      unawaited(refreshConfig());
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

  Future<void> refreshConfig() async {
    final cfg = settings.value;
    if (!cfg.enabled) return;
    try {
      final configInfo =
          await metadataReader.readConfigToml(cfg.resolvedConfigTomlPath);
      appConfig.value = configInfo;
      if (configInfo.fontFamilies.isNotEmpty) {
        unawaited(KoharuFontLoader.ensureFontsLoaded(configInfo.fontFamilies));
      }
    } catch (e) {
      Logger.w('KoharuController.refreshConfig failed: $e', 'KOHARU');
    }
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

    final configPath = cfg.resolvedConfigTomlPath;
    final configDir = configPath.isNotEmpty ? p.dirname(configPath) : '';
    final watchedDirs = <String>{
      cfg.resolvedProjectsDirectory,
      cfg.resolvedAppSupportDirectory,
      if (configDir.isNotEmpty) configDir,
    };

    for (final dirPath in watchedDirs) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      final isConfigDirOnly = dirPath == configDir &&
          dirPath != cfg.resolvedProjectsDirectory &&
          dirPath != cfg.resolvedAppSupportDirectory;
      try {
        final sub = dir.watch(recursive: !isConfigDirOnly).listen((event) {
          final lower = event.path.toLowerCase();
          if (lower.endsWith('config.toml')) {
            unawaited(refreshConfig());
            return;
          }
          if (!isConfigDirOnly &&
              (lower.endsWith('.khr') ||
                  lower.endsWith('.khr-wal') ||
                  lower.endsWith('.khrproj') ||
                  lower.endsWith('.json') ||
                  lower.endsWith('project.lock'))) {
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

  // ---------------------------------------------------------------------------
  // Background Koharu transfers (Send to Better Koharu & Sync to Local Library)
  // ---------------------------------------------------------------------------

  List<KoharuTransferTask> get activeTransfers =>
      transfers.where((t) => t.isActive).toList(growable: false);

  int get activeTransferCount => transfers.where((t) => t.isActive).length;

  bool get hasFinishedTransfers => transfers.any((t) => t.isFinished);

  double getTransferSpeed(String taskId) {
    final cached = transferSpeedBytesPerSec[taskId];
    if (!_transferSpeedTracker.hasTask(taskId)) return 0.0;
    return cached ?? _transferSpeedTracker.getSpeed(taskId);
  }

  double get totalTransferSpeed {
    var sum = 0.0;
    for (final task in transfers) {
      if (task.isRunning) {
        sum += getTransferSpeed(task.id);
      }
    }
    return sum;
  }

  KoharuTransferTask? getTransfer(String taskId) =>
      transfers.firstWhereOrNull((t) => t.id == taskId);

  KoharuTransferTask? activeTransferForChapter(
    String mangaTitle,
    Chapter chapter,
  ) {
    final key = koharuChapterKey(mangaTitle, chapter);
    return transfers.firstWhereOrNull(
      (t) => t.isActive && t.chapterKeys.contains(key),
    );
  }

  Future<KoharuTransferTask>? transferFuture(String taskId) =>
      _transferCompleters[taskId]?.future;

  List<KoharuTransferTask> activeTransfersForSeries(
    String mangaTitle, {
    String? mediaId,
  }) {
    final normTitle = mangaTitle.trim().toLowerCase();
    final normId = mediaId?.trim() ?? '';
    return transfers.where((t) {
      if (!t.isActive) return false;
      if (normId.isNotEmpty && t.mediaId.trim() == normId) return true;
      if (normTitle.isNotEmpty &&
          (t.mangaTitle.trim().toLowerCase() == normTitle ||
              t.projectName.trim().toLowerCase() == normTitle)) {
        return true;
      }
      return false;
    }).toList(growable: false);
  }

  void _ensureTransferSpeedTicker() {
    if (_transferSpeedTicker?.isActive ?? false) return;
    _transferSpeedTicker = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _refreshTransferSpeeds(),
    );
  }

  void _refreshTransferSpeeds() {
    final snapshots = _transferSpeedTracker.snapshotAll();
    var changed = false;
    for (final entry in snapshots.entries) {
      final prev = transferSpeedBytesPerSec[entry.key];
      if (prev == null ||
          (prev - entry.value).abs() > 1.0 ||
          (prev > 0 && entry.value == 0.0)) {
        transferSpeedBytesPerSec[entry.key] = entry.value;
        final task = getTransfer(entry.key);
        if (task != null) {
          task.speedBytesPerSec = entry.value;
        }
        changed = true;
      }
    }
    if (changed) {
      transferSpeedBytesPerSec.refresh();
    }
    if (activeTransferCount == 0 &&
        _transferSpeedTracker.trackedTaskIds.isEmpty) {
      _transferSpeedTicker?.cancel();
      _transferSpeedTicker = null;
    }
  }

  void _clearTransferSpeed(String taskId) {
    _transferSpeedTracker.clear(taskId);
    transferSpeedBytesPerSec.remove(taskId);
    if (activeTransferCount == 0 &&
        _transferSpeedTracker.trackedTaskIds.isEmpty) {
      _transferSpeedTicker?.cancel();
      _transferSpeedTicker = null;
    }
  }

  void markBackgrounded(String taskId) {
    final task = getTransfer(taskId);
    if (task == null || task.isBackgrounded) return;
    task.isBackgrounded = true;
    transfers.refresh();
  }

  void cancelTransfer(String taskId) {
    final task = getTransfer(taskId);
    if (task == null || !task.isActive) return;
    task.statusText = 'Cancelling...';
    task.cancelToken.cancel();
    transfers.refresh();
  }

  void dismissTransfer(String taskId) {
    final task = getTransfer(taskId);
    if (task == null) return;
    if (task.isActive) {
      task.cancelToken.cancel();
    }
    _clearTransferSpeed(taskId);
    transfers.removeWhere((t) => t.id == taskId);
    _transferCompleters.remove(taskId);
  }

  void clearFinishedTransfers() {
    final removedIds = transfers
        .where((t) => t.isFinished)
        .map((t) => t.id)
        .toList(growable: false);
    for (final id in removedIds) {
      _clearTransferSpeed(id);
      _transferCompleters.remove(id);
    }
    transfers.removeWhere((t) => t.isFinished);
  }

  Future<KoharuTransferTask?> retryTransfer(String taskId) async {
    final task = getTransfer(taskId);
    if (task == null) return null;
    final retryFn = task.onRetry;
    if (retryFn == null) return null;
    dismissTransfer(taskId);
    return retryFn();
  }

  Future<KoharuTransferTask?> createCopyForLockedTransfer(String taskId) async {
    final task = getTransfer(taskId);
    if (task == null) return null;
    final copyFn = task.onCreateCopy;
    if (copyFn == null) return null;
    dismissTransfer(taskId);
    return copyFn();
  }

  /// Starts sending [chapters] to Better Koharu asynchronously so the UI can
  /// either monitor progress in a dismissable dialog or run silently in the
  /// background while tracked in the Downloads sidebar and Active Downloads.
  KoharuTransferTask startSendChaptersTransfer({
    required String mangaTitle,
    required String mediaId,
    required List<Chapter> chapters,
    required String projectName,
    bool appendIfExists = true,
    bool? skipDuplicates,
    bool? openKoharuAfter,
    Source? remoteSource,
    String? poster,
    OfflineMedia? media,
    bool startInBackground = false,
  }) {
    final id =
        'koharu_send_${DateTime.now().millisecondsSinceEpoch}_${++_transferSeq}';
    final resolvedSource = remoteSource ??
        (Get.isRegistered<SourceController>()
            ? sourceController.activeMangaSource.value
            : null);
    final resolvedPoster = (poster?.trim().isNotEmpty ?? false)
        ? poster!.trim()
        : ((media?.poster?.trim().isNotEmpty ?? false)
            ? media!.poster!.trim()
            : (media?.cover?.trim().isNotEmpty == true
                ? media!.cover!.trim()
                : null));
    final chapterSummary = chapters.length == 1
        ? ((chapters.first.title?.trim().isNotEmpty ?? false)
            ? chapters.first.title!.trim()
            : 'Chapter ${chapters.first.formattedNumber}')
        : '${chapters.length} chapters';

    final chapterKeys = chapters
        .map((c) => koharuChapterKey(mangaTitle, c))
        .toSet()
        .toList(growable: false);

    final task = KoharuTransferTask(
      id: id,
      kind: KoharuTransferKind.sendToKoharu,
      mangaTitle: mangaTitle,
      mediaId: mediaId,
      projectName: projectName,
      subtitle: chapterSummary,
      poster: resolvedPoster,
      extensionName: resolvedSource?.name,
      chapterCount: chapters.length,
      chapterKeys: chapterKeys,
      status: KoharuTransferStatus.running,
      statusText: 'Preparing pages...',
      isBackgrounded: startInBackground,
    );

    task.onRetry = () async => startSendChaptersTransfer(
          mangaTitle: mangaTitle,
          mediaId: mediaId,
          chapters: chapters,
          projectName: projectName,
          appendIfExists: appendIfExists,
          skipDuplicates: skipDuplicates,
          openKoharuAfter: openKoharuAfter,
          remoteSource: resolvedSource,
          poster: resolvedPoster,
          media: media,
          startInBackground: true,
        );

    task.onCreateCopy = () async {
      final now = DateTime.now();
      final datedName = '$projectName (${now.month}-${now.day})';
      return startSendChaptersTransfer(
        mangaTitle: mangaTitle,
        mediaId: mediaId,
        chapters: chapters,
        projectName: datedName,
        appendIfExists: true,
        skipDuplicates: skipDuplicates,
        openKoharuAfter: openKoharuAfter,
        remoteSource: resolvedSource,
        poster: resolvedPoster,
        media: media,
        startInBackground: true,
      );
    };

    final completer = Completer<KoharuTransferTask>();
    _transferCompleters[id] = completer;
    transfers.insert(0, task);
    _transferSpeedTracker.markStarted(id);
    transferSpeedBytesPerSec[id] = 0.0;
    _ensureTransferSpeedTicker();

    unawaited(
      _executeSendTransfer(
        task: task,
        completer: completer,
        chapters: List<Chapter>.from(chapters),
        appendIfExists: appendIfExists,
        skipDuplicates: skipDuplicates,
        openKoharuAfter: openKoharuAfter,
        remoteSource: resolvedSource,
        media: media,
      ),
    );

    return task;
  }

  Future<void> _executeSendTransfer({
    required KoharuTransferTask task,
    required Completer<KoharuTransferTask> completer,
    required List<Chapter> chapters,
    required bool appendIfExists,
    required bool? skipDuplicates,
    required bool? openKoharuAfter,
    required Source? remoteSource,
    OfflineMedia? media,
  }) async {
    try {
      final downloadCtrl = Get.isRegistered<DownloadController>()
          ? Get.find<DownloadController>()
          : null;
      final result = await bridge.sendChaptersToKoharu(
        mangaTitle: task.mangaTitle,
        chapters: chapters,
        projectName: task.projectName,
        settings: settings.value,
        appendIfExists: appendIfExists,
        skipDuplicates:
            skipDuplicates ?? settings.value.skipDuplicatePagesOnSend,
        remoteSource: remoteSource,
        mediaId: task.mediaId,
        onChapterDownloaded: downloadCtrl == null
            ? null
            : ({
                required Chapter chapter,
                required List<String> downloadedPageFiles,
              }) =>
                downloadCtrl.saveExternalDownloadedChapter(
                  mangaTitle: task.mangaTitle,
                  chapter: chapter,
                  sourceImagePaths: downloadedPageFiles,
                  extensionName: remoteSource?.name ?? 'AnymeX',
                  media: media,
                  mediaId: task.mediaId,
                  poster: task.poster,
                ),
        cancelToken: task.cancelToken,
        onBytesDelta: (deltaBytes) {
          task.downloadedBytes += deltaBytes;
          final speed =
              _transferSpeedTracker.recordDeltaBytes(task.id, deltaBytes);
          task.speedBytesPerSec = speed;
          transferSpeedBytesPerSec[task.id] = speed;
          _ensureTransferSpeedTicker();
        },
        onProgress: (done, total, status) {
          task.statusText = status;
          task.completedUnits = done;
          task.totalUnits = total;
          task.progress = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
          transfers.refresh();
        },
      );

      await linkMangaToProject(task.mediaId, task.mangaTitle, result.projectName);
      if (chapters.length == 1) {
        await linkChapterToProject(
          task.mangaTitle,
          chapters.first,
          result.projectName,
        );
      }
      try {
        await Clipboard.setData(ClipboardData(text: result.projectName));
      } catch (_) {}
      await refreshAll();

      if (openKoharuAfter ?? settings.value.autoOpenKoharuOnSend) {
        await bridge.launchKoharu(
          settings.value,
          projectPath: result.projectPath,
        );
      }

      final summary = 'Sent ${result.addedPages} page(s) to "${result.projectName}"'
          '${result.skippedDuplicates > 0 ? ' (${result.skippedDuplicates} duplicate skipped)' : ''}.';
      task.status = KoharuTransferStatus.completed;
      task.statusText = 'Completed · ${result.addedPages} page(s)';
      task.progress = 1.0;
      task.speedBytesPerSec = 0.0;
      task.resultProjectPath = result.projectPath;
      task.resultSummary = summary;
      task.completedAt = DateTime.now();
      _clearTransferSpeed(task.id);
      transfers.refresh();
      successSnackBar(summary);
    } on KoharuTransferCancelledException {
      task.status = KoharuTransferStatus.cancelled;
      task.statusText = 'Cancelled';
      task.speedBytesPerSec = 0.0;
      task.completedAt = DateTime.now();
      _clearTransferSpeed(task.id);
      transfers.refresh();
      snackBar('Cancelled sending "${task.projectName}" to Better Koharu.');
    } on KoharuFfiException catch (e) {
      task.status = KoharuTransferStatus.failed;
      task.statusText = e.isProjectLocked
          ? 'Locked in Better Koharu'
          : 'Failed';
      task.errorMessage = e.message;
      task.isProjectLockedError = e.isProjectLocked;
      task.speedBytesPerSec = 0.0;
      task.completedAt = DateTime.now();
      _clearTransferSpeed(task.id);
      transfers.refresh();
      if (e.isProjectLocked) {
        if (task.isBackgrounded) {
          errorSnackBar(
            '"${task.projectName}" is open in Better Koharu — open Downloads to create a copy.',
          );
        }
      } else {
        errorSnackBar('Failed to send to Better Koharu: $e');
      }
    } catch (e) {
      task.status = KoharuTransferStatus.failed;
      task.statusText = 'Failed';
      task.errorMessage = e.toString();
      task.speedBytesPerSec = 0.0;
      task.completedAt = DateTime.now();
      _clearTransferSpeed(task.id);
      transfers.refresh();
      errorSnackBar('Failed to send to Better Koharu: $e');
    } finally {
      if (!completer.isCompleted) {
        completer.complete(task);
      }
    }
  }

  /// Starts syncing a translated `.khr` [project] to the Local Library in the
  /// background with live progress and cancellation support.
  KoharuTransferTask startSyncProjectTransfer({
    required KoharuProjectInfo project,
    bool startInBackground = false,
  }) {
    final id =
        'koharu_sync_${DateTime.now().millisecondsSinceEpoch}_${++_transferSeq}';
    final task = KoharuTransferTask(
      id: id,
      kind: KoharuTransferKind.syncToLocalLibrary,
      mangaTitle: project.name,
      mediaId: 'koharu::${project.documentId}',
      projectName: project.name,
      subtitle: '${project.pageCount} page(s)',
      poster: project.coverBlobPath,
      chapterCount: 1,
      status: KoharuTransferStatus.running,
      statusText: 'Rendering translated pages...',
      isBackgrounded: startInBackground,
    );

    task.onRetry = () async => startSyncProjectTransfer(
          project: project,
          startInBackground: true,
        );

    final completer = Completer<KoharuTransferTask>();
    _transferCompleters[id] = completer;
    transfers.insert(0, task);

    unawaited(_executeSyncTransfer(task: task, completer: completer, project: project));
    return task;
  }

  Future<void> _executeSyncTransfer({
    required KoharuTransferTask task,
    required Completer<KoharuTransferTask> completer,
    required KoharuProjectInfo project,
  }) async {
    try {
      final res = await syncService.syncProjectToLocalLibrary(
        project: project,
        settings: settings.value,
        fallbackFonts: fallbackFonts,
        cancelToken: task.cancelToken,
        onProgress: (done, total) {
          task.completedUnits = done;
          task.totalUnits = total;
          task.statusText = 'Rendering page $done/$total...';
          task.progress = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
          transfers.refresh();
        },
      );
      final summary =
          'Synced ${res.pageCount} pages to Local Library (${res.asCbz ? 'CBZ' : 'Folder'}).';
      task.status = KoharuTransferStatus.completed;
      task.statusText = 'Synced ${res.pageCount} page(s)';
      task.progress = 1.0;
      task.resultProjectPath = res.outputPath;
      task.resultSummary = summary;
      task.completedAt = DateTime.now();
      transfers.refresh();
      successSnackBar(summary);
    } on KoharuTransferCancelledException {
      task.status = KoharuTransferStatus.cancelled;
      task.statusText = 'Cancelled';
      task.completedAt = DateTime.now();
      transfers.refresh();
      snackBar('Cancelled syncing "${project.name}".');
    } catch (e) {
      task.status = KoharuTransferStatus.failed;
      task.statusText = 'Sync failed';
      task.errorMessage = e.toString();
      task.completedAt = DateTime.now();
      transfers.refresh();
      errorSnackBar('Sync failed: $e');
    } finally {
      if (!completer.isCompleted) {
        completer.complete(task);
      }
    }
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
