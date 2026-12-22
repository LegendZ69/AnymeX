import 'package:anymex/l10n/l10n_extension.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui';

import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/track.dart' as hive;
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/services/download_paths.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex/utils/media_downloader.dart';
import 'package:anymex/utils/download_isolate_pool.dart' as dl;
import 'package:anymex/utils/parallel_download_scheduler.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/screens/downloads/nested_screens/active_downloads/active_downloads.dart';
import 'package:anymex/database/isar_models/video.dart' as hive;
import 'package:anymex/models/Media/media.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:anymex/utils/language.dart';
import 'package:anymex/utils/background_service_handler.dart';
import 'package:anymex/controllers/services/torrent/torrent_service.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex/utils/notification.dart';

class DownloadController extends GetxController {
  final RxList<ActiveDownloadTask> activeTasks = <ActiveDownloadTask>[].obs;
  final RxList<ActiveMangaDownloadTask> activeMangaTasks =
      <ActiveMangaDownloadTask>[].obs;
  final RxList<DownloadedMediaSummary> downloadedMedia =
      <DownloadedMediaSummary>[].obs;
  final RxBool isInitialized = false.obs;

  final RxMap<String, DownloadedMediaMeta> mediaMetaCache =
      <String, DownloadedMediaMeta>{}.obs;
  final RxMap<String, DownloadedMangaMeta> mangaMetaCache =
      <String, DownloadedMangaMeta>{}.obs;

  final RxMap<String, double> taskSpeedBytesPerSec = <String, double>{}.obs;
  final DownloadSpeedTracker _speedTracker = DownloadSpeedTracker();
  final Map<String, double> _lastSpeedProgress = {};
  Timer? _speedTicker;
  Timer? _indexResyncTimer;
  final Map<String, Future<void>> _fileLocks = {};
  Future<void>? _activeResync;
  bool _resyncQueued = false;

  @visibleForTesting
  String? rootDirOverride;

  @visibleForTesting
  String? stateDirOverride;

  static const Set<String> _mangaImageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.avif',
    '.bmp',
    '.jfif',
  };

  void _ensureSpeedTickerRunning() {
    if (_speedTicker?.isActive ?? false) return;
    _speedTicker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      _refreshLiveSpeeds();
    });
  }

  void _refreshLiveSpeeds() {
    final snapshots = _speedTracker.snapshotAll();
    bool changed = false;
    for (final entry in snapshots.entries) {
      final prev = taskSpeedBytesPerSec[entry.key];
      if (prev == null || (prev - entry.value).abs() > 1.0 ||
          (prev > 0 && entry.value == 0.0)) {
        taskSpeedBytesPerSec[entry.key] = entry.value;
        changed = true;
      }
    }
    if (changed) {
      taskSpeedBytesPerSec.refresh();
    }
    _stopSpeedTickerIfIdle();
  }

  void _stopSpeedTickerIfIdle() {
    final hasActive = activeTasks.any((t) =>
            t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.fetchingServer) ||
        activeMangaTasks.any((t) =>
            t.status == MangaDownloadStatus.downloading ||
            t.status == MangaDownloadStatus.fetchingPages);
    if (!hasActive && _speedTracker.trackedTaskIds.isEmpty) {
      _speedTicker?.cancel();
      _speedTicker = null;
    }
  }

  void _markSpeedStarted(String taskId) {
    _speedTracker.markStarted(taskId);
    _lastSpeedProgress.remove(taskId);
    taskSpeedBytesPerSec[taskId] = 0.0;
    _ensureSpeedTickerRunning();
  }

  void _updateSpeed(String taskId, double progress,
      {int? bytes, required bool isManga}) {
    double speed;
    if (bytes != null && bytes >= 0) {
      speed = _speedTracker.recordTotalBytes(taskId, bytes);
    } else {
      final lastProg = _lastSpeedProgress[taskId];
      if (lastProg != null && progress > lastProg) {
        final estimatedTotal =
            isManga ? (25.0 * 1024 * 1024) : (180.0 * 1024 * 1024);
        final deltaBytes = ((progress - lastProg) * estimatedTotal).round();
        speed = _speedTracker.recordDeltaBytes(taskId, deltaBytes);
      } else {
        speed = _speedTracker.getSpeed(taskId);
      }
    }
    _lastSpeedProgress[taskId] = progress;
    taskSpeedBytesPerSec[taskId] = speed;
    _ensureSpeedTickerRunning();
  }

  void _clearSpeed(String taskId) {
    _speedTracker.clear(taskId);
    _lastSpeedProgress.remove(taskId);
    taskSpeedBytesPerSec.remove(taskId);
    _stopSpeedTickerIfIdle();
  }

  double getTaskSpeed(String taskId) {
    // Reading taskSpeedBytesPerSec subscribes GetX Obx listeners to live ticks.
    final cached = taskSpeedBytesPerSec[taskId];
    if (!_speedTracker.hasTask(taskId)) return 0.0;
    return cached ?? _speedTracker.getSpeed(taskId);
  }

  double get totalActiveSpeed {
    var sum = 0.0;
    for (final task in activeTasks) {
      if (task.status == DownloadStatus.downloading) {
        sum += getTaskSpeed(task.taskId);
      }
    }
    for (final task in activeMangaTasks) {
      if (task.status == MangaDownloadStatus.downloading ||
          task.status == MangaDownloadStatus.fetchingPages) {
        sum += getTaskSpeed(task.taskId);
      }
    }
    return sum;
  }

  double getSeriesSpeed({
    required String mediaTitle,
    required String extensionName,
    required bool isManga,
  }) {
    final sTitle = MediaDownloader.sanitizePathSegment(mediaTitle).toLowerCase();
    final sExt = MediaDownloader.sanitizePathSegment(extensionName).toLowerCase();
    var sum = 0.0;
    if (isManga) {
      for (final task in activeMangaTasks) {
        if ((task.status == MangaDownloadStatus.downloading ||
                task.status == MangaDownloadStatus.fetchingPages) &&
            task.mediaTitle.toLowerCase() == sTitle &&
            (task.extensionName.toLowerCase() == sExt ||
                task.extensionName.toLowerCase() == 'anymex' ||
                sExt == 'anymex')) {
          sum += getTaskSpeed(task.taskId);
        }
      }
    } else {
      for (final task in activeTasks) {
        if (task.status == DownloadStatus.downloading &&
            task.mediaTitle.toLowerCase() == sTitle &&
            (task.extensionName.toLowerCase() == sExt ||
                task.extensionName.toLowerCase() == 'anymex' ||
                sExt == 'anymex')) {
          sum += getTaskSpeed(task.taskId);
        }
      }
    }
    return sum;
  }

  int get activeDownloadingCount {
    final animeActive = activeTasks
        .where((t) =>
            t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.fetchingServer)
        .length;
    final mangaActive = activeMangaTasks
        .where((t) =>
            t.status == MangaDownloadStatus.downloading ||
            t.status == MangaDownloadStatus.fetchingPages)
        .length;
    return animeActive + mangaActive;
  }

  int get activeSeriesDownloadingCount {
    final keys = <String>{};
    for (final t in activeTasks) {
      if (t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.fetchingServer) {
        keys.add('anime::${_seriesKey(t.extensionName, t.mediaTitle)}');
      }
    }
    for (final t in activeMangaTasks) {
      if (t.status == MangaDownloadStatus.downloading ||
          t.status == MangaDownloadStatus.fetchingPages) {
        keys.add('manga::${_seriesKey(t.extensionName, t.mediaTitle)}');
      }
    }
    return keys.length;
  }

  static String formatSpeed(double bytesPerSec) {
    return DownloadSpeedTracker.formatSpeed(
      bytesPerSec,
      zeroLabel: Get.context?.l10n.zeroKbPerSec ?? '0 KB/s',
    );
  }

  static String formatBytes(int bytes) =>
      DownloadSpeedTracker.formatBytes(bytes);

  Future<T> _withFileLock<T>(String key, Future<T> Function() action) {
    final prev = _fileLocks[key] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = prev.catchError((_) {}).then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _fileLocks[key] = next;
    next.whenComplete(() {
      if (identical(_fileLocks[key], next)) {
        _fileLocks.remove(key);
      }
    });
    return completer.future;
  }

  Future<void> _atomicWriteFile(File file, String content) async {
    await file.parent.create(recursive: true);
    final tmp = File(
        '${file.path}.tmp.${DateTime.now().microsecondsSinceEpoch}_${Random().nextInt(9999)}');
    try {
      await tmp.writeAsString(content, flush: true);
      if (await file.exists()) {
        try {
          await tmp.rename(file.path);
          return;
        } catch (_) {
          await file.delete();
        }
      }
      await tmp.rename(file.path);
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  void _scheduleIndexResync() {
    _indexResyncTimer?.cancel();
    _indexResyncTimer = Timer(const Duration(seconds: 2), () {
      unawaited(_loadIndex());
    });
  }

  String _cacheKey(String ext, String title) =>
      '${MediaDownloader.sanitizePathSegment(ext).toLowerCase()}_${MediaDownloader.sanitizePathSegment(title).toLowerCase()}';

  Set<String> _titleKeyVariants(String? title, {String? folderName, OfflineMedia? media}) {
    final variants = <String>{};
    void addVariant(String? raw) {
      if (raw == null) return;
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return;
      variants.add(trimmed);
      final sanitized = MediaDownloader.sanitizePathSegment(trimmed);
      if (sanitized.isNotEmpty) variants.add(sanitized);
      final truncated = DownloadPaths.sanitizeSegment(trimmed);
      if (truncated.isNotEmpty) variants.add(truncated);
    }

    addVariant(title);
    addVariant(folderName);
    addVariant(media?.name);
    return variants;
  }

  void _cacheMediaMeta(
    String ext,
    DownloadedMediaMeta meta, {
    String? title,
    String? folderName,
  }) {
    final variants =
        _titleKeyVariants(title, folderName: folderName, media: meta.media);
    for (final v in variants) {
      mediaMetaCache[_cacheKey(ext, v)] = meta;
    }
  }

  void _cacheMangaMeta(
    String ext,
    DownloadedMangaMeta meta, {
    String? title,
    String? folderName,
  }) {
    final variants =
        _titleKeyVariants(title, folderName: folderName, media: meta.media);
    for (final v in variants) {
      mangaMetaCache[_cacheKey(ext, v)] = meta;
    }
  }

  DownloadedMediaMeta? getCachedMediaMeta(
    String ext,
    String title, {
    String? folderName,
    String? mediaId,
  }) {
    final variants = _titleKeyVariants(title, folderName: folderName);
    DownloadedMediaMeta? emptyFallback;
    for (final v in variants) {
      final direct = mediaMetaCache[_cacheKey(ext, v)];
      if (direct != null) {
        if (direct.episodes.isNotEmpty) return direct;
        emptyFallback ??= direct;
      }
      final unified = mediaMetaCache[_cacheKey('AnymeX', v)];
      if (unified != null) {
        if (unified.episodes.isNotEmpty) return unified;
        emptyFallback ??= unified;
      }
    }
    final normalizedMediaId = mediaId?.trim() ?? '';
    final suffixes = variants
        .map((v) => '_${MediaDownloader.sanitizePathSegment(v).toLowerCase()}')
        .toSet();
    final sanitizedTitles = variants
        .map((v) => MediaDownloader.sanitizePathSegment(v).toLowerCase())
        .toSet();
    for (final entry in mediaMetaCache.entries) {
      final matchesKey = suffixes.any((s) => entry.key.endsWith(s));
      final matchesId = normalizedMediaId.isNotEmpty &&
          entry.value.media?.mediaId?.trim() == normalizedMediaId;
      final metaName = entry.value.media?.name;
      final matchesMetaName = metaName != null &&
          sanitizedTitles
              .contains(MediaDownloader.sanitizePathSegment(metaName).toLowerCase());
      if (matchesKey || matchesId || matchesMetaName) {
        if (entry.value.episodes.isNotEmpty) return entry.value;
        emptyFallback ??= entry.value;
      }
    }
    return emptyFallback;
  }

  DownloadedMangaMeta? getCachedMangaMeta(
    String ext,
    String title, {
    String? folderName,
    String? mediaId,
  }) {
    final variants = _titleKeyVariants(title, folderName: folderName);
    DownloadedMangaMeta? emptyFallback;
    for (final v in variants) {
      final direct = mangaMetaCache[_cacheKey(ext, v)];
      if (direct != null) {
        if (direct.chapters.isNotEmpty) return direct;
        emptyFallback ??= direct;
      }
      final unified = mangaMetaCache[_cacheKey('AnymeX', v)];
      if (unified != null) {
        if (unified.chapters.isNotEmpty) return unified;
        emptyFallback ??= unified;
      }
    }
    final normalizedMediaId = mediaId?.trim() ?? '';
    final suffixes = variants
        .map((v) => '_${MediaDownloader.sanitizePathSegment(v).toLowerCase()}')
        .toSet();
    final sanitizedTitles = variants
        .map((v) => MediaDownloader.sanitizePathSegment(v).toLowerCase())
        .toSet();
    for (final entry in mangaMetaCache.entries) {
      final matchesKey = suffixes.any((s) => entry.key.endsWith(s));
      final matchesId = normalizedMediaId.isNotEmpty &&
          entry.value.media?.mediaId?.trim() == normalizedMediaId;
      final metaName = entry.value.media?.name;
      final matchesMetaName = metaName != null &&
          sanitizedTitles
              .contains(MediaDownloader.sanitizePathSegment(metaName).toLowerCase());
      if (matchesKey || matchesId || matchesMetaName) {
        if (entry.value.chapters.isNotEmpty) return entry.value;
        emptyFallback ??= entry.value;
      }
    }
    return emptyFallback;
  }

  Future<DownloadedMediaMeta?> ensureMediaMetaLoaded(
    String ext,
    String title, {
    String? mediaId,
  }) async {
    final cached = getCachedMediaMeta(ext, title, mediaId: mediaId);
    if (cached != null) return cached;
    final direct = await getMediaMeta(ext, title);
    if (direct != null || mediaId == null || mediaId.trim().isEmpty) {
      return direct;
    }
    return await _loadMediaMeta(ext, title, mediaId: mediaId);
  }

  Future<DownloadedMangaMeta?> ensureMangaMetaLoaded(
    String ext,
    String title, {
    String? mediaId,
  }) async {
    final cached = getCachedMangaMeta(ext, title, mediaId: mediaId);
    if (cached != null) return cached;
    final direct = await getMangaMeta(ext, title);
    if (direct != null || mediaId == null || mediaId.trim().isEmpty) {
      return direct;
    }
    return await _loadMangaMeta(ext, title, mediaId: mediaId);
  }

  DownloadItemState getEpisodeState(
    String ext,
    String title,
    String epNumber,
    Map<String, String> sortMap,
  ) {
    if (isEpisodeDownloaded(ext, title, epNumber, sortMap)) {
      return const DownloadItemState(status: DownloadItemStatus.downloaded);
    }
    final active = getActiveEpisodeTask(
      ext: ext,
      title: title,
      epNumber: epNumber,
      sortMap: sortMap,
    );
    if (active != null) {
      if (active.status == DownloadStatus.downloading) {
        return DownloadItemState(
          status: DownloadItemStatus.downloading,
          progress: active.progress,
          taskId: active.taskId,
        );
      }
      if (active.status == DownloadStatus.failed) {
        return DownloadItemState(
          status: DownloadItemStatus.failed,
          progress: active.progress,
          taskId: active.taskId,
          errorMessage: active.errorMessage,
        );
      }
      return DownloadItemState(
        status: DownloadItemStatus.queued,
        progress: active.progress,
        taskId: active.taskId,
      );
    }
    return const DownloadItemState(status: DownloadItemStatus.notDownloaded);
  }

  static bool _isRemoteChapterLink(String? link) {
    if (link == null) return false;
    final trimmed = link.trim();
    if (trimmed.isEmpty) return false;
    // Local paths created by orphan folder recovery look like /Users/... or C:\...
    if (trimmed.startsWith('/') && FileSystemEntity.typeSync(trimmed) != FileSystemEntityType.notFound) {
      return false;
    }
    if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(trimmed)) return false;
    return true;
  }

  static bool chaptersMatch(
    Chapter candidate, {
    double? number,
    String? link,
    String? title,
  }) {
    if (_isRemoteChapterLink(candidate.link) && _isRemoteChapterLink(link)) {
      return candidate.link!.trim() == link!.trim();
    }
    final candTitle =
        ActiveMangaDownloadTask.cleanChapterTitle(candidate.title).toLowerCase();
    final targetTitle =
        ActiveMangaDownloadTask.cleanChapterTitle(title).toLowerCase();
    if (candTitle.isNotEmpty && targetTitle.isNotEmpty) {
      if (candTitle == targetTitle) {
        return true;
      }
      // If both have distinct meaningful titles (e.g. "第1話 -1" vs "第1話 -2"),
      // do not falsely match them just because their parsed numbers are equal.
      final candNum = candidate.number;
      final isCandGeneric = candNum != null &&
          RegExp(
            r'^(?:ch\.?|chapter)\s*' +
                RegExp.escape('${candNum % 1 == 0 ? candNum.toInt() : candNum}') +
                r'$',
          ).hasMatch(candTitle);
      final isTargetGeneric = number != null &&
          RegExp(
            r'^(?:ch\.?|chapter)\s*' +
                RegExp.escape('${number % 1 == 0 ? number.toInt() : number}') +
                r'$',
          ).hasMatch(targetTitle);
      if (!isCandGeneric && !isTargetGeneric) {
        return false;
      }
    }
    return candidate.number == number;
  }

  DownloadItemState getChapterState(
    String ext,
    String title,
    double? chapterNum, {
    String? chapterLink,
    String? chapterTitle,
    String? mediaId,
  }) {
    if (isChapterDownloaded(
      ext,
      title,
      chapterNum,
      chapterLink: chapterLink,
      chapterTitle: chapterTitle,
      mediaId: mediaId,
    )) {
      return const DownloadItemState(status: DownloadItemStatus.downloaded);
    }
    final active = getActiveMangaTask(
      ext: ext,
      title: title,
      chapterNum: chapterNum,
      chapterLink: chapterLink,
      chapterTitle: chapterTitle,
    );
    if (active != null) {
      if (active.status == MangaDownloadStatus.downloading) {
        return DownloadItemState(
          status: DownloadItemStatus.downloading,
          progress: active.progress,
          taskId: active.taskId,
        );
      }
      if (active.status == MangaDownloadStatus.failed) {
        return DownloadItemState(
          status: DownloadItemStatus.failed,
          progress: active.progress,
          taskId: active.taskId,
          errorMessage: active.errorMessage,
        );
      }
      return DownloadItemState(
        status: DownloadItemStatus.queued,
        progress: active.progress,
        taskId: active.taskId,
      );
    }
    return const DownloadItemState(status: DownloadItemStatus.notDownloaded);
  }

  bool isEpisodeDownloaded(
    String ext,
    String title,
    String epNumber,
    Map<String, String> sortMap,
  ) {
    final eps = getDownloadedEpisodes(ext, title);
    return eps.any(
      (e) => e.number == epNumber && _mapsEqual(e.sortMap, sortMap),
    );
  }

  bool isChapterDownloaded(
    String ext,
    String title,
    double? chapterNum, {
    String? chapterLink,
    String? chapterTitle,
    String? mediaId,
  }) {
    final chs = getDownloadedChapters(ext, title, mediaId: mediaId);
    return chs.any(
      (c) => chaptersMatch(
        c.chapter,
        number: chapterNum,
        link: chapterLink,
        title: chapterTitle,
      ),
    );
  }

  static Source? findMatchingSource(
      List<Source> sources, String extensionName) {
    for (final s in sources) {
      final formatted = (s.lang ?? '').isNotEmpty
          ? '${s.name ?? ''} (${completeLanguageName(s.lang!)})'
          : (s.name ?? '');
      if (MediaDownloader.sanitizePathSegment(formatted).toLowerCase() ==
          extensionName.toLowerCase()) {
        return s;
      }
    }
    for (final s in sources) {
      final codeFormat = (s.lang ?? '').isNotEmpty
          ? '${s.name ?? ''} (${s.lang})'
          : (s.name ?? '');
      if (MediaDownloader.sanitizePathSegment(codeFormat).toLowerCase() ==
          extensionName.toLowerCase()) {
        return s;
      }
    }
    for (final s in sources) {
      if (MediaDownloader.sanitizePathSegment(s.name ?? '').toLowerCase() ==
          extensionName.toLowerCase()) {
        return s;
      }
    }
    return sources.firstWhereOrNull((s) => extensionName
        .toLowerCase()
        .startsWith(
            MediaDownloader.sanitizePathSegment(s.name ?? '').toLowerCase()));
  }

  ActiveDownloadTask? getActiveEpisodeTask({
    required String ext,
    required String title,
    required String epNumber,
    required Map<String, String> sortMap,
  }) {
    final sExt = MediaDownloader.sanitizePathSegment(ext).toLowerCase();
    final sTitle = MediaDownloader.sanitizePathSegment(title).toLowerCase();
    return activeTasks.firstWhereOrNull(
      (t) =>
          t.mediaTitle.toLowerCase() == sTitle &&
          (t.extensionName.toLowerCase() == sExt ||
              t.extensionName.toLowerCase() == 'anymex') &&
          t.episode.number == epNumber &&
          _mapsEqual(t.episode.sortMap, sortMap) &&
          t.status != DownloadStatus.completed &&
          t.status != DownloadStatus.cancelled,
    );
  }

  ActiveMangaDownloadTask? getActiveMangaTask({
    required String ext,
    required String title,
    required double? chapterNum,
    String? chapterLink,
    String? chapterTitle,
  }) {
    final sExt = MediaDownloader.sanitizePathSegment(ext).toLowerCase();
    final sTitle = MediaDownloader.sanitizePathSegment(title).toLowerCase();
    return activeMangaTasks.firstWhereOrNull(
      (t) =>
          t.mediaTitle.toLowerCase() == sTitle &&
          (t.extensionName.toLowerCase() == sExt ||
              t.extensionName.toLowerCase() == 'anymex') &&
          chaptersMatch(
            t.chapter,
            number: chapterNum,
            link: chapterLink,
            title: chapterTitle,
          ) &&
          t.status != MangaDownloadStatus.completed &&
          t.status != MangaDownloadStatus.cancelled,
    );
  }

  List<DownloadedEpisodeMeta> getDownloadedEpisodes(
    String ext,
    String title, {
    String? mediaId,
  }) {
    return getCachedMediaMeta(ext, title, mediaId: mediaId)?.episodes ?? [];
  }

  List<DownloadedChapterMeta> getDownloadedChapters(
    String ext,
    String title, {
    String? mediaId,
  }) {
    return getCachedMangaMeta(ext, title, mediaId: mediaId)?.chapters ?? [];
  }

  static OfflineMedia createOfflineMediaFromTracker(Media media) {
    return media.toOfflineMedia();
  }

  final ParallelSeriesScheduler<_ScrapeRequest> _animeScheduler =
      ParallelSeriesScheduler<_ScrapeRequest>();
  final ParallelSeriesScheduler<_MangaScrapeRequest> _mangaScheduler =
      ParallelSeriesScheduler<_MangaScrapeRequest>();
  final Map<String, String> _scrapeTokens = {};
  int _activeAnimeScrapes = 0;
  final List<String> _activeFileTasks = [];
  SendPort? _bgSendPort;

  final Map<String, DateTime> _lastProgressUpdate = {};
  static const _progressThrottleMs = 200;
  bool _receivePortListening = false;

  String _seriesKey(String ext, String title) =>
      '${MediaDownloader.sanitizePathSegment(ext).toLowerCase()}::${MediaDownloader.sanitizePathSegment(title).toLowerCase()}';

  int get _configuredConcurrentDownloads => (Get.isRegistered<Settings>()
          ? Get.find<Settings>().concurrentDownloads.value
          : DownloadKeys.concurrentDownloads.get<int>(6))
      .clamp(1, 20);

  int get _configuredParallelSeries => (Get.isRegistered<Settings>()
          ? Get.find<Settings>().parallelSeries.value
          : DownloadKeys.parallelSeries.get<int>(3))
      .clamp(1, 10);

  int get _configuredParallelPages => (Get.isRegistered<Settings>()
          ? Get.find<Settings>().parallelPages.value
          : DownloadKeys.parallelPages.get<int>(6))
      .clamp(1, 16);

  int get _configuredHlsParallelSegments => (Get.isRegistered<Settings>()
          ? Get.find<Settings>().hlsParallelSegments.value
          : DownloadKeys.hlsParallelSegments.get<int>(6))
      .clamp(1, 16);

  int get _configuredDownloadChunks => (Get.isRegistered<Settings>()
          ? Get.find<Settings>().downloadChunks.value
          : DownloadKeys.downloadChunks.get<int>(4))
      .clamp(1, 8);

  void _syncIsolatePoolSize() {
    final base = _configuredConcurrentDownloads;
    final bothActive =
        (_animeScheduler.runningCount > 0 || _animeScheduler.pendingCount > 0) &&
            (_mangaScheduler.runningCount > 0 ||
                _mangaScheduler.pendingCount > 0);
    final desired = (bothActive ? base * 2 : base)
        .clamp(1, dl.DownloadIsolatePool.maxPoolSize);
    unawaited(MediaDownloader.resizeIsolatePool(desired));
  }

  @override
  void onInit() {
    super.onInit();
    _initialize();
  }

  @override
  void onClose() {
    _speedTicker?.cancel();
    _indexResyncTimer?.cancel();
    super.onClose();
  }

  Future<void> _initialize() async {
    final concurrency = _configuredConcurrentDownloads;
    await MediaDownloader.initializeIsolatePool(poolSize: concurrency);

    await _loadIndex();
    await _loadActiveTasks();
    await _loadMangaActiveTasks();

    final settings = Get.find<Settings>();
    ever(settings.concurrentDownloads, (val) {
      _syncIsolatePoolSize();
      _processScrapeQueue();
      _processMangaScrapeQueue();
    });

    ever(settings.parallelSeries, (val) {
      _syncIsolatePoolSize();
      _processScrapeQueue();
      _processMangaScrapeQueue();
    });

    ever(settings.downloadPath, (val) async {
      await _loadIndex();
      activeTasks.clear();
      await _loadActiveTasks();
      activeMangaTasks.clear();
      await _loadMangaActiveTasks();
    });

    final sourceController = Get.find<SourceController>();

    _initForegroundTask();

    ever(sourceController.installedMangaExtensions, (_) {
      _resumePendingMangaTasks(sourceController);
    });

    Future.delayed(const Duration(seconds: 3), () async {
      bool isRunning = false;
      if (Platform.isAndroid || Platform.isIOS) {
        isRunning = await FlutterForegroundTask.isRunningService;
      }

      if (!isRunning) {
        for (final task in activeTasks) {
          if (task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.queued) {
            final source = findMatchingSource(
              sourceController.installedExtensions,
              task.extensionName,
            );
            if (source != null) {
              _animeScheduler.enqueue(
                taskId: task.taskId,
                seriesKey: _seriesKey(task.extensionName, task.mediaTitle),
                payload: _ScrapeRequest(
                  task: task,
                  source: source,
                  preferredQuality: task.videoQuality,
                ),
              );
            } else if (task.videoUrl.isNotEmpty) {
              if (_animeScheduler.markRunning(
                taskId: task.taskId,
                seriesKey: _seriesKey(task.extensionName, task.mediaTitle),
              )) {
                _runEpisodeDownload(task: task);
              }
            }
          }
        }
        _processScrapeQueue();
        _resumePendingMangaTasks(sourceController);
      }
    });

    // If extensions loaded but a persisted manga task still has no matching
    // installed source after startup settles, mark it failed instead of leaving
    // it spinning forever at 0%.
    Future.delayed(const Duration(seconds: 25), () {
      if (sourceController.installedMangaExtensions.isEmpty) return;
      bool changed = false;
      for (final task in activeMangaTasks) {
        if (_mangaScheduler.containsTask(task.taskId)) continue;
        if (task.status == MangaDownloadStatus.downloading ||
            task.status == MangaDownloadStatus.queued ||
            task.status == MangaDownloadStatus.fetchingPages) {
          final source = findMatchingSource(
              sourceController.installedMangaExtensions, task.extensionName);
          if (source != null) {
            _queueMangaChapterRun(task: task, source: source);
          } else {
            task.status = MangaDownloadStatus.failed;
            task.errorMessage =
                'Extension "${task.extensionName}" is not installed';
            changed = true;
          }
        }
      }
      if (changed) {
        activeMangaTasks.refresh();
        _saveMangaActiveTasks();
      }
    });

    isInitialized.value = true;
  }

  void _resumePendingMangaTasks(SourceController sourceController) {
    if (sourceController.installedMangaExtensions.isEmpty) return;
    bool enqueuedAny = false;
    for (final task in activeMangaTasks) {
      if (_mangaScheduler.containsTask(task.taskId)) continue;
      if (task.status == MangaDownloadStatus.downloading ||
          task.status == MangaDownloadStatus.queued ||
          task.status == MangaDownloadStatus.fetchingPages) {
        final source = findMatchingSource(
            sourceController.installedMangaExtensions, task.extensionName);
        if (source != null) {
          _queueMangaChapterRun(
            task: task,
            source: source,
            deferDispatch: true,
          );
          enqueuedAny = true;
        }
      }
    }
    if (enqueuedAny) {
      _processMangaScrapeQueue();
    }
  }

  void _initForegroundTask() {
    if (!Platform.isAndroid && !Platform.isIOS) return;

    final ctx = Get.context;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'anymex_downloads',
        channelName: ctx?.l10n.anymexDownloads ?? 'AnymeX Downloads',
        channelDescription: ctx?.l10n.persistentBackgroundDownloadingService ??
            'Persistent background downloading service',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: true,
        playSound: false,
      ),
      foregroundTaskOptions: const ForegroundTaskOptions(
        interval: 1000,
        isOnceEvent: false,
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );

    _bgSendPort = IsolateNameServer.lookupPortByName('anymex_bg_port');
    if (_bgSendPort != null) {
      _sendToBackground({'type': 'GET_STATUS'});
      _sendToBackground({'type': 'UI_READY'});
    }
    _attachReceivePortListener();
  }

  void _attachReceivePortListener() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    if (_receivePortListening) return;
    final port = FlutterForegroundTask.receivePort;
    if (port == null) return;
    port.listen(_onForegroundReceiveData);
    _receivePortListening = true;
  }

  Future<void> _startBackgroundServiceIfNotRunning() async {
    if (!Platform.isAndroid) return;
    if (!await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.startService(
        notificationTitle: Get.context!.l10n.anymexDownloads,
        notificationText: Get.context!.l10n.startingBackgroundService,
        callback: startBackgroundService,
      );
    }
    _attachReceivePortListener();
  }

  void _onForegroundReceiveData(dynamic data) {
    if (data is SendPort) {
      _bgSendPort = data;
      _processPendingPayloads();
      return;
    }
    if (data is String) {
      try {
        final payload = jsonDecode(data) as Map<String, dynamic>;
        final type = payload['type'];
        final taskId = payload['taskId'];
        if (type == 'TASK_UPDATE') {
          final task = activeTasks.firstWhereOrNull((t) => t.taskId == taskId);
          if (task != null) {
            final statusStr = payload['status'] as String;
            final prog = (payload['progress'] as num).toDouble();
            final isTerminal =
                statusStr == 'completed' || statusStr == 'failed';

            if (statusStr == 'downloading') {
              task.status = DownloadStatus.downloading;
              _updateSpeed(taskId, prog,
                  bytes: payload['bytes'] as int?, isManga: false);
            } else if (statusStr == 'completed') {
              task.status = DownloadStatus.completed;
              task.filePath = payload['filePath'] as String?;
              _clearSpeed(taskId);
            } else if (statusStr == 'failed') {
              task.status = DownloadStatus.failed;
              task.errorMessage = payload['errorMessage'] as String?;
              _clearSpeed(taskId);
            }
            task.progress = prog;

            if (isTerminal) {
              _clearSpeed(taskId);
              _lastProgressUpdate.remove(taskId);
              activeTasks.refresh();
              _saveActiveTasks();
              if (statusStr == 'completed') {
                _activeFileTasks.remove(taskId);
                _animeScheduler.markFinished(taskId);
                _onForegroundTaskFinished(task);
                _processScrapeQueue();
                _processMangaScrapeQueue();
              } else if (statusStr == 'failed') {
                _activeFileTasks.remove(taskId);
                _animeScheduler.markFinished(taskId);
                _processScrapeQueue();
              }
            } else {
              final now = DateTime.now();
              final last = _lastProgressUpdate[taskId];
              if (last == null ||
                  now.difference(last).inMilliseconds > _progressThrottleMs) {
                _lastProgressUpdate[taskId] = now;
                activeTasks.refresh();
              }
            }
          }
        } else if (type == 'MANGA_TASK_UPDATE') {
          final task =
              activeMangaTasks.firstWhereOrNull((t) => t.taskId == taskId);
          if (task != null) {
            final statusStr = payload['status'] as String;
            final prog = (payload['progress'] as num).toDouble();
            final isTerminal =
                statusStr == 'completed' || statusStr == 'failed';

            if (statusStr == 'downloading') {
              task.status = MangaDownloadStatus.downloading;
              final donePages = payload['completedPages'] as int?;
              final allPages = payload['totalPages'] as int?;
              final dlBytes = payload['bytes'] as int?;
              if (donePages != null) task.completedPages = donePages;
              if (allPages != null) task.totalPages = allPages;
              if (dlBytes != null) task.downloadedBytes = dlBytes;
              _updateSpeed(taskId, prog, bytes: dlBytes, isManga: true);
            } else if (statusStr == 'completed') {
              task.status = MangaDownloadStatus.completed;
              _clearSpeed(taskId);
            } else if (statusStr == 'failed') {
              task.status = MangaDownloadStatus.failed;
              task.errorMessage = payload['errorMessage'] as String?;
              _clearSpeed(taskId);
            }
            task.progress = prog;

            if (isTerminal) {
              _clearSpeed(taskId);
              _lastProgressUpdate.remove(taskId);
              activeMangaTasks.refresh();
              _saveMangaActiveTasks();
              if (statusStr == 'completed') {
                _onForegroundMangaTaskFinished(
                    task, payload['pageCount'] as int);
              }
            } else {
              final now = DateTime.now();
              final last = _lastProgressUpdate[taskId];
              if (last == null ||
                  now.difference(last).inMilliseconds > _progressThrottleMs) {
                _lastProgressUpdate[taskId] = now;
                activeMangaTasks.refresh();
              }
            }
          }
        } else if (type == 'NOTIFICATION_TAPPED') {
          _handleNotificationTap();
        } else if (type == 'SERVICE_STOPPING') {
          // The task handler shuts itself down when downloads drain. Drop the
          // dead port so the next download transparently restarts the service.
          _bgSendPort = null;
        }
      } catch (e) {
        debugPrint(e.toString());
      }
    }
  }

  void _handleNotificationTap() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (Get.currentRoute != '/ActiveDownloads') {
        navigate(() => const ActiveDownloads());
      }
    });
  }

  Future<void> _onForegroundTaskFinished(ActiveDownloadTask task) async {
    final fileName = MediaDownloader.buildFileName(
      episodeNumber: task.episode.number,
      sortMap: task.episode.sortMap,
      url: task.videoUrl,
    );
    await _writeEpisodeMeta(task, fileName);
    final mediaDir = await _getMediaDirPath(
      task.mediaTitle,
      task.extensionName,
      mediaType: 'Anime',
      mediaId: task.media?.mediaId,
    );
    await _updateGlobalSummary(
      title: task.media?.name ?? task.mediaTitle,
      poster: task.media?.poster ?? task.media?.cover,
      extensionName: task.extensionName,
      folderName: p.basename(mediaDir),
      mediaType: 'Anime',
    );
    _scheduleIndexResync();
    _notifyDownloadComplete(
      title: task.mediaTitle,
      subtitle: Get.context?.l10n.episode2(task.episode.number.toString()) ??
          'Episode ${task.episode.number}',
      posterUrl: task.media?.poster ?? task.media?.cover,
      isManga: false,
      mediaId: task.media?.id.toString(),
      episodeOrChapter: task.episode.number,
    );
  }

  Future<void> _onForegroundMangaTaskFinished(
      ActiveMangaDownloadTask task, int pageCount,
      {String? chapterDirPath}) async {
    final mediaDir = await _getMangaMediaDirPath(
      task.mediaTitle,
      task.extensionName,
      mediaId: task.media?.mediaId,
    );
    final resolvedChapterPath = chapterDirPath ??
        task.chapterDirPath ??
        p.join(
          mediaDir,
          MediaDownloader.sanitizePathSegment(task.chapterFolderName),
        );
    final chapterDir = Directory(resolvedChapterPath);
    await _writeChapterMeta(task, chapterDir.path, pageCount);
    await _updateGlobalSummary(
      title: task.media?.name ?? task.mediaTitle,
      poster: task.media?.poster ?? task.media?.cover,
      extensionName: task.extensionName,
      folderName: p.basename(mediaDir),
      mediaType: 'Manga',
    );
    _scheduleIndexResync();
    _notifyDownloadComplete(
      title: task.mediaTitle,
      subtitle: task.chapterDisplay,
      posterUrl: task.media?.poster ?? task.media?.cover,
      isManga: true,
      mediaId: task.media?.id.toString(),
      episodeOrChapter: task.chapter.number?.toString(),
    );
  }

  void _notifyDownloadComplete({
    required String title,
    required String subtitle,
    String? posterUrl,
    required bool isManga,
    String? mediaId,
    String? episodeOrChapter,
  }) {
    final enabled = KvHelper.get<bool>('download_notifications_enabled',
        defaultVal: true);
    if (!enabled) return;
    NotificationService.instance.showRichNotification(
      id: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title: Get.context?.l10n.downloadCompleted ?? 'Download Completed',
      body: '$title - $subtitle',
      imageUrl: posterUrl,
      channelId: 'downloads',
      payload: jsonEncode({
        'type': 'download_complete',
        'is_manga': isManga,
        'media_id': mediaId,
        'title': title,
        'number': episodeOrChapter,
      }),
    );
  }

  final List<String> _pendingPayloads = [];
  Timer? _pendingSendRetry;

  void _processPendingPayloads() {
    for (var p in _pendingPayloads) {
      _bgSendPort?.send(p);
    }
    _pendingPayloads.clear();
  }

  void _sendToBackground(Map<String, dynamic> payload) {
    if (Platform.isIOS) return;
    final str = jsonEncode(payload);
    if (_bgSendPort == null) {
      _pendingPayloads.add(str);
      _startBackgroundServiceIfNotRunning();
      _schedulePendingSendRetry();
    } else {
      _bgSendPort?.send(str);
    }
  }

  /// Keeps queued payloads from getting stuck when the service is mid-restart
  /// (e.g. the task handler stopped itself right as a new download started).
  void _schedulePendingSendRetry() {
    if (_pendingSendRetry?.isActive ?? false) return;
    var attempts = 0;
    _pendingSendRetry =
        Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (_pendingPayloads.isEmpty || attempts++ >= 20) {
        timer.cancel();
        return;
      }
      if (_bgSendPort != null) {
        _processPendingPayloads();
        timer.cancel();
        return;
      }
      await _startBackgroundServiceIfNotRunning();
    });
  }

  Future<void> _onTaskFinished(ActiveDownloadTask task, String fileName) async {
    await _writeEpisodeMeta(task, fileName);
    final mediaDir = await _getMediaDirPath(
      task.mediaTitle,
      task.extensionName,
      mediaType: 'Anime',
      mediaId: task.media?.mediaId,
    );
    await _updateGlobalSummary(
      title: task.media?.name ?? task.mediaTitle,
      poster: task.media?.poster ?? task.media?.cover,
      extensionName: task.extensionName,
      folderName: p.basename(mediaDir),
      mediaType: 'Anime',
    );
    _scheduleIndexResync();
    _saveActiveTasks();
    _notifyDownloadComplete(
      title: task.mediaTitle,
      subtitle: Get.context?.l10n.episode2(task.episode.number.toString()) ??
          'Episode ${task.episode.number}',
      posterUrl: task.media?.poster ?? task.media?.cover,
      isManga: false,
      mediaId: task.media?.id.toString(),
      episodeOrChapter: task.episode.number,
    );
  }

  Future<void> _saveActiveTasks() async {
    try {
      final root = await _getRootDir();
      final file = await _getStateFile(
        'active_tasks.json',
        rootPath: root.path,
      );
      await _withFileLock(file.path, () async {
        final json = activeTasks
            .where((t) =>
                t.status != DownloadStatus.completed &&
                t.status != DownloadStatus.failed &&
                t.status != DownloadStatus.cancelled)
            .map((t) => t.toJson())
            .toList();
        await _atomicWriteFile(file, jsonEncode(json));
      });
    } catch (e) {
      debugPrint('Error saving active tasks: $e');
    }
  }

  Future<void> _saveMangaActiveTasks() async {
    try {
      final root = await _getRootDir();
      final file = await _getStateFile(
        'active_manga_tasks.json',
        rootPath: root.path,
      );
      await _withFileLock(file.path, () async {
        final json = activeMangaTasks
            .where((t) =>
                t.status != MangaDownloadStatus.completed &&
                t.status != MangaDownloadStatus.failed &&
                t.status != MangaDownloadStatus.cancelled)
            .map((t) => t.toJson())
            .toList();
        await _atomicWriteFile(file, jsonEncode(json));
      });
    } catch (e) {
      debugPrint('Error saving manga active tasks: $e');
    }
  }

  Future<void> _loadActiveTasks() async {
    try {
      final root = await _getRootDir();
      final file = await _getStateFile(
        'active_tasks.json',
        rootPath: root.path,
      );
      if (!await file.exists()) return;

      final raw = jsonDecode(await file.readAsString()) as List;
      final tasks = raw.map((e) => ActiveDownloadTask.fromJson(e)).toList();
      for (final t in tasks) {
        if (t.filePath != null && t.filePath!.isNotEmpty) {
          t.filePath = DownloadPaths.toAbsolutePath(t.filePath!, root.path);
        }
        if (t.subtitles != null) {
          t.subtitles = t.subtitles!
              .map((sub) => sub.file != null && sub.file!.isNotEmpty
                  ? hive.Track(
                      file: DownloadPaths.toAbsolutePath(sub.file!, root.path),
                      label: sub.label,
                    )
                  : sub)
              .toList();
        }
      }
      activeTasks.addAll(tasks);
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  Future<void> _loadMangaActiveTasks() async {
    try {
      final root = await _getRootDir();
      final file = await _getStateFile(
        'active_manga_tasks.json',
        rootPath: root.path,
      );
      if (!await file.exists()) return;

      final raw = jsonDecode(await file.readAsString()) as List;
      final tasks =
          raw.map((e) => ActiveMangaDownloadTask.fromJson(e)).toList();
      activeMangaTasks.addAll(tasks);
    } catch (e) {
      debugPrint(e.toString());
    }
  }

  Future<List<hive.Video>> fetchServersForEpisode(Source source, Episode ep,
      {String? passedToken,
      String? preferredQuality,
      Duration timeout = const Duration(seconds: 20)}) async {
    final deEpisode = DEpisode(
      episodeNumber: ep.number,
      url: ep.link,
      sortMap: ep.sortMap.isEmpty ? null : ep.sortMap,
    );

    final token = passedToken ??
        'dl_scrape_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(9999)}';
    final methods = source.methods;

    final videoStream = methods.getVideoListStream(
      deEpisode,
      parameters: SourceParams(cancelToken: token),
    );

    if (videoStream != null) {
      final videos = <hive.Video>[];
      try {
        await videoStream.timeout(timeout).forEach((v) {
          final next = hive.Video.fromVideo(v);
          final alreadyExists = videos.any(
            (existing) =>
                existing.quality == next.quality &&
                existing.originalUrl == next.originalUrl,
          );
          if (!alreadyExists) {
            videos.add(next);
            if (preferredQuality != null && next.quality == preferredQuality) {
              throw _EarlyExitException();
            }
          }
        });
      } on _EarlyExitException {
        //
      } on TimeoutException {
        debugPrint('[DownloadController] fetchServersForEpisode timed out');
      }
      return videos;
    } else {
      final videoList = await methods
          .getVideoList(
            deEpisode,
            parameters: SourceParams(cancelToken: token),
          )
          .timeout(timeout, onTimeout: () => []);
      return videoList.map((v) => hive.Video.fromVideo(v)).toList();
    }
  }

  Future<void> enqueueDownloadBatch({
    required List<Episode> episodes,
    required Source source,
    required OfflineMedia media,
    required String preferredQuality,
    String? firstEpisodeVideoUrl,
    Map<String, String>? firstEpisodeHeaders,
    List<hive.Track>? firstEpisodeSubtitles,
    bool isFromMetadataPage = true,
  }) async {
    final mediaTitle = media.name ?? 'Unknown';
    final sanitizedTitle = MediaDownloader.sanitizePathSegment(mediaTitle);
    final isFromMetadata = isFromMetadataPage ||
        (media.mediaId != null && media.mediaId!.isNotEmpty);
    final extName = isFromMetadata
        ? 'AnymeX'
        : ((source.lang ?? '').isNotEmpty
            ? '${source.name ?? 'unknown'} (${completeLanguageName(source.lang!)})'
            : (source.name ?? 'unknown'));
    final sanitizedExt = MediaDownloader.sanitizePathSegment(extName);

    await setMediaMeta(sanitizedExt, sanitizedTitle, media, mediaType: 'Anime');

    for (int i = 0; i < episodes.length; i++) {
      final ep = episodes[i];
      _enqueueEpisode(
        episode: ep,
        source: source,
        sanitizedTitle: sanitizedTitle,
        sanitizedExt: sanitizedExt,
        preferredQuality: preferredQuality,
        videoUrl: i == 0 ? firstEpisodeVideoUrl : null,
        videoHeaders: i == 0 ? firstEpisodeHeaders : null,
        videoSubtitles: i == 0 ? firstEpisodeSubtitles : null,
        media: media,
        deferDispatch: true,
      );
    }
    _saveActiveTasks();
    _processScrapeQueue();
  }

  void _enqueueEpisode({
    required Episode episode,
    required Source source,
    required String sanitizedTitle,
    required String sanitizedExt,
    required String preferredQuality,
    String? videoUrl,
    Map<String, String>? videoHeaders,
    List<hive.Track>? videoSubtitles,
    required OfflineMedia media,
    bool deferDispatch = false,
  }) {
    final alreadyActive = activeTasks.any((t) =>
        t.mediaTitle.toLowerCase() == sanitizedTitle.toLowerCase() &&
        t.extensionName.toLowerCase() == sanitizedExt.toLowerCase() &&
        t.episode.number == episode.number &&
        _mapsEqual(t.episode.sortMap, episode.sortMap) &&
        t.status != DownloadStatus.failed &&
        t.status != DownloadStatus.completed &&
        t.status != DownloadStatus.cancelled);
    if (alreadyActive) return;

    activeTasks.removeWhere((t) =>
        t.mediaTitle.toLowerCase() == sanitizedTitle.toLowerCase() &&
        t.extensionName.toLowerCase() == sanitizedExt.toLowerCase() &&
        t.episode.number == episode.number &&
        _mapsEqual(t.episode.sortMap, episode.sortMap) &&
        t.status == DownloadStatus.failed);

    final taskId = MediaDownloader.buildTaskId(
      extensionName: sanitizedExt,
      mediaTitle: sanitizedTitle,
      episodeNumber: episode.number,
      sortMap: episode.sortMap,
    );

    final placeholder = ActiveDownloadTask(
      taskId: taskId,
      mediaTitle: sanitizedTitle,
      extensionName: sanitizedExt,
      episode: episode,
      videoUrl: videoUrl ?? '',
      videoQuality: preferredQuality,
      linkType: VideoLinkType.unknown,
      status: DownloadStatus.queued,
      videoHeaders: videoHeaders,
      subtitles: videoSubtitles,
      media: media,
    );

    activeTasks.add(placeholder);
    _animeScheduler.enqueue(
      taskId: taskId,
      seriesKey: _seriesKey(sanitizedExt, sanitizedTitle),
      payload: _ScrapeRequest(
        task: placeholder,
        source: source,
        preferredQuality: preferredQuality,
      ),
    );
    if (!deferDispatch) {
      _saveActiveTasks();
      _processScrapeQueue();
    }
  }

  void _processScrapeQueue() {
    if (_animeScheduler.pendingCount == 0) return;

    final maxConcurrent = _configuredConcurrentDownloads;
    final maxSeries = _configuredParallelSeries;
    final maxConcurrentScrapes = maxConcurrent.clamp(1, 4);
    _syncIsolatePoolSize();

    final batch = _animeScheduler.takeNextBatch(
      maxConcurrentTasks: maxConcurrent,
      maxParallelSeries: maxSeries,
      shouldDrop: (req) =>
          req.task.status == DownloadStatus.cancelled ||
          req.task.status == DownloadStatus.paused,
      canStart: (req) =>
          req.task.videoUrl.isNotEmpty ||
          _activeAnimeScrapes < maxConcurrentScrapes,
    );

    for (final request in batch) {
      _runEpisodeDownload(
        task: request.task,
        source: request.source,
        preferredQuality: request.preferredQuality,
      );
    }
  }

  Future<void> _runEpisodeDownload({
    required ActiveDownloadTask task,
    Source? source,
    String? preferredQuality,
  }) async {
    final seriesKey = _seriesKey(task.extensionName, task.mediaTitle);
    _animeScheduler.markRunning(taskId: task.taskId, seriesKey: seriesKey);

    String? torrentHash;
    bool countedScrape = false;
    try {
      if (task.status == DownloadStatus.paused ||
          task.status == DownloadStatus.cancelled ||
          task.status == DownloadStatus.awaitingServerSelection) {
        return;
      }

      hive.Video? chosenVideo;
      if (task.videoUrl.isEmpty) {
        if (source == null) {
          task.status = DownloadStatus.failed;
          task.errorMessage = Get.context?.l10n.sourceNotFoundResumingScrape ??
              'Source not found';
          return;
        }

        _activeAnimeScrapes++;
        countedScrape = true;
        task.status = DownloadStatus.fetchingServer;
        activeTasks.refresh();
        _saveActiveTasks();
        _updateNotification();

        final token =
            'dl_scrape_${task.taskId}_${DateTime.now().millisecondsSinceEpoch}';
        _scrapeTokens[task.taskId] = token;

        late List<hive.Video> videos;
        try {
          videos = await fetchServersForEpisode(
            source,
            task.episode,
            passedToken: token,
            preferredQuality: preferredQuality,
            timeout: const Duration(seconds: 20),
          );
        } finally {
          if (countedScrape) {
            _activeAnimeScrapes = (_activeAnimeScrapes - 1).clamp(0, 100);
            countedScrape = false;
          }
          _scrapeTokens.remove(task.taskId);
        }

        if (task.status == DownloadStatus.paused ||
            task.status == DownloadStatus.cancelled) {
          return;
        }

        if (videos.isEmpty) {
          task.status = DownloadStatus.awaitingServerSelection;
          task.errorMessage = Get.context?.l10n.noServersFoundSelectManually ??
              'No servers found. Select manually.';
          task.availableServers = [];
          return;
        }

        task.availableServers = videos;

        final qualityLabels = videos.map((v) => v.quality ?? '').toList();
        final bestLabel = MediaDownloader.pickBestMatchingVideo(
            qualityLabels, preferredQuality ?? '720p');

        if (bestLabel.isEmpty) {
          task.status = DownloadStatus.awaitingServerSelection;
          task.errorMessage = Get.context?.l10n
                  .noServerMatchedSelectManually(preferredQuality ?? '720p') ??
              'No server matched ${preferredQuality ?? '720p'}';
          return;
        }

        chosenVideo = videos.firstWhereOrNull((v) => v.quality == bestLabel) ??
            videos.first;
        task.videoUrl = chosenVideo.url ?? chosenVideo.originalUrl ?? '';
        task.videoHeaders ??= {};
        task.videoHeaders!.addAll(chosenVideo.headers ?? {});
        task.subtitles ??= chosenVideo.subtitles;
      }

      if (task.videoUrl.isEmpty) {
        task.status = DownloadStatus.failed;
        task.errorMessage =
            Get.context?.l10n.emptyVideoUrl ?? 'Empty video URL';
        return;
      }

      if (isTorrentUrl(task.videoUrl)) {
        final torrAddon = await TorrentService.instance.acquireDownload();
        final info = await torrAddon.addForDownload(
          url: task.videoUrl,
          title: task.mediaTitle,
        );
        torrentHash = info.hash;
        final file = TorrentService.pickStreamableFile(
          info,
          episode: task.episode.number,
        );
        if (file == null) {
          throw Exception('No streamable video file found in torrent');
        }
        task.videoUrl = torrAddon.fileUrl(info.hash, file.id).toString();
      }

      final linkType = detectLinkType(task.videoUrl);

      task.status = DownloadStatus.downloading;
      task.downloadedBytes = 0;
      task.totalBytes = 0;
      _markSpeedStarted(task.taskId);
      activeTasks.refresh();
      _saveActiveTasks();
      _updateNotification();

      final isHls = linkType == VideoLinkType.hls;
      final fileName = MediaDownloader.buildFileName(
        episodeNumber: task.episode.number,
        sortMap: task.episode.sortMap,
        url: task.videoUrl,
        isHls: isHls,
      );

      final fullDirPath = await _getMediaDirPath(
        task.mediaTitle,
        task.extensionName,
        mediaType: 'Anime',
        mediaId: task.media?.mediaId,
      );

      final mDownloader = MediaDownloader(
        taskId: task.taskId,
        itemType: ItemType.anime,
        pageUrls: isHls
            ? null
            : [
                dl.PageUrl(
                  url: task.videoUrl,
                  headers: chosenVideo?.headers ?? task.videoHeaders,
                  fileName: p.join(fullDirPath, fileName),
                )
              ],
        subtitles: task.subtitles,
        subDownloadDir: fullDirPath,
        m3u8Url: isHls ? task.videoUrl : null,
        videoFileName: fileName,
        headers: chosenVideo?.headers ?? task.videoHeaders,
        concurrentDownloads: _configuredHlsParallelSegments,
        chunkCount: _configuredDownloadChunks,
        episodeNumber: task.episode.number,
      );

      final subFolder =
          p.join(fullDirPath, 'Episode_${task.episode.number}_subs');
      final localSubs = task.subtitles?.map((s) {
        final rawFile = s.file ?? '';
        if (rawFile.isNotEmpty && !rawFile.startsWith('http')) {
          return hive.Track(file: rawFile, label: s.label);
        }
        final ext = MediaDownloader.getSubtitleExtension(rawFile);
        final safeName = MediaDownloader.sanitizePathSegment('${s.label}$ext');
        return hive.Track(
          file: p.join(subFolder, safeName),
          label: s.label,
        );
      }).toList();
      task.subtitles = localSubs;

      _activeFileTasks.add(task.taskId);

      await mDownloader.download((progress) {
        if (task.status == DownloadStatus.paused ||
            task.status == DownloadStatus.cancelled) {
          return;
        }
        if (progress.total > 0) {
          task.progress = (progress.completed / progress.total).clamp(0.0, 1.0);
        }
        if (progress.bytes != null) {
          task.downloadedBytes = progress.bytes!;
        }
        if (!isHls && progress.total > 0) {
          task.totalBytes = progress.total;
        }
        task.status = DownloadStatus.downloading;
        _updateSpeed(task.taskId, task.progress,
            bytes: progress.bytes, isManga: false);
        final now = DateTime.now();
        final last = _lastProgressUpdate[task.taskId];
        if (last == null ||
            now.difference(last).inMilliseconds > _progressThrottleMs) {
          _lastProgressUpdate[task.taskId] = now;
          activeTasks.refresh();
          _updateNotification();
        }
      });

      if (task.status == DownloadStatus.paused ||
          task.status == DownloadStatus.cancelled) {
        return;
      }

      _clearSpeed(task.taskId);
      _lastProgressUpdate.remove(task.taskId);
      task.status = DownloadStatus.completed;
      task.filePath = p.join(fullDirPath, fileName);
      task.progress = 1.0;
      await _onTaskFinished(task, fileName);
    } catch (e) {
      if (task.status != DownloadStatus.paused &&
          task.status != DownloadStatus.cancelled) {
        task.status = DownloadStatus.failed;
        task.errorMessage = _formatDownloadError(e);
      }
    } finally {
      if (countedScrape) {
        _activeAnimeScrapes = (_activeAnimeScrapes - 1).clamp(0, 100);
      }
      _clearSpeed(task.taskId);
      _lastProgressUpdate.remove(task.taskId);
      _activeFileTasks.remove(task.taskId);
      _animeScheduler.markFinished(task.taskId);
      if (torrentHash != null) {
        await TorrentService.instance.releaseDownload(torrentHash);
      }
      activeTasks.refresh();
      _saveActiveTasks();
      _updateNotification();
      _processScrapeQueue();
    }
  }

  void _updateNotification() {
    final downloading = activeTasks
        .where((t) => t.status == DownloadStatus.downloading)
        .toList();
    final queued = activeTasks
        .where((t) =>
            t.status == DownloadStatus.queued ||
            t.status == DownloadStatus.fetchingServer ||
            t.status == DownloadStatus.awaitingServerSelection)
        .length;
    if (downloading.isEmpty && queued == 0) {
      _sendToBackground({
        'type': 'UPDATE_NOTIFICATION',
        'title': Get.context?.l10n.anymexDownloads ?? 'AnymeX Downloads',
        'text': Get.context?.l10n.allDownloadsComplete ?? 'All downloads complete',
      });
      return;
    }
    final active = downloading.isNotEmpty ? downloading.first : null;
    final title = active != null
        ? (Get.context?.l10n
                .mediaTitleEp(active.mediaTitle, active.episode.number) ??
            '${active.mediaTitle} · Ep ${active.episode.number}')
        : (Get.context?.l10n.anymexDownloads ?? 'AnymeX Downloads');
    final pct =
        active != null ? '${(active.progress * 100).toStringAsFixed(0)}%' : '';
    final speed = totalActiveSpeed;
    final text = [
      if (pct.isNotEmpty) pct,
      if (speed > 0) formatSpeed(speed),
      if (downloading.length > 1) '${downloading.length} active',
      if (queued > 0) '$queued queued',
    ].join(' · ');
    _sendToBackground({
      'type': 'UPDATE_NOTIFICATION',
      'title': title,
      'text': text.isNotEmpty
          ? text
          : (Get.context?.l10n.downloading ?? 'Downloading'),
    });
  }

  Future<void> enqueueMangaDownloadBatch({
    required List<Chapter> chapters,
    required Source source,
    required OfflineMedia media,
    bool isFromMetadataPage = true,
  }) async {
    final mediaTitle = media.name ?? 'Unknown';
    final sanitizedTitle = MediaDownloader.sanitizePathSegment(mediaTitle);
    final isFromMetadata = isFromMetadataPage ||
        (media.mediaId != null && media.mediaId!.isNotEmpty);
    final extName = isFromMetadata
        ? 'AnymeX'
        : ((source.lang ?? '').isNotEmpty
            ? '${source.name ?? 'unknown'} (${completeLanguageName(source.lang!)})'
            : (source.name ?? 'unknown'));
    final sanitizedExt = MediaDownloader.sanitizePathSegment(extName);

    await setMediaMeta(sanitizedExt, sanitizedTitle, media, mediaType: 'Manga');

    for (final chapter in chapters) {
      _enqueueMangaChapter(
        chapter: chapter,
        source: source,
        sanitizedTitle: sanitizedTitle,
        sanitizedExt: sanitizedExt,
        media: media,
        deferDispatch: true,
      );
    }
    _saveMangaActiveTasks();
    _processMangaScrapeQueue();
  }

  /// Fetches chapter lists for multiple manga series concurrently and enqueues
  /// their chapters into the fair parallel series scheduler immediately as each
  /// series resolves.
  Future<({int queuedSeries, int queuedChapters, int failedSeries})>
      enqueueMangaSeriesBatch({
    required List<({DMedia media, Source source})> items,
    bool skipDownloaded = true,
  }) async {
    if (items.isEmpty) {
      return (queuedSeries: 0, queuedChapters: 0, failedSeries: 0);
    }

    int queuedSeries = 0;
    int queuedChapters = 0;
    int failedSeries = 0;

    final pending = List<({DMedia media, Source source})>.from(items);
    final workerCount = _configuredParallelSeries.clamp(2, 6).clamp(1, pending.length);

    Future<void> worker() async {
      while (pending.isNotEmpty) {
        final item = pending.removeAt(0);
        try {
          final detail = await item.source.methods.getDetail(item.media);
          final chapters = DEpisodeToChapter(
            detail.episodes?.reversed.toList() ?? [],
            item.media.title ?? '',
          );
          if (chapters.isEmpty) {
            failedSeries++;
            continue;
          }
          final extName = (item.source.lang ?? '').isNotEmpty
              ? '${item.source.name ?? 'unknown'} (${completeLanguageName(item.source.lang!)})'
              : (item.source.name ?? 'unknown');
          final title = item.media.title ?? 'Unknown';
          await ensureMangaMetaLoaded(extName, title);
          final toQueue = skipDownloaded
              ? chapters
                  .where((ch) => !isChapterDownloaded(
                        extName,
                        title,
                        ch.number,
                        chapterLink: ch.link,
                        chapterTitle: ch.title,
                      ))
                  .toList()
              : chapters;
          if (toQueue.isEmpty) continue;

          await enqueueMangaDownloadBatch(
            chapters: toQueue,
            source: item.source,
            media: OfflineMedia(
              name: item.media.title,
              poster: item.media.cover,
              cover: item.media.cover,
            ),
            isFromMetadataPage: false,
          );
          queuedSeries++;
          queuedChapters += toQueue.length;
        } catch (e) {
          debugPrint(
              'DownloadController: failed to queue series "${item.media.title}": $e');
          failedSeries++;
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    return (
      queuedSeries: queuedSeries,
      queuedChapters: queuedChapters,
      failedSeries: failedSeries,
    );
  }

  void _enqueueMangaChapter({
    required Chapter chapter,
    required Source source,
    required String sanitizedTitle,
    required String sanitizedExt,
    required OfflineMedia media,
    bool deferDispatch = false,
  }) {
    final alreadyActive = activeMangaTasks.any((t) =>
        t.mediaTitle.toLowerCase() == sanitizedTitle.toLowerCase() &&
        t.extensionName.toLowerCase() == sanitizedExt.toLowerCase() &&
        chaptersMatch(
          t.chapter,
          number: chapter.number,
          link: chapter.link,
          title: chapter.title,
        ) &&
        t.status != MangaDownloadStatus.failed &&
        t.status != MangaDownloadStatus.completed &&
        t.status != MangaDownloadStatus.cancelled);
    if (alreadyActive) return;

    activeMangaTasks.removeWhere((t) =>
        t.mediaTitle.toLowerCase() == sanitizedTitle.toLowerCase() &&
        t.extensionName.toLowerCase() == sanitizedExt.toLowerCase() &&
        chaptersMatch(
          t.chapter,
          number: chapter.number,
          link: chapter.link,
          title: chapter.title,
        ) &&
        t.status == MangaDownloadStatus.failed);

    final chapterNum = chapter.number?.toString() ?? '0';
    final taskId =
        'manga_${sanitizedExt}_${sanitizedTitle}_ch${chapterNum}_${DateTime.now().millisecondsSinceEpoch % 100000}_${Random().nextInt(9999)}';

    final task = ActiveMangaDownloadTask(
      taskId: taskId,
      mediaTitle: sanitizedTitle,
      extensionName: sanitizedExt,
      chapter: chapter,
      status: MangaDownloadStatus.queued,
      media: media,
    );

    activeMangaTasks.add(task);
    _queueMangaChapterRun(
      task: task,
      source: source,
      deferDispatch: deferDispatch,
    );
    if (!deferDispatch) {
      _saveMangaActiveTasks();
    }
  }

  void _queueMangaChapterRun({
    required ActiveMangaDownloadTask task,
    required Source source,
    bool forceCookieSync = false,
    bool deferDispatch = false,
  }) {
    final added = _mangaScheduler.enqueue(
      taskId: task.taskId,
      seriesKey: _seriesKey(task.extensionName, task.mediaTitle),
      payload: _MangaScrapeRequest(
        task: task,
        source: source,
        forceCookieSync: forceCookieSync,
      ),
    );
    if (added && !deferDispatch) {
      _processMangaScrapeQueue();
    }
  }

  void _processMangaScrapeQueue() {
    if (_mangaScheduler.pendingCount == 0) return;

    final maxConcurrent = _configuredConcurrentDownloads;
    final maxSeries = _configuredParallelSeries;
    _syncIsolatePoolSize();

    final batch = _mangaScheduler.takeNextBatch(
      maxConcurrentTasks: maxConcurrent,
      maxParallelSeries: maxSeries,
      shouldDrop: (req) =>
          req.task.status == MangaDownloadStatus.cancelled ||
          req.task.status == MangaDownloadStatus.paused,
    );

    for (final request in batch) {
      _runChapterDownload(
        task: request.task,
        source: request.source,
        forceCookieSync: request.forceCookieSync,
      );
    }
  }

  Future<Directory> _resolveChapterDirForChapter(
    String mediaDir, {
    required String extensionName,
    required String mediaTitle,
    required Chapter chapter,
    String? excludeTaskId,
    String? mediaId,
  }) async {
    final existingChapters =
        getDownloadedChapters(extensionName, mediaTitle, mediaId: mediaId);
    final normalizedMediaDir = p.normalize(mediaDir);
    for (final existing in existingChapters) {
      if (chaptersMatch(
            existing.chapter,
            number: chapter.number,
            link: chapter.link,
            title: chapter.title,
          ) &&
          existing.imageDir.isNotEmpty &&
          p.isWithin(normalizedMediaDir, p.normalize(existing.imageDir))) {
        return Directory(existing.imageDir);
      }
    }

    final defaultFolder = MediaDownloader.sanitizePathSegment(
      ActiveMangaDownloadTask.buildChapterFolderName(chapter),
    );
    final candidatePath = p.join(mediaDir, defaultFolder);

    // Check if another chapter (with a different link) already claimed this folder.
    final occupiedByOther = existingChapters.any(
      (c) =>
          p.normalize(c.imageDir) == p.normalize(candidatePath) &&
          !chaptersMatch(
            c.chapter,
            number: chapter.number,
            link: chapter.link,
            title: chapter.title,
          ),
    );
    final claimedByActive = activeMangaTasks.any(
      (t) =>
          (excludeTaskId == null || t.taskId != excludeTaskId) &&
          t.chapterDirPath != null &&
          p.normalize(t.chapterDirPath!) == p.normalize(candidatePath) &&
          !chaptersMatch(
            t.chapter,
            number: chapter.number,
            link: chapter.link,
            title: chapter.title,
          ),
    );

    if (occupiedByOther || claimedByActive) {
      final disambiguated = MediaDownloader.sanitizePathSegment(
        ActiveMangaDownloadTask.buildChapterFolderName(
          chapter,
          disambiguateWithLink: true,
        ),
      );
      return Directory(p.join(mediaDir, disambiguated));
    }
    return Directory(candidatePath);
  }

  Future<Directory> _resolveChapterDir(
    String mediaDir,
    ActiveMangaDownloadTask task,
  ) =>
      _resolveChapterDirForChapter(
        mediaDir,
        extensionName: task.extensionName,
        mediaTitle: task.mediaTitle,
        chapter: task.chapter,
        excludeTaskId: task.taskId,
        mediaId: task.media?.mediaId,
      );

  String _formatDownloadError(Object error) {
    var msg = error.toString().trim();
    for (final prefix in const [
      'MediaDownloaderException: Download failed (',
      'DownloadPoolException: ',
      'Exception: ',
    ]) {
      if (msg.startsWith(prefix)) {
        msg = msg.substring(prefix.length);
        if (prefix.endsWith('(') && msg.endsWith(')')) {
          msg = msg.substring(0, msg.length - 1);
        }
      }
    }
    return msg.trim();
  }

  bool _looksLikeExpiredOrAuthError(Object error) {
    final msg = _formatDownloadError(error);
    return msg.contains('HTTP 401') ||
        msg.contains('HTTP 403') ||
        msg.contains('HTTP 404') ||
        msg.contains('HTTP 410') ||
        msg.contains('HTML');
  }

  Future<void> _runChapterDownload({
    required ActiveMangaDownloadTask task,
    required Source source,
    bool forceCookieSync = false,
  }) async {
    _mangaScheduler.markRunning(
      taskId: task.taskId,
      seriesKey: _seriesKey(task.extensionName, task.mediaTitle),
    );
    Directory? createdChapterDir;
    try {
      if (task.status == MangaDownloadStatus.cancelled ||
          task.status == MangaDownloadStatus.paused) {
        return;
      }
      task.errorMessage = null;
      task.status = MangaDownloadStatus.fetchingPages;
      activeMangaTasks.refresh();

      final chapterUrl = task.chapter.link;
      if (chapterUrl == null || chapterUrl.isEmpty) {
        task.status = MangaDownloadStatus.failed;
        task.errorMessage =
            Get.context?.l10n.chapterHasNoUrl ?? 'Chapter has no URL';
        if (Get.context != null) {
          snackBar(Get.context!.l10n
              .downloadFailedHasNoUrl(task.chapterDisplay.toString()));
        }
        activeMangaTasks.refresh();
        return;
      }

      final mediaDir = await _getMangaMediaDirPath(
        task.mediaTitle,
        task.extensionName,
        mediaId: task.media?.mediaId,
      );
      final chapterDir = await _resolveChapterDir(mediaDir, task);
      task.chapterDirPath = chapterDir.path;

      int totalPageCount = 0;

      for (var pageListAttempt = 0; pageListAttempt < 2; pageListAttempt++) {
        if (task.status == MangaDownloadStatus.cancelled ||
            task.status == MangaDownloadStatus.paused) {
          return;
        }

        // Ensure any login/Cloudflare cookies stored in the built-in WebView
        // (including sessions persisted from earlier launches) are synced into
        // the runtime bridge before fetching pages.
        if (Get.isRegistered<NetworkManager>()) {
          await Get.find<NetworkManager>().syncWebViewCookiesForUrl(
            source.baseUrl,
            force: forceCookieSync || pageListAttempt > 0,
          );
        }

        task.status = MangaDownloadStatus.fetchingPages;
        activeMangaTasks.refresh();

        final pages = await source.methods.getPageList(
          DEpisode(
            episodeNumber: task.chapter.number?.toString() ?? '1',
            name: task.chapter.title,
            url: chapterUrl,
          ),
        );

        if (task.status == MangaDownloadStatus.cancelled ||
            task.status == MangaDownloadStatus.paused) {
          return;
        }

        if (pages.isEmpty) {
          task.status = MangaDownloadStatus.failed;
          task.errorMessage = Get.context?.l10n.noPagesFoundForChapter ??
              'No pages found for chapter';
          if (Get.context != null) {
            snackBar(Get.context!.l10n
                .downloadFailedNoPagesFoundFor(task.chapterDisplay.toString()));
          }
          activeMangaTasks.refresh();
          return;
        }

        totalPageCount = pages.length;
        task.totalPages = totalPageCount;
        task.completedPages = 0;
        task.downloadedBytes = 0;
        task.status = MangaDownloadStatus.downloading;
        _markSpeedStarted(task.taskId);
        activeMangaTasks.refresh();

        await chapterDir.create(recursive: true);
        createdChapterDir = chapterDir;

        final pageUrls = pages.asMap().entries.map((entry) {
          final idx = entry.key;
          final page = entry.value;
          final ext = _imageExtension(page.url);
          final fileName = 'page_${(idx + 1).toString().padLeft(3, '0')}$ext';
          final Map<String, String> rawHeaders =
              page.headers?.map((k, v) => MapEntry(k, v.toString())) ?? {};
          final headers =
              getPageImageHeaders(rawHeaders, source.baseUrl, page.url);
          return dl.PageUrl(
            url: page.url,
            headers: headers,
            fileName: p.join(chapterDir.path, fileName),
          );
        }).toList();

        var completedInAttempt = 0;
        final mDownloader = MediaDownloader(
          taskId: task.taskId,
          itemType: ItemType.manga,
          pageUrls: pageUrls,
          concurrentDownloads: _configuredParallelPages,
          skipExistingValid: forceCookieSync || pageListAttempt > 0,
        );

        try {
          await mDownloader.download((progress) {
            if (task.status == MangaDownloadStatus.cancelled ||
                task.status == MangaDownloadStatus.paused) {
              return;
            }
            completedInAttempt = progress.completed;
            task.completedPages = progress.completed;
            task.totalPages = progress.total;
            if (progress.bytes != null) {
              task.downloadedBytes = progress.bytes!;
            }
            task.progress = progress.total > 0
                ? (progress.completed / progress.total).clamp(0.0, 1.0)
                : 0.0;
            _updateSpeed(task.taskId, task.progress,
                bytes: progress.bytes, isManga: true);
            final now = DateTime.now();
            final last = _lastProgressUpdate[task.taskId];
            if (last == null ||
                now.difference(last).inMilliseconds > _progressThrottleMs) {
              _lastProgressUpdate[task.taskId] = now;
              activeMangaTasks.refresh();
            }
          });
          break;
        } catch (downloadErr) {
          if (task.status == MangaDownloadStatus.cancelled ||
              task.status == MangaDownloadStatus.paused) {
            return;
          }
          final canRefreshSignedUrls = pageListAttempt == 0 &&
              completedInAttempt > 0 &&
              _looksLikeExpiredOrAuthError(downloadErr);
          if (canRefreshSignedUrls) {
            continue;
          }
          rethrow;
        }
      }

      if (task.status == MangaDownloadStatus.cancelled ||
          task.status == MangaDownloadStatus.paused) {
        return;
      }

      _clearSpeed(task.taskId);
      _lastProgressUpdate.remove(task.taskId);
      task.status = MangaDownloadStatus.completed;
      task.completedPages = totalPageCount;
      task.totalPages = totalPageCount;
      task.progress = 1.0;
      await _onForegroundMangaTaskFinished(
        task,
        totalPageCount,
        chapterDirPath: chapterDir.path,
      );
    } catch (e) {
      _clearSpeed(task.taskId);
      _lastProgressUpdate.remove(task.taskId);
      if (task.status == MangaDownloadStatus.cancelled ||
          task.status == MangaDownloadStatus.paused) {
        return;
      }
      final cleanError = _formatDownloadError(e);
      task.status = MangaDownloadStatus.failed;
      task.errorMessage = cleanError;
      // Clean up temporary .part files and remove empty chapter directory if zero pages were saved.
      if (createdChapterDir != null) {
        try {
          if (await createdChapterDir.exists()) {
            final entries = await createdChapterDir.list().toList();
            for (final entity in entries) {
              if (entity is File && entity.path.endsWith('.part')) {
                try {
                  await entity.delete();
                } catch (_) {}
              }
            }
            final remaining = await createdChapterDir.list().toList();
            if (remaining.isEmpty) {
              await createdChapterDir.delete();
            }
          }
        } catch (_) {}
      }
      if (Get.context != null) {
        snackBar(
          cleanError.isNotEmpty
              ? Get.context!.l10n
                  .downloadFailed2('${task.chapterDisplay}: $cleanError')
              : Get.context!.l10n.downloadFailed(task.chapterDisplay.toString()),
        );
      }
    } finally {
      _clearSpeed(task.taskId);
      _lastProgressUpdate.remove(task.taskId);
      _mangaScheduler.markFinished(task.taskId);
      activeMangaTasks.refresh();
      _saveMangaActiveTasks();
      _processMangaScrapeQueue();
    }
  }

  String _imageExtension(String url) {
    final uri = Uri.tryParse(url);
    final effectiveUrl =
        (uri != null && uri.queryParameters['imageUrl']?.isNotEmpty == true)
            ? uri.queryParameters['imageUrl']!
            : url;
    final lower = effectiveUrl.toLowerCase().split('#').first.split('?').first;
    for (final ext in ['.jpg', '.jpeg', '.png', '.webp', '.gif']) {
      if (lower.endsWith(ext)) return ext;
    }
    return '.jpg';
  }

  Future<void> _writeChapterMeta(
      ActiveMangaDownloadTask task, String imageDir, int pageCount) async {
    final root = await _getRootDir();
    final mediaDir = await _getMangaMediaDirPath(
      task.mediaTitle,
      task.extensionName,
      mediaId: task.media?.mediaId,
    );
    final metaFile = File(p.join(mediaDir, 'metadata.json'));

    await _withFileLock(metaFile.path, () async {
      DownloadedMangaMeta meta;
      if (await metaFile.exists()) {
        try {
          final raw =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          meta = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);
        } catch (_) {
          meta = const DownloadedMangaMeta(chapters: []);
        }
      } else {
        meta = const DownloadedMangaMeta(chapters: []);
      }

      final existingIdx = meta.chapters.indexWhere(
        (c) =>
            p.normalize(c.imageDir) == p.normalize(imageDir) ||
            chaptersMatch(
              c.chapter,
              number: task.chapter.number,
              link: task.chapter.link,
              title: task.chapter.title,
            ),
      );

      final newEntry = DownloadedChapterMeta(
        chapter: task.chapter
          ..localPath = imageDir
          ..link = (task.chapter.link != null && task.chapter.link!.isNotEmpty)
              ? task.chapter.link
              : imageDir,
        imageDir: imageDir,
        pageCount: pageCount,
        downloadedAt: DateTime.now().millisecondsSinceEpoch,
      );

      final updatedChapters = [...meta.chapters];
      if (existingIdx != -1) {
        updatedChapters[existingIdx] = newEntry;
      } else {
        updatedChapters.add(newEntry);
      }
      updatedChapters.sort(
          (a, b) => (a.chapter.number ?? 0).compareTo(b.chapter.number ?? 0));
      meta = DownloadedMangaMeta(
        chapters: updatedChapters,
        media: meta.media ?? task.media,
        layoutVersion: meta.layoutVersion,
      );

      await _atomicWriteFile(
        metaFile,
        jsonEncode(meta.toJson(rootPath: root.path)),
      );
      _cacheMangaMeta(
        task.extensionName,
        meta,
        title: task.mediaTitle,
        folderName: p.basename(mediaDir),
      );
    });
  }

  /// Persists a manga chapter downloaded by an external flow (such as Send to
  /// Better Koharu) into AnymeX's canonical Downloads storage, updating
  /// `metadata.json`, `mangaMetaCache`, and `downloadedMedia` immediately so
  /// the series appears in Downloaded Media and the chapter shows as downloaded.
  ///
  /// Returns the persisted image file paths in page order.
  Future<List<String>> saveExternalDownloadedChapter({
    required String mangaTitle,
    required Chapter chapter,
    required List<String> sourceImagePaths,
    String extensionName = 'AnymeX',
    OfflineMedia? media,
    String? mediaId,
    String? poster,
    bool scheduleResync = true,
  }) async {
    final validSources = <File>[];
    for (final rawPath in sourceImagePaths) {
      if (rawPath.trim().isEmpty) continue;
      final f = File(rawPath);
      if (await f.exists() && await f.length() > 0) {
        validSources.add(f);
      }
    }
    if (validSources.isEmpty) return const [];

    final root = await _getRootDir();
    final effectiveMediaId = (media?.mediaId?.trim().isNotEmpty ?? false)
        ? media!.mediaId!.trim()
        : ((mediaId?.trim().isNotEmpty ?? false) ? mediaId!.trim() : null);
    final resolvedTitle = mangaTitle.trim().isNotEmpty
        ? mangaTitle.trim()
        : (media?.name?.trim().isNotEmpty == true
            ? media!.name!.trim()
            : 'Unknown');
    // Layout v2 flat folders always index under 'AnymeX' unless an existing
    // legacy extension directory already holds this series.
    final resolvedDir = await DownloadPaths.resolveTargetTitleDir(
      rootPath: root.path,
      mediaType: 'Manga',
      title: resolvedTitle,
      extensionName: 'AnymeX',
      mediaId: effectiveMediaId,
      create: true,
    );
    final mediaDir = resolvedDir.dirPath;
    final folderName = p.basename(mediaDir);
    final targetExt = resolvedDir.layoutVersion >= DownloadPaths.currentLayoutVersion
        ? 'AnymeX'
        : resolvedDir.extensionName;

    final chapterDir = await _resolveChapterDirForChapter(
      mediaDir,
      extensionName: targetExt,
      mediaTitle: resolvedTitle,
      chapter: chapter,
      mediaId: effectiveMediaId,
    );
    await chapterDir.create(recursive: true);

    final padWidth = validSources.length >= 1000 ? 4 : 3;
    final persistedPaths = <String>[];
    final persistedNormalized = <String>{};
    final sourceNormalized =
        validSources.map((f) => p.normalize(f.path)).toSet();

    for (var i = 0; i < validSources.length; i++) {
      final src = validSources[i];
      var ext = p.extension(src.path).toLowerCase();
      if (ext.isEmpty || !_mangaImageExtensions.contains(ext)) {
        ext = '.jpg';
      }
      final fileName = 'page_${(i + 1).toString().padLeft(padWidth, '0')}$ext';
      final destPath = p.join(chapterDir.path, fileName);
      final normDest = p.normalize(destPath);
      if (p.normalize(src.path) != normDest) {
        final destFile = File(destPath);
        if (await destFile.exists()) {
          try {
            await destFile.delete();
          } catch (_) {}
        }
        await _safeMoveFile(src, destPath);
      }
      persistedPaths.add(destPath);
      persistedNormalized.add(normDest);
    }

    // Remove any stale images or .part files left over from prior partial attempts.
    try {
      await for (final entity in chapterDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final norm = p.normalize(entity.path);
        if (persistedNormalized.contains(norm) ||
            sourceNormalized.contains(norm)) {
          continue;
        }
        final ext = p.extension(entity.path).toLowerCase();
        if (entity.path.endsWith('.part') ||
            _mangaImageExtensions.contains(ext)) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}

    final metaFile = File(p.join(mediaDir, 'metadata.json'));
    late DownloadedMangaMeta savedMeta;
    await _withFileLock(metaFile.path, () async {
      DownloadedMangaMeta meta;
      if (await metaFile.exists()) {
        try {
          final raw =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          meta = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);
        } catch (_) {
          meta = const DownloadedMangaMeta(chapters: []);
        }
      } else {
        meta = const DownloadedMangaMeta(chapters: []);
      }

      final existingMedia = meta.media;
      final incomingPoster = (poster?.trim().isNotEmpty ?? false)
          ? poster!.trim()
          : ((media?.poster?.trim().isNotEmpty ?? false)
              ? media!.poster!.trim()
              : (media?.cover?.trim().isNotEmpty == true
                  ? media!.cover!.trim()
                  : null));
      OfflineMedia mergedMedia;
      if (existingMedia != null) {
        mergedMedia = OfflineMedia.fromJson(existingMedia.toJson());
        if ((mergedMedia.mediaId == null || mergedMedia.mediaId!.isEmpty) &&
            effectiveMediaId != null) {
          mergedMedia.mediaId = effectiveMediaId;
        }
        if (mergedMedia.name == null || mergedMedia.name!.trim().isEmpty) {
          mergedMedia.name = resolvedTitle;
        }
        if ((mergedMedia.poster == null || mergedMedia.poster!.trim().isEmpty) &&
            incomingPoster != null) {
          mergedMedia.poster = incomingPoster;
        }
        if ((mergedMedia.cover == null || mergedMedia.cover!.trim().isEmpty) &&
            incomingPoster != null) {
          mergedMedia.cover = incomingPoster;
        }
      } else if (media != null) {
        mergedMedia = OfflineMedia.fromJson(media.toJson());
        if ((mergedMedia.mediaId == null || mergedMedia.mediaId!.isEmpty) &&
            effectiveMediaId != null) {
          mergedMedia.mediaId = effectiveMediaId;
        }
        if (mergedMedia.name == null || mergedMedia.name!.trim().isEmpty) {
          mergedMedia.name = resolvedTitle;
        }
        if ((mergedMedia.poster == null || mergedMedia.poster!.trim().isEmpty) &&
            incomingPoster != null) {
          mergedMedia.poster = incomingPoster;
        }
        if ((mergedMedia.cover == null || mergedMedia.cover!.trim().isEmpty) &&
            incomingPoster != null) {
          mergedMedia.cover = incomingPoster;
        }
      } else {
        mergedMedia = OfflineMedia(
          mediaId: effectiveMediaId,
          name: resolvedTitle,
          poster: incomingPoster,
          cover: incomingPoster,
          mediaTypeIndex: ItemType.manga.index,
        );
      }

      final persistedChapter = Chapter(
        link: (chapter.link != null && chapter.link!.trim().isNotEmpty)
            ? chapter.link!.trim()
            : chapterDir.path,
        title: chapter.title,
        releaseDate: chapter.releaseDate,
        scanlator: chapter.scanlator,
        number: chapter.number,
        pageNumber: chapter.pageNumber,
        totalPages: persistedPaths.length,
        lastReadTime: chapter.lastReadTime,
        currentOffset: chapter.currentOffset,
        maxOffset: chapter.maxOffset,
        sourceName: chapter.sourceName,
        localPath: chapterDir.path,
        headerKeys: chapter.headerKeys,
        headerValues: chapter.headerValues,
      );

      final existingIdx = meta.chapters.indexWhere(
        (c) =>
            p.normalize(c.imageDir) == p.normalize(chapterDir.path) ||
            chaptersMatch(
              c.chapter,
              number: persistedChapter.number,
              link: persistedChapter.link,
              title: persistedChapter.title,
            ),
      );

      final newEntry = DownloadedChapterMeta(
        chapter: persistedChapter,
        imageDir: chapterDir.path,
        pageCount: persistedPaths.length,
        downloadedAt: DateTime.now().millisecondsSinceEpoch,
      );

      final updatedChapters = [...meta.chapters];
      if (existingIdx != -1) {
        updatedChapters[existingIdx] = newEntry;
      } else {
        updatedChapters.add(newEntry);
      }
      updatedChapters.sort(
        (a, b) => (a.chapter.number ?? 0).compareTo(b.chapter.number ?? 0),
      );

      savedMeta = DownloadedMangaMeta(
        chapters: updatedChapters,
        media: mergedMedia,
        layoutVersion: meta.layoutVersion,
      );

      await _atomicWriteFile(
        metaFile,
        jsonEncode(savedMeta.toJson(rootPath: root.path)),
      );
      _cacheMangaMeta(
        targetExt,
        savedMeta,
        title: resolvedTitle,
        folderName: folderName,
      );
      if (extensionName.trim().isNotEmpty &&
          extensionName.trim().toLowerCase() != targetExt.toLowerCase()) {
        _cacheMangaMeta(
          extensionName.trim(),
          savedMeta,
          title: resolvedTitle,
          folderName: folderName,
        );
      }
    });

    final displayTitle = (savedMeta.media?.name?.trim().isNotEmpty ?? false)
        ? savedMeta.media!.name!.trim()
        : resolvedTitle;
    final displayPoster = (savedMeta.media?.poster?.trim().isNotEmpty ?? false)
        ? savedMeta.media!.poster!.trim()
        : ((savedMeta.media?.cover?.trim().isNotEmpty ?? false)
            ? savedMeta.media!.cover!.trim()
            : poster);

    await _updateGlobalSummary(
      title: displayTitle,
      poster: displayPoster,
      extensionName: targetExt,
      folderName: folderName,
      mediaType: 'Manga',
    );
    if (scheduleResync) {
      _scheduleIndexResync();
    }
    return persistedPaths;
  }

  Future<void> cancelMangaDownload(String taskId) async {
    _clearSpeed(taskId);
    _mangaScheduler.removePendingTask(taskId);
    dl.DownloadIsolatePool.instance.cancelTask(taskId);
    final task = activeMangaTasks.firstWhereOrNull((t) => t.taskId == taskId);
    if (task != null) {
      task.status = MangaDownloadStatus.cancelled;
      activeMangaTasks.refresh();
      _saveMangaActiveTasks();
      _processMangaScrapeQueue();

      bool isRunning = false;
      if (Platform.isAndroid || Platform.isIOS) {
        isRunning = await FlutterForegroundTask.isRunningService;
      }

      if (isRunning) {
        _sendToBackground({
          'type': 'CANCEL_TASK',
          'taskId': taskId,
        });
      }
    }
  }

  Future<void> removeMangaTask(String taskId) async {
    _clearSpeed(taskId);
    _mangaScheduler.removePendingTask(taskId);
    dl.DownloadIsolatePool.instance.cancelTask(taskId);
    activeMangaTasks.removeWhere((t) => t.taskId == taskId);
    _saveMangaActiveTasks();
    _processMangaScrapeQueue();
  }

  Future<DownloadedMangaMeta?> getMangaMeta(String ext, String title) =>
      _loadMangaMeta(ext, title);

  Future<DownloadedMangaMeta?> _loadMangaMeta(
    String ext,
    String title, {
    String? mediaId,
  }) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Manga',
      title: title,
      extensionName: ext,
      mediaId: mediaId,
    );
    if (resolved == null) return null;

    await _syncMediaFolderMeta(
      mediaDir: resolved.dirPath,
      ext: resolved.extensionName,
      title: title,
      mediaType: 'Manga',
      rootPath: root.path,
    );
    final metaFile = File(p.join(resolved.dirPath, 'metadata.json'));
    if (!await metaFile.exists()) return null;
    final raw =
        jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    final result = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);
    _cacheMangaMeta(
      resolved.extensionName,
      result,
      title: title,
      folderName: p.basename(resolved.dirPath),
    );
    return result;
  }

  Future<void> pauseDownload(String taskId) async {
    _clearSpeed(taskId);
    final task = activeTasks.firstWhereOrNull((t) => t.taskId == taskId);
    final mangaTask =
        activeMangaTasks.firstWhereOrNull((t) => t.taskId == taskId);

    if (task != null) {
      _animeScheduler.removePendingTask(taskId);
      dl.DownloadIsolatePool.instance.cancelTask(taskId);
      task.status = DownloadStatus.paused;
      activeTasks.refresh();
      _processScrapeQueue();
    } else if (mangaTask != null) {
      dl.DownloadIsolatePool.instance.cancelTask(taskId);
      _mangaScheduler.removePendingTask(taskId);
      mangaTask.status = MangaDownloadStatus.paused;
      activeMangaTasks.refresh();
      _processMangaScrapeQueue();
    }

    // Also stop the copy running in the background service, otherwise a
    // "paused" download keeps going and its notification never clears (#621).
    bool isRunning = false;
    if (Platform.isAndroid || Platform.isIOS) {
      isRunning = await FlutterForegroundTask.isRunningService;
    }
    if (isRunning) {
      _sendToBackground({
        'type': 'CANCEL_TASK',
        'taskId': taskId,
      });
    }

    _saveActiveTasks();
    _saveMangaActiveTasks();
  }

  Future<void> resumeDownload(String taskId) async {
    final task = activeTasks.firstWhereOrNull((t) => t.taskId == taskId);
    final mangaTask =
        activeMangaTasks.firstWhereOrNull((t) => t.taskId == taskId);

    if (task != null) {
      task.status = DownloadStatus.queued;
      task.errorMessage = null;
      activeTasks.refresh();
      final source = findMatchingSource(
        Get.find<SourceController>().installedExtensions,
        task.extensionName,
      );
      if (source != null) {
        _animeScheduler.enqueue(
          taskId: task.taskId,
          seriesKey: _seriesKey(task.extensionName, task.mediaTitle),
          payload: _ScrapeRequest(
            task: task,
            source: source,
            preferredQuality: task.videoQuality,
          ),
        );
        _processScrapeQueue();
      } else {
        _runEpisodeDownload(task: task);
      }
    } else if (mangaTask != null) {
      mangaTask.status = MangaDownloadStatus.queued;
      mangaTask.errorMessage = null;
      activeMangaTasks.refresh();
      final source = findMatchingSource(
          Get.find<SourceController>().installedMangaExtensions,
          mangaTask.extensionName);
      if (source != null) {
        _queueMangaChapterRun(
          task: mangaTask,
          source: source,
          forceCookieSync: true,
        );
      }
    }

    _saveActiveTasks();
    _saveMangaActiveTasks();
  }

  Future<void> retryTask(String taskId) async {
    await resumeDownload(taskId);
  }

  Future<void> retryFailedTasksForSeries({
    required String mediaTitle,
    required String extensionName,
    required bool isManga,
  }) async {
    final sTitle = MediaDownloader.sanitizePathSegment(mediaTitle).toLowerCase();
    final sExt = MediaDownloader.sanitizePathSegment(extensionName).toLowerCase();
    if (isManga) {
      final source = findMatchingSource(
        Get.find<SourceController>().installedMangaExtensions,
        extensionName,
      );
      if (source == null) return;
      bool enqueued = false;
      for (final t in activeMangaTasks) {
        if (t.status == MangaDownloadStatus.failed &&
            t.mediaTitle.toLowerCase() == sTitle &&
            t.extensionName.toLowerCase() == sExt) {
          t.status = MangaDownloadStatus.queued;
          t.errorMessage = null;
          _queueMangaChapterRun(
            task: t,
            source: source,
            forceCookieSync: true,
            deferDispatch: true,
          );
          enqueued = true;
        }
      }
      if (enqueued) {
        activeMangaTasks.refresh();
        _saveMangaActiveTasks();
        _processMangaScrapeQueue();
      }
    } else {
      final source = findMatchingSource(
        Get.find<SourceController>().installedExtensions,
        extensionName,
      );
      bool enqueued = false;
      for (final t in activeTasks) {
        if (t.status == DownloadStatus.failed &&
            t.mediaTitle.toLowerCase() == sTitle &&
            t.extensionName.toLowerCase() == sExt) {
          t.status = DownloadStatus.queued;
          t.errorMessage = null;
          if (source != null) {
            _animeScheduler.enqueue(
              taskId: t.taskId,
              seriesKey: _seriesKey(t.extensionName, t.mediaTitle),
              payload: _ScrapeRequest(
                task: t,
                source: source,
                preferredQuality: t.videoQuality,
              ),
            );
            enqueued = true;
          } else if (t.videoUrl.isNotEmpty) {
            _runEpisodeDownload(task: t);
          }
        }
      }
      if (enqueued) {
        activeTasks.refresh();
        _saveActiveTasks();
        _processScrapeQueue();
      }
    }
  }

  Future<void> pauseAllDownloads() async {
    final idsToPause = <String>[
      for (final t in activeTasks)
        if (t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.queued ||
            t.status == DownloadStatus.fetchingServer)
          t.taskId,
      for (final t in activeMangaTasks)
        if (t.status == MangaDownloadStatus.downloading ||
            t.status == MangaDownloadStatus.queued ||
            t.status == MangaDownloadStatus.fetchingPages)
          t.taskId,
    ];
    for (final id in idsToPause) {
      await pauseDownload(id);
    }
  }

  Future<void> resumeAllDownloads() async {
    final sourceController = Get.find<SourceController>();
    bool animeChanged = false;
    bool mangaChanged = false;

    for (final t in activeTasks) {
      if (t.status == DownloadStatus.paused) {
        t.status = DownloadStatus.queued;
        t.errorMessage = null;
        final source = findMatchingSource(
          sourceController.installedExtensions,
          t.extensionName,
        );
        if (source != null) {
          _animeScheduler.enqueue(
            taskId: t.taskId,
            seriesKey: _seriesKey(t.extensionName, t.mediaTitle),
            payload: _ScrapeRequest(
              task: t,
              source: source,
              preferredQuality: t.videoQuality,
            ),
          );
          animeChanged = true;
        } else if (t.videoUrl.isNotEmpty) {
          _runEpisodeDownload(task: t);
        }
      }
    }

    for (final t in activeMangaTasks) {
      if (t.status == MangaDownloadStatus.paused) {
        t.status = MangaDownloadStatus.queued;
        t.errorMessage = null;
        final source = findMatchingSource(
          sourceController.installedMangaExtensions,
          t.extensionName,
        );
        if (source != null) {
          _queueMangaChapterRun(
            task: t,
            source: source,
            forceCookieSync: true,
            deferDispatch: true,
          );
          mangaChanged = true;
        }
      }
    }

    if (animeChanged) {
      activeTasks.refresh();
      _saveActiveTasks();
      _processScrapeQueue();
    }
    if (mangaChanged) {
      activeMangaTasks.refresh();
      _saveMangaActiveTasks();
      _processMangaScrapeQueue();
    }
  }

  Future<void> cancelDownload(String taskId) async {
    _clearSpeed(taskId);
    _animeScheduler.removePendingTask(taskId);
    _mangaScheduler.removePendingTask(taskId);
    dl.DownloadIsolatePool.instance.cancelTask(taskId);

    bool isRunning = false;
    if (Platform.isAndroid || Platform.isIOS) {
      isRunning = await FlutterForegroundTask.isRunningService;
    }

    if (isRunning) {
      _sendToBackground({
        'type': 'CANCEL_TASK',
        'taskId': taskId,
      });
    }

    final token = _scrapeTokens[taskId];
    if (token != null) {
      final taskInActive =
          activeTasks.firstWhereOrNull((t) => t.taskId == taskId);
      if (taskInActive != null) {
        final source = findMatchingSource(
                Get.find<SourceController>().installedExtensions,
                taskInActive.extensionName) ??
            findMatchingSource(
                Get.find<SourceController>().installedMangaExtensions,
                taskInActive.extensionName);
        source?.cancelRequest(token);
      }
      _scrapeTokens.remove(taskId);
    }

    final task = activeTasks.firstWhereOrNull((t) => t.taskId == taskId);
    if (task != null) {
      task.status = DownloadStatus.cancelled;
      activeTasks.refresh();
      _processScrapeQueue();
    }
    final mangaTask =
        activeMangaTasks.firstWhereOrNull((t) => t.taskId == taskId);
    if (mangaTask != null) {
      mangaTask.status = MangaDownloadStatus.cancelled;
      activeMangaTasks.refresh();
      _processMangaScrapeQueue();
    }
  }

  Future<void> cancelAndRemoveTasks(List<String> taskIds,
      {required bool isManga}) async {
    for (final id in taskIds) {
      _clearSpeed(id);
      dl.DownloadIsolatePool.instance.cancelTask(id);
    }

    bool isRunning = false;
    if (Platform.isAndroid || Platform.isIOS) {
      isRunning = await FlutterForegroundTask.isRunningService;
    }

    if (isRunning) {
      for (final id in taskIds) {
        _sendToBackground({
          'type': 'CANCEL_TASK',
          'taskId': id,
        });
      }
    }

    if (!isManga) {
      for (final id in taskIds) {
        _animeScheduler.removePendingTask(id);
        final token = _scrapeTokens[id];
        if (token != null) {
          final taskInActive =
              activeTasks.firstWhereOrNull((t) => t.taskId == id);
          if (taskInActive != null) {
            final source = findMatchingSource(
                    Get.find<SourceController>().installedExtensions,
                    taskInActive.extensionName) ??
                findMatchingSource(
                    Get.find<SourceController>().installedMangaExtensions,
                    taskInActive.extensionName);
            source?.cancelRequest(token);
          }
          _scrapeTokens.remove(id);
        }
      }
      for (final t in activeTasks) {
        if (taskIds.contains(t.taskId)) {
          t.status = DownloadStatus.cancelled;
        }
      }
      activeTasks.removeWhere((t) => taskIds.contains(t.taskId));
      _saveActiveTasks();
      _updateNotification();
      _processScrapeQueue();
    } else {
      for (final t in activeMangaTasks) {
        if (taskIds.contains(t.taskId)) {
          t.status = MangaDownloadStatus.cancelled;
        }
      }
      _mangaScheduler.removePendingWhere((id, _) => taskIds.contains(id));
      activeMangaTasks.removeWhere((t) => taskIds.contains(t.taskId));
      _saveMangaActiveTasks();
      _processMangaScrapeQueue();
    }

    try {
      final rootDir = await _getRootDir();
      final animeDir = Directory(p.join(rootDir.path, 'Anime'));
      if (await animeDir.exists()) {
        await for (final entity
            in animeDir.list(recursive: true, followLinks: false)) {
          if (entity is Directory) {
            final name = p.basename(entity.path);
            if (name.startsWith('temp_')) {
              final tempTaskId = name.substring(5);
              if (taskIds.contains(tempTaskId)) {
                try {
                  await entity.delete(recursive: true);
                } catch (_) {}
              }
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<void> removeTask(String taskId) async {
    _clearSpeed(taskId);
    _animeScheduler.removePendingTask(taskId);
    dl.DownloadIsolatePool.instance.cancelTask(taskId);
    activeTasks.removeWhere((t) => t.taskId == taskId);
    _saveActiveTasks();
    _processScrapeQueue();
  }

  Future<Directory> _getRootDir() async {
    if (rootDirOverride != null && rootDirOverride!.isNotEmpty) {
      return Directory(rootDirOverride!);
    }
    return DownloadPaths.getRootDir();
  }

  Future<File> _getStateFile(String fileName, {required String rootPath}) =>
      DownloadPaths.getStateFile(
        fileName,
        rootPath: rootPath,
        stateDirOverride: stateDirOverride,
      );

  Future<void> _ensureNoMediaInDownloadDirs(String rootPath) =>
      DownloadPaths.ensureNoMediaInDownloadDirs(rootPath);

  Future<String> _getMediaDirPath(
    String title,
    String sourceName, {
    String mediaType = 'Anime',
    String? mediaId,
    bool create = true,
  }) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.resolveTargetTitleDir(
      rootPath: root.path,
      mediaType: mediaType,
      title: title,
      extensionName: sourceName,
      mediaId: mediaId,
      create: create,
    );
    return resolved.dirPath;
  }

  Future<String> _getMangaMediaDirPath(
    String title,
    String sourceName, {
    String? mediaId,
    bool create = true,
  }) =>
      _getMediaDirPath(
        title,
        sourceName,
        mediaType: 'Manga',
        mediaId: mediaId,
        create: create,
      );

  Future<void> _writeEpisodeMeta(
      ActiveDownloadTask task, String fileName) async {
    final root = await _getRootDir();
    final mediaDir = await _getMediaDirPath(
      task.mediaTitle,
      task.extensionName,
      mediaType: 'Anime',
      mediaId: task.media?.mediaId,
    );
    final metaFile = File(p.join(mediaDir, 'metadata.json'));

    await _withFileLock(metaFile.path, () async {
      DownloadedMediaMeta meta;
      if (await metaFile.exists()) {
        try {
          final raw =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          meta = DownloadedMediaMeta.fromJson(raw, rootPath: root.path);
        } catch (e) {
          meta = const DownloadedMediaMeta(episodes: []);
        }
      } else {
        meta = const DownloadedMediaMeta(episodes: []);
      }

      final sortMap = task.episode.sortMap;
      final alreadyExists = meta.episodes.any(
        (e) => e.number == task.episode.number && _mapsEqual(e.sortMap, sortMap),
      );

      if (!alreadyExists) {
        final updatedEps = [
          ...meta.episodes,
          DownloadedEpisodeMeta(
            episode: task.episode,
            fileName: fileName,
            downloadedAt: DateTime.now().millisecondsSinceEpoch,
            filePath: task.filePath ?? '',
            quality: task.videoQuality,
            subtitles: task.subtitles,
          ),
        ];
        updatedEps.sort((a, b) {
          final sa = (int.tryParse(a.sortMap['season'] ?? '0') ?? 0);
          final sb = (int.tryParse(b.sortMap['season'] ?? '0') ?? 0);
          if (sa != sb) return sa.compareTo(sb);
          return (double.tryParse(a.number) ?? 0)
              .compareTo(double.tryParse(b.number) ?? 0);
        });
        meta = DownloadedMediaMeta(
          episodes: updatedEps,
          watchedProgress: meta.watchedProgress,
          media: meta.media ?? task.media,
          layoutVersion: meta.layoutVersion,
        );
      }

      await _atomicWriteFile(
        metaFile,
        jsonEncode(meta.toJson(rootPath: root.path)),
      );
      _cacheMediaMeta(
        task.extensionName,
        meta,
        title: task.mediaTitle,
        folderName: p.basename(mediaDir),
      );
    });
  }

  Future<void> setMediaMeta(String ext, String title, OfflineMedia media,
      {String mediaType = 'Anime'}) async {
    final root = await _getRootDir();
    final mediaDir = await _getMediaDirPath(
      title,
      ext,
      mediaType: mediaType,
      mediaId: media.mediaId,
    );

    final metaFile = File(p.join(mediaDir, 'metadata.json'));
    var hasDownloadedContent = false;
    await _withFileLock(metaFile.path, () async {
      if (mediaType == 'Anime') {
        DownloadedMediaMeta meta;
        if (await metaFile.exists()) {
          try {
            final raw =
                jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            meta = DownloadedMediaMeta.fromJson(raw, rootPath: root.path);
          } catch (_) {
            meta = const DownloadedMediaMeta(episodes: []);
          }
        } else {
          meta = const DownloadedMediaMeta(episodes: []);
        }

        meta = DownloadedMediaMeta(
          episodes: meta.episodes,
          watchedProgress: meta.watchedProgress,
          media: media,
          layoutVersion: meta.layoutVersion,
        );
        hasDownloadedContent = meta.episodes.isNotEmpty;

        await _atomicWriteFile(
          metaFile,
          jsonEncode(meta.toJson(rootPath: root.path)),
        );
        _cacheMediaMeta(
          ext,
          meta,
          title: title,
          folderName: p.basename(mediaDir),
        );
      } else {
        DownloadedMangaMeta meta;
        if (await metaFile.exists()) {
          try {
            final raw =
                jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            meta = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);
          } catch (_) {
            meta = const DownloadedMangaMeta(chapters: []);
          }
        } else {
          meta = const DownloadedMangaMeta(chapters: []);
        }

        meta = DownloadedMangaMeta(
          chapters: meta.chapters,
          media: media,
          layoutVersion: meta.layoutVersion,
        );
        hasDownloadedContent = meta.chapters.isNotEmpty;

        await _atomicWriteFile(
          metaFile,
          jsonEncode(meta.toJson(rootPath: root.path)),
        );
        _cacheMangaMeta(
          ext,
          meta,
          title: title,
          folderName: p.basename(mediaDir),
        );
      }
    });

    if (hasDownloadedContent) {
      await _updateGlobalSummary(
        title: (media.name?.trim().isNotEmpty ?? false)
            ? media.name!.trim()
            : title,
        poster: media.poster ?? media.cover,
        extensionName: ext,
        folderName: p.basename(mediaDir),
        mediaType: mediaType,
      );
    }
  }

  Future<void> _updateGlobalSummary({
    required String title,
    String? poster,
    required String extensionName,
    required String folderName,
    String mediaType = 'Anime',
  }) async {
    final root = await _getRootDir();
    if (!await root.exists()) await root.create(recursive: true);
    final indexFile = await _getStateFile(
      'metadata.json',
      rootPath: root.path,
    );

    await _withFileLock(indexFile.path, () async {
      List<DownloadedMediaSummary> items = [];
      if (await indexFile.exists()) {
        try {
          final raw =
              jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
          items = (raw['items'] as List<dynamic>? ?? [])
              .map((e) =>
                  DownloadedMediaSummary.fromJson(e as Map<String, dynamic>))
              .toList();
        } catch (e) {
          items = [];
        }
      }

      bool matchesSummary(DownloadedMediaSummary i) =>
          i.mediaType == mediaType &&
          i.folderName == folderName &&
          (i.extensionName == extensionName ||
              i.extensionName == 'AnymeX' ||
              extensionName == 'AnymeX');

      final index = items.indexWhere(matchesSummary);
      final existingItem = index != -1 ? items[index] : null;
      final resolvedPoster =
          (poster != null && poster.trim().isNotEmpty) ? poster : existingItem?.poster;

      final summary = DownloadedMediaSummary(
        title: title,
        poster: resolvedPoster,
        extensionName: extensionName,
        folderName: folderName,
        mediaType: mediaType,
      );

      if (index != -1) {
        items[index] = summary;
      } else {
        items.add(summary);
      }

      await _atomicWriteFile(
        indexFile,
        jsonEncode({'items': items.map((i) => i.toJson()).toList()}),
      );

      final rxIdx = downloadedMedia.indexWhere(matchesSummary);
      if (rxIdx != -1) {
        downloadedMedia[rxIdx] = summary;
      } else {
        downloadedMedia.add(summary);
      }
      downloadedMedia.refresh();
    });
  }

  Future<DownloadedMediaSummary?> updateDownloadedMediaMetadata(
    String folderName, {
    String? newTitle,
    String? newPoster,
  }) async {
    final root = await _getRootDir();
    if (!await root.exists()) return null;
    final indexFile = await _getStateFile(
      'metadata.json',
      rootPath: root.path,
    );
    if (!await indexFile.exists()) return null;

    try {
      return await _withFileLock(indexFile.path, () async {
        final raw =
            jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
        final itemsRaw = raw['items'] as List<dynamic>? ?? [];
        final items = itemsRaw
            .map((e) =>
                DownloadedMediaSummary.fromJson(e as Map<String, dynamic>))
            .toList();

        final index = items.indexWhere((i) => i.folderName == folderName);
        if (index != -1) {
          final existing = items[index];
          final updated = DownloadedMediaSummary(
            title: (newTitle != null && newTitle.trim().isNotEmpty)
                ? newTitle.trim()
                : existing.title,
            poster: (newPoster != null && newPoster.trim().isNotEmpty)
                ? newPoster.trim()
                : existing.poster,
            extensionName: existing.extensionName,
            folderName: existing.folderName,
            mediaType: existing.mediaType,
          );
          items[index] = updated;

          await _atomicWriteFile(
            indexFile,
            jsonEncode({'items': items.map((i) => i.toJson()).toList()}),
          );

          final rxIndex =
              downloadedMedia.indexWhere((i) => i.folderName == folderName);
          if (rxIndex != -1) {
            downloadedMedia[rxIndex] = updated;
            downloadedMedia.refresh();
          }
          return updated;
        }
        return null;
      });
    } catch (e) {
      debugPrint('DownloadController: error updating metadata: $e');
    }
    return null;
  }

  Future<void> _ensureNoMediaInTempDirs(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return;
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is Directory) {
          final isTemp = p.basename(entity.path).startsWith('temp_');
          bool hasTs = false;
          if (!isTemp) {
            try {
              hasTs = await entity.list().any((e) => e.path.endsWith('.ts'));
            } catch (_) {}
          }
          if (isTemp || hasTs) {
            final nomedia = File(p.join(entity.path, '.nomedia'));
            if (!await nomedia.exists()) {
              await nomedia.create();
            }
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _loadIndex() async {
    try {
      final root = await _getRootDir();
      await _ensureNoMediaInDownloadDirs(root.path);
      _ensureNoMediaInTempDirs(root.path);
      await resyncDownloads();
    } catch (e) {
      debugPrint('DownloadController: error loading index: $e');
    }
  }

  Future<void> _safeMoveFile(File source, String targetPath) async {
    try {
      await source.rename(targetPath);
    } catch (_) {
      await source.copy(targetPath);
      await source.delete();
    }
  }

  Future<void> _safeMoveDir(Directory source, String targetPath) async {
    try {
      await source.rename(targetPath);
    } catch (_) {
      final target = Directory(targetPath);
      if (!await target.exists()) await target.create(recursive: true);
      await for (final entity in source.list(recursive: false)) {
        final newPath = p.join(targetPath, p.basename(entity.path));
        if (entity is File) {
          await _safeMoveFile(entity, newPath);
        } else if (entity is Directory) {
          await _safeMoveDir(entity, newPath);
        }
      }
      await source.delete(recursive: true);
    }
  }

  static Future<bool> isFlatMediaDir(Directory candidate, String type) async {
    if (await File(p.join(candidate.path, 'metadata.json')).exists()) {
      return true;
    }
    await for (final child in candidate.list(followLinks: false)) {
      if (type == 'Anime' && child is File) {
        final extName = p.extension(child.path).toLowerCase();
        if (['.mp4', '.mkv', '.avi', '.webm', '.mov', '.ts', '.m3u8']
            .contains(extName)) {
          return true;
        }
      } else if (type == 'Manga' && child is Directory) {
        final hasImages = await child.list(followLinks: false).any((e) =>
            e is File &&
            _mangaImageExtensions
                .contains(p.extension(e.path).toLowerCase()));
        if (hasImages) return true;
      }
    }
    return false;
  }

  static Future<bool> _hasDirectImageFiles(Directory dir) async {
    return dir.list(followLinks: false).any((e) =>
        e is File &&
        _mangaImageExtensions.contains(p.extension(e.path).toLowerCase()));
  }

  Future<void> _consolidateDownloads() async {
    try {
      final root = await _getRootDir();
      if (!await root.exists()) return;

      for (final type in ['Anime', 'Manga']) {
        final typeDir = Directory(p.join(root.path, type));
        if (!await typeDir.exists()) continue;

        final extEntities = await typeDir.list().toList();
        final allTopDirs = extEntities.whereType<Directory>().toList();

        // Only consider legacy extension directories (Layout v1). Layout v2
        // stores media titles directly under Downloads/<type>/<Title>/, where
        // child directories are manga chapters (e.g. Ch. 1), NOT media folders.
        final legacyExtDirs = <Directory>[];
        for (final dir in allTopDirs) {
          final name = p.basename(dir.path);
          if (name == 'AnymeX') continue;
          if (await isFlatMediaDir(dir, type)) continue;
          legacyExtDirs.add(dir);
        }

        for (final extDir in legacyExtDirs) {
          final extName = p.basename(extDir.path);

          final mediaEntities = await extDir.list().toList();
          final mediaDirs = mediaEntities.whereType<Directory>().toList();

          for (final mediaDir in mediaDirs) {
            // Never mistake a chapter image folder for a media directory.
            if (type == 'Manga' && await _hasDirectImageFiles(mediaDir)) {
              continue;
            }
            final folderName = p.basename(mediaDir.path);
            final metaFile = File(p.join(mediaDir.path, 'metadata.json'));
            bool isMetadataMedia = false;

            if (await metaFile.exists()) {
              try {
                final raw = jsonDecode(await metaFile.readAsString())
                    as Map<String, dynamic>;
                final mediaId = DownloadPaths.extractMediaId(raw);
                if (mediaId != null && mediaId.trim().isNotEmpty) {
                  isMetadataMedia = true;
                }
              } catch (_) {}
            }

            final unifiedDir =
                Directory(p.join(root.path, type, 'AnymeX', folderName));
            final hasUnified = await unifiedDir.exists();

            bool hasMatchingFolderInOtherExt = false;
            for (final otherExtDir in legacyExtDirs) {
              if (otherExtDir.path == extDir.path) continue;
              final matchingDir =
                  Directory(p.join(otherExtDir.path, folderName));
              if (await matchingDir.exists()) {
                hasMatchingFolderInOtherExt = true;
                break;
              }
            }

            if (isMetadataMedia || hasUnified || hasMatchingFolderInOtherExt) {
              await _mergeMediaDirectory(
                sourceDir: mediaDir,
                sourceExt: extName,
                targetDir: unifiedDir,
                targetExt: 'AnymeX',
                folderName: folderName,
                mediaType: type,
              );
            }
          }

          if (await extDir.list().isEmpty) {
            try {
              await extDir.delete();
            } catch (_) {}
          }
        }
      }
    } catch (e) {
      debugPrint('DownloadController: error consolidating downloads: $e');
    }
  }

  Future<void> _mergeMediaDirectory({
    required Directory sourceDir,
    required String sourceExt,
    required Directory targetDir,
    required String targetExt,
    required String folderName,
    required String mediaType,
  }) async {
    try {
      if (!await targetDir.exists()) await targetDir.create(recursive: true);

      if (mediaType == 'Anime') {
        DownloadedMediaMeta sourceMeta =
            const DownloadedMediaMeta(episodes: []);
        final sourceMetaFile = File(p.join(sourceDir.path, 'metadata.json'));
        if (await sourceMetaFile.exists()) {
          try {
            final raw = jsonDecode(await sourceMetaFile.readAsString())
                as Map<String, dynamic>;
            sourceMeta = DownloadedMediaMeta.fromJson(raw);
          } catch (_) {}
        }

        DownloadedMediaMeta targetMeta =
            const DownloadedMediaMeta(episodes: []);
        final targetMetaFile = File(p.join(targetDir.path, 'metadata.json'));
        if (await targetMetaFile.exists()) {
          try {
            final raw = jsonDecode(await targetMetaFile.readAsString())
                as Map<String, dynamic>;
            targetMeta = DownloadedMediaMeta.fromJson(raw);
          } catch (_) {}
        }

        await for (final entity in sourceDir.list()) {
          if (entity is File) {
            final name = p.basename(entity.path);
            if (name == 'metadata.json') {
              try {
                await entity.delete();
              } catch (_) {}
              continue;
            }
            final ext = p.extension(name).toLowerCase();
            if ([
                  '.mp4',
                  '.mkv',
                  '.avi',
                  '.webm',
                  '.mov',
                  '.ts',
                  '.vtt',
                  '.srt',
                  '.ass'
                ].contains(ext) &&
                !name.startsWith('.')) {
              final destPath = p.join(targetDir.path, name);
              final destFile = File(destPath);
              if (await destFile.exists() && await destFile.length() > 0) {
                try {
                  await entity.delete();
                } catch (_) {}
              } else {
                await _safeMoveFile(entity, destPath);
              }
            }
          }
        }

        final targetEpisodes = <DownloadedEpisodeMeta>[...targetMeta.episodes];
        for (final ep in sourceMeta.episodes) {
          final newFilePath = p.join(targetDir.path,
              ep.fileName.isNotEmpty ? ep.fileName : p.basename(ep.filePath));
          final exists = targetEpisodes.any((e) =>
              e.number == ep.number && _mapsEqual(e.sortMap, ep.sortMap));
          if (!exists) {
            targetEpisodes.add(DownloadedEpisodeMeta(
              episode: ep.episode,
              fileName: ep.fileName.isNotEmpty
                  ? ep.fileName
                  : p.basename(newFilePath),
              downloadedAt: ep.downloadedAt,
              filePath: newFilePath,
              quality: ep.quality,
              subtitles: ep.subtitles,
            ));
          }
        }

        targetEpisodes.sort((a, b) {
          final aNum = double.tryParse(a.number) ?? 0.0;
          final bNum = double.tryParse(b.number) ?? 0.0;
          return aNum.compareTo(bNum);
        });

        final mergedWatched = {
          ...targetMeta.watchedProgress,
          ...sourceMeta.watchedProgress
        };
        final mergedMedia = targetMeta.media ?? sourceMeta.media;
        final updatedTargetMeta = DownloadedMediaMeta(
          episodes: targetEpisodes,
          watchedProgress: mergedWatched,
          media: mergedMedia,
        );

        await targetMetaFile
            .writeAsString(jsonEncode(updatedTargetMeta.toJson()), flush: true);
        mediaMetaCache[_cacheKey(targetExt, folderName)] = updatedTargetMeta;
        mediaMetaCache.remove(_cacheKey(sourceExt, folderName));
      } else {
        DownloadedMangaMeta sourceMeta =
            const DownloadedMangaMeta(chapters: []);
        final sourceMetaFile = File(p.join(sourceDir.path, 'metadata.json'));
        if (await sourceMetaFile.exists()) {
          try {
            final raw = jsonDecode(await sourceMetaFile.readAsString())
                as Map<String, dynamic>;
            sourceMeta = DownloadedMangaMeta.fromJson(raw);
          } catch (_) {}
        }

        DownloadedMangaMeta targetMeta =
            const DownloadedMangaMeta(chapters: []);
        final targetMetaFile = File(p.join(targetDir.path, 'metadata.json'));
        if (await targetMetaFile.exists()) {
          try {
            final raw = jsonDecode(await targetMetaFile.readAsString())
                as Map<String, dynamic>;
            targetMeta = DownloadedMangaMeta.fromJson(raw);
          } catch (_) {}
        }

        await for (final entity in sourceDir.list()) {
          if (entity is Directory) {
            final name = p.basename(entity.path);
            if (!name.startsWith('temp_')) {
              final destPath = p.join(targetDir.path, name);
              final destDir = Directory(destPath);
              if (await destDir.exists()) {
                await for (final img in entity.list()) {
                  if (img is File) {
                    final destImg =
                        File(p.join(destDir.path, p.basename(img.path)));
                    if (!await destImg.exists()) {
                      await _safeMoveFile(img, destImg.path);
                    }
                  }
                }
                try {
                  await entity.delete(recursive: true);
                } catch (_) {}
              } else {
                await _safeMoveDir(entity, destPath);
              }
            }
          } else if (entity is File &&
              p.basename(entity.path) == 'metadata.json') {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }

        final targetChapters = <DownloadedChapterMeta>[...targetMeta.chapters];
        for (final ch in sourceMeta.chapters) {
          final newImageDir = p.join(targetDir.path, p.basename(ch.imageDir));
          final exists =
              targetChapters.any((c) => c.chapter.number == ch.chapter.number);
          if (!exists) {
            ch.chapter.localPath = newImageDir;
            if (ch.chapter.link == null || ch.chapter.link!.isEmpty) {
              ch.chapter.link = newImageDir;
            }
            targetChapters.add(DownloadedChapterMeta(
              chapter: ch.chapter,
              imageDir: newImageDir,
              pageCount: ch.pageCount,
              downloadedAt: ch.downloadedAt,
            ));
          }
        }

        targetChapters.sort((a, b) {
          final aNum = a.chapter.number ?? 0.0;
          final bNum = b.chapter.number ?? 0.0;
          return aNum.compareTo(bNum);
        });

        final mergedMedia = targetMeta.media ?? sourceMeta.media;
        final updatedTargetMeta = DownloadedMangaMeta(
          chapters: targetChapters,
          media: mergedMedia,
        );

        await targetMetaFile
            .writeAsString(jsonEncode(updatedTargetMeta.toJson()), flush: true);
        mangaMetaCache[_cacheKey(targetExt, folderName)] = updatedTargetMeta;
        mangaMetaCache.remove(_cacheKey(sourceExt, folderName));
      }

      if (await sourceDir.exists()) {
        try {
          // Only delete sourceDir if nothing meaningful remains inside it.
          final remaining = await sourceDir.list(followLinks: false).toList();
          final nonSystem = remaining
              .where((e) => p.basename(e.path) != '.nomedia')
              .toList();
          if (nonSystem.isEmpty) {
            await sourceDir.delete(recursive: true);
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('DownloadController: error merging media directory: $e');
    }
  }

  Future<void> resyncDownloads() async {
    if (_activeResync != null) {
      _resyncQueued = true;
      return _activeResync!;
    }
    final completer = Completer<void>();
    _activeResync = completer.future;
    try {
      do {
        _resyncQueued = false;
        await _performResyncDownloads();
      } while (_resyncQueued);
    } finally {
      _activeResync = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<void> _performResyncDownloads() async {
    try {
      final root = await _getRootDir();
      if (!await root.exists()) {
        downloadedMedia.clear();
        return;
      }

      await _consolidateDownloads();

      final Map<String, DownloadedMediaSummary> summaryMap = {};
      final indexFile = await _getStateFile(
        'metadata.json',
        rootPath: root.path,
      );
      if (await indexFile.exists()) {
        try {
          final raw = jsonDecode(await indexFile.readAsString())
              as Map<String, dynamic>;
          final itemsRaw = raw['items'] as List<dynamic>? ?? [];
          for (final item in itemsRaw) {
            final summary =
                DownloadedMediaSummary.fromJson(item as Map<String, dynamic>);
            summaryMap[
                    '${summary.mediaType}_${summary.extensionName}_${summary.folderName}'] =
                summary;
            summaryMap['${summary.mediaType}_${summary.folderName}'] = summary;
          }
        } catch (_) {}
      }

      final List<DownloadedMediaSummary> verifiedSummaries = [];
      final Set<String> seenMediaKeys = {};

      Future<void> processMediaDir(
        Directory mediaEntity,
        String extName,
        String type,
      ) async {
        final folderName = p.basename(mediaEntity.path);
        final key = '${type}_${extName}_$folderName';
        final existingSummary =
            summaryMap[key] ?? summaryMap['${type}_$folderName'];
        var title = existingSummary?.title.isNotEmpty == true
            ? existingSummary!.title
            : folderName;
        var poster = existingSummary?.poster;

        final hasContent = await _syncMediaFolderMeta(
          mediaDir: mediaEntity.path,
          ext: extName,
          title: title,
          mediaType: type,
          rootPath: root.path,
        );

        String? mediaId;
        if (type == 'Anime') {
          final cached = getCachedMediaMeta(
            extName,
            title,
            folderName: folderName,
          );
          final m = cached?.media;
          if (m != null) {
            mediaId = m.mediaId;
            if (poster == null || poster.isEmpty) {
              poster = (m.poster?.isNotEmpty == true) ? m.poster : m.cover;
            }
            if (title == folderName && m.name?.isNotEmpty == true) {
              title = m.name!;
            }
            if (cached != null) {
              _cacheMediaMeta(
                extName,
                cached,
                title: title,
                folderName: folderName,
              );
            }
          }
        } else {
          final cached = getCachedMangaMeta(
            extName,
            title,
            folderName: folderName,
          );
          final m = cached?.media;
          if (m != null) {
            mediaId = m.mediaId;
            if (poster == null || poster.isEmpty) {
              poster = (m.poster?.isNotEmpty == true) ? m.poster : m.cover;
            }
            if (title == folderName && m.name?.isNotEmpty == true) {
              title = m.name!;
            }
            if (cached != null) {
              _cacheMangaMeta(
                extName,
                cached,
                title: title,
                folderName: folderName,
              );
            }
          }
        }

        if (hasContent) {
          final dedupKey = (mediaId != null && mediaId.isNotEmpty)
              ? '${type}_id_$mediaId'
              : '${type}_${folderName.toLowerCase()}';
          if (seenMediaKeys.add(dedupKey)) {
            verifiedSummaries.add(DownloadedMediaSummary(
              title: title,
              poster: poster,
              extensionName: extName,
              folderName: folderName,
              mediaType: type,
            ));
          }
        }
      }

      for (final type in ['Anime', 'Manga']) {
        final typeDir = Directory(p.join(root.path, type));
        if (!await typeDir.exists()) continue;

        await for (final extEntity in typeDir.list()) {
          if (extEntity is! Directory) continue;
          final extName = p.basename(extEntity.path);

          if (await isFlatMediaDir(extEntity, type)) {
            await processMediaDir(extEntity, 'AnymeX', type);
            continue;
          }

          await for (final mediaEntity in extEntity.list()) {
            if (mediaEntity is! Directory) continue;
            await processMediaDir(mediaEntity, extName, type);
          }
        }
      }

      await _withFileLock(indexFile.path, () async {
        await _atomicWriteFile(
          indexFile,
          jsonEncode(
              {'items': verifiedSummaries.map((i) => i.toJson()).toList()}),
        );
        downloadedMedia.value = verifiedSummaries;
      });
    } catch (e) {
      debugPrint('DownloadController: error resyncing downloads: $e');
    }
  }

  Future<bool> _syncMediaFolderMeta({
    required String mediaDir,
    required String ext,
    required String title,
    required String mediaType,
    required String rootPath,
  }) async {
    final dir = Directory(mediaDir);
    if (!await dir.exists()) return false;
    final metaFile = File(p.join(mediaDir, 'metadata.json'));
    final folderName = p.basename(mediaDir);

    return _withFileLock(metaFile.path, () async {
      if (!await dir.exists()) return false;
      if (mediaType == 'Anime') {
        DownloadedMediaMeta meta = const DownloadedMediaMeta(episodes: []);
        if (await metaFile.exists()) {
          try {
            final raw = jsonDecode(await metaFile.readAsString())
                as Map<String, dynamic>;
            meta = DownloadedMediaMeta.fromJson(raw, rootPath: rootPath);
          } catch (_) {}
        }

        final verifiedEpisodes = <DownloadedEpisodeMeta>[];
        final existingFileNames = <String>{};
        final existingFilePaths = <String>{};

        for (final epMeta in meta.episodes) {
          String epFilePath = epMeta.filePath.isNotEmpty
              ? epMeta.filePath
              : p.join(mediaDir, epMeta.fileName);
          var file = File(epFilePath);
          if (!await file.exists() || await file.length() == 0) {
            final fallbackPath = p.join(
                mediaDir,
                epMeta.fileName.isNotEmpty
                    ? epMeta.fileName
                    : p.basename(epFilePath));
            final fallbackFile = File(fallbackPath);
            if (await fallbackFile.exists() &&
                await fallbackFile.length() > 0) {
              epFilePath = fallbackPath;
              file = fallbackFile;
            }
          }
          if (await file.exists() && await file.length() > 0) {
            final resolvedFileName = epMeta.fileName.isNotEmpty
                ? epMeta.fileName
                : p.basename(epFilePath);
            final existingSubs = epMeta.subtitles;
            final resolvedSubs =
                (existingSubs != null && existingSubs.isNotEmpty)
                    ? existingSubs
                    : (await DownloadPaths.findEpisodeSubtitles(
                        mediaDir: mediaDir,
                        episodeNumber: epMeta.number,
                        episodeFileName: resolvedFileName,
                      ))
                        .map((f) => hive.Track(
                              file: f.path,
                              label: p.basenameWithoutExtension(f.path),
                            ))
                        .toList();
            verifiedEpisodes.add(epMeta.filePath == epFilePath &&
                    epMeta.subtitles == resolvedSubs
                ? epMeta
                : DownloadedEpisodeMeta(
                    episode: epMeta.episode,
                    fileName: resolvedFileName,
                    downloadedAt: epMeta.downloadedAt,
                    filePath: epFilePath,
                    quality: epMeta.quality,
                    subtitles: resolvedSubs,
                  ));
            if (epMeta.fileName.isNotEmpty) {
              existingFileNames.add(epMeta.fileName);
            }
            existingFilePaths.add(p.normalize(epFilePath));
          }
        }

        if (await dir.exists()) {
          await for (final entity in dir.list()) {
            if (entity is File) {
              final fileName = p.basename(entity.path);
              final extName = p.extension(fileName).toLowerCase();
              if (['.mp4', '.mkv', '.avi', '.webm', '.mov', '.ts', '.m3u8']
                      .contains(extName) &&
                  !fileName.startsWith('.')) {
                if (!existingFileNames.contains(fileName) &&
                    !existingFilePaths.contains(p.normalize(entity.path)) &&
                    await entity.length() > 0) {
                  final epNum = _parseEpisodeNumberFromFileName(fileName);
                  final season = _parseSeasonFromFileName(fileName);
                  final sortMap = <String, String>{};
                  if (season != null) sortMap['season'] = season;
                  final subs = (await DownloadPaths.findEpisodeSubtitles(
                    mediaDir: mediaDir,
                    episodeNumber: epNum,
                    episodeFileName: fileName,
                  ))
                      .map((f) => hive.Track(
                            file: f.path,
                            label: p.basenameWithoutExtension(f.path),
                          ))
                      .toList();

                  final newEp = DownloadedEpisodeMeta(
                    episode: Episode(
                      number: epNum,
                      title: Get.context?.l10n.episode3(epNum.toString()) ??
                          'Episode $epNum',
                      sortKeys: sortMap.keys.toList(),
                      sortVals: sortMap.values.toList(),
                    ),
                    fileName: fileName,
                    downloadedAt:
                        entity.lastModifiedSync().millisecondsSinceEpoch,
                    filePath: entity.path,
                    subtitles: subs,
                  );
                  verifiedEpisodes.add(newEp);
                  existingFileNames.add(fileName);
                  existingFilePaths.add(p.normalize(entity.path));
                }
              }
            }
          }
        }

        verifiedEpisodes.sort((a, b) {
          final aNum = double.tryParse(a.number) ?? 0.0;
          final bNum = double.tryParse(b.number) ?? 0.0;
          return aNum.compareTo(bNum);
        });

        final updatedMeta = DownloadedMediaMeta(
          episodes: verifiedEpisodes,
          watchedProgress: meta.watchedProgress,
          media: meta.media,
          layoutVersion: meta.layoutVersion,
        );

        final hasActiveAnime = activeTasks.any((t) =>
            t.extensionName.toLowerCase() == ext.toLowerCase() &&
            t.mediaTitle.toLowerCase() == title.toLowerCase());

        _cacheMediaMeta(
          ext,
          updatedMeta,
          title: title,
          folderName: folderName,
        );

        if (verifiedEpisodes.isNotEmpty ||
            hasActiveAnime ||
            meta.media != null) {
          await _atomicWriteFile(
            metaFile,
            jsonEncode(updatedMeta.toJson(rootPath: rootPath)),
          );
          return verifiedEpisodes.isNotEmpty;
        } else {
          if (await metaFile.exists()) await metaFile.delete();
          mediaMetaCache.remove(_cacheKey(ext, title));
          mediaMetaCache.remove(_cacheKey(ext, folderName));
          return false;
        }
      } else {
        DownloadedMangaMeta meta = const DownloadedMangaMeta(chapters: []);
        if (await metaFile.exists()) {
          try {
            final raw = jsonDecode(await metaFile.readAsString())
                as Map<String, dynamic>;
            meta = DownloadedMangaMeta.fromJson(raw, rootPath: rootPath);
          } catch (_) {}
        }

        final verifiedChapters = <DownloadedChapterMeta>[];
        final existingDirs = <String>{};

        for (final chMeta in meta.chapters) {
          String chDir = chMeta.imageDir;
          var chDirectory = Directory(chDir);
          if (!await chDirectory.exists()) {
            final fallbackDir = p.join(mediaDir, p.basename(chDir));
            if (await Directory(fallbackDir).exists()) {
              chDir = fallbackDir;
              chDirectory = Directory(fallbackDir);
            }
          }
          if (await chDirectory.exists()) {
            final hasImages = await chDirectory.list().any((e) =>
                e is File &&
                _mangaImageExtensions
                    .contains(p.extension(e.path).toLowerCase()));
            if (hasImages) {
              chMeta.chapter.localPath = chDir;
              if (chMeta.chapter.link == null ||
                  chMeta.chapter.link!.isEmpty) {
                chMeta.chapter.link = chDir;
              }
              verifiedChapters.add(chMeta.imageDir == chDir
                  ? chMeta
                  : DownloadedChapterMeta(
                      chapter: chMeta.chapter,
                      imageDir: chDir,
                      pageCount: chMeta.pageCount,
                      downloadedAt: chMeta.downloadedAt,
                    ));
              existingDirs.add(p.normalize(chDir));
            }
          }
        }

        // Never treat a directory currently owned by an unfinished or failed
        // chapter download task as a completed orphan download.
        final unfinishedTaskDirs = <String>{};
        for (final t in activeMangaTasks) {
          if (t.status != MangaDownloadStatus.completed &&
              t.status != MangaDownloadStatus.cancelled &&
              t.chapterDirPath != null &&
              t.chapterDirPath!.isNotEmpty) {
            unfinishedTaskDirs.add(p.normalize(t.chapterDirPath!));
          }
        }

        if (await dir.exists()) {
          await for (final entity in dir.list()) {
            if (entity is Directory &&
                !p.basename(entity.path).startsWith('temp_')) {
              final normPath = p.normalize(entity.path);
              if (!existingDirs.contains(normPath) &&
                  !unfinishedTaskDirs.contains(normPath)) {
                final imageCount = await entity
                    .list()
                    .where((e) =>
                        e is File &&
                        _mangaImageExtensions
                            .contains(p.extension(e.path).toLowerCase()))
                    .length;
                if (imageCount > 0) {
                  final chNum =
                      _parseChapterNumberFromDir(p.basename(entity.path));
                  final newCh = DownloadedChapterMeta(
                    chapter: Chapter(
                      number: chNum,
                      title:
                          'Chapter ${chNum != null && chNum % 1 == 0 ? chNum.toInt() : chNum}',
                      link: entity.path,
                      localPath: entity.path,
                    ),
                    imageDir: entity.path,
                    pageCount: imageCount,
                    downloadedAt:
                        entity.statSync().modified.millisecondsSinceEpoch,
                  );
                  verifiedChapters.add(newCh);
                  existingDirs.add(normPath);
                }
              }
            }
          }
        }

        verifiedChapters.sort((a, b) {
          final aNum = a.chapter.number ?? 0.0;
          final bNum = b.chapter.number ?? 0.0;
          return aNum.compareTo(bNum);
        });

        final updatedMeta = DownloadedMangaMeta(
          chapters: verifiedChapters,
          media: meta.media,
          layoutVersion: meta.layoutVersion,
        );

        final hasActiveManga = activeMangaTasks.any((t) =>
            t.extensionName.toLowerCase() == ext.toLowerCase() &&
            t.mediaTitle.toLowerCase() == title.toLowerCase());

        _cacheMangaMeta(
          ext,
          updatedMeta,
          title: title,
          folderName: folderName,
        );

        if (verifiedChapters.isNotEmpty ||
            hasActiveManga ||
            meta.media != null) {
          await _atomicWriteFile(
            metaFile,
            jsonEncode(updatedMeta.toJson(rootPath: rootPath)),
          );
          return verifiedChapters.isNotEmpty;
        } else {
          if (await metaFile.exists()) await metaFile.delete();
          mangaMetaCache.remove(_cacheKey(ext, title));
          mangaMetaCache.remove(_cacheKey(ext, folderName));
          return false;
        }
      }
    });
  }

  String _parseEpisodeNumberFromFileName(String fileName) {
    final nameWithoutExt = p.basenameWithoutExtension(fileName);
    final matchEp =
        RegExp(r'(?:EP|Episode[_\s]*)(\d+(?:\.\d+)?)', caseSensitive: false)
            .firstMatch(nameWithoutExt);
    if (matchEp != null) {
      return matchEp.group(1)!;
    }
    final numberMatch = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(nameWithoutExt);
    if (numberMatch != null) {
      return numberMatch.group(1)!;
    }
    return '1';
  }

  String? _parseSeasonFromFileName(String fileName) {
    final nameWithoutExt = p.basenameWithoutExtension(fileName);
    final match =
        RegExp(r'S(\d+)_', caseSensitive: false).firstMatch(nameWithoutExt);
    return match?.group(1);
  }

  double? _parseChapterNumberFromDir(String dirName) {
    final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(dirName);
    if (match != null) {
      return double.tryParse(match.group(1)!);
    }
    return 1.0;
  }

  Future<void> updateEpisodeProgress(
    String ext,
    String title,
    String epNumber,
    Map<String, String> sortMap,
    int timestampMs,
    int durationMs,
  ) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Anime',
      title: title,
      extensionName: ext,
    );
    if (resolved == null) return;
    final targetExt = resolved.extensionName;
    final metaFile = File(p.join(resolved.dirPath, 'metadata.json'));
    if (!await metaFile.exists()) return;

    await _withFileLock(metaFile.path, () async {
      if (!await metaFile.exists()) return;
      final raw =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      final meta = DownloadedMediaMeta.fromJson(raw, rootPath: root.path);

      final updatedEps = meta.episodes.map((ep) {
        if (ep.number == epNumber && _mapsEqual(ep.sortMap, sortMap)) {
          ep.episode.timeStampInMilliseconds = timestampMs;
          ep.episode.durationInMilliseconds = durationMs;
          ep.episode.lastWatchedTime = DateTime.now().millisecondsSinceEpoch;
        }
        return ep;
      }).toList();

      final updated = DownloadedMediaMeta(
        episodes: updatedEps,
        watchedProgress: meta.watchedProgress,
        media: meta.media,
        layoutVersion: meta.layoutVersion,
      );
      await _atomicWriteFile(
        metaFile,
        jsonEncode(updated.toJson(rootPath: root.path)),
      );
      _cacheMediaMeta(
        targetExt,
        updated,
        title: title,
        folderName: p.basename(resolved.dirPath),
      );
    });
    await _loadIndex();
  }

  Future<void> updateChapterProgress(
    String ext,
    String title,
    String chapterNumber,
    int pageNumber,
    int totalPages,
  ) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Manga',
      title: title,
      extensionName: ext,
    );
    if (resolved == null) return;
    final targetExt = resolved.extensionName;
    final metaFile = File(p.join(resolved.dirPath, 'metadata.json'));
    if (!await metaFile.exists()) return;

    await _withFileLock(metaFile.path, () async {
      if (!await metaFile.exists()) return;
      final raw =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      final meta = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);

      final updatedChapters = meta.chapters.map((ch) {
        final chNum = ch.chapter.number?.toString();
        if (chNum == chapterNumber) {
          ch.chapter.pageNumber = pageNumber;
          ch.chapter.totalPages = totalPages;
          ch.chapter.lastReadTime = DateTime.now().millisecondsSinceEpoch;
        }
        return ch;
      }).toList();

      final updated = DownloadedMangaMeta(
        chapters: updatedChapters,
        media: meta.media,
        layoutVersion: meta.layoutVersion,
      );
      await _atomicWriteFile(
        metaFile,
        jsonEncode(updated.toJson(rootPath: root.path)),
      );
      _cacheMangaMeta(
        targetExt,
        updated,
        title: title,
        folderName: p.basename(resolved.dirPath),
      );
    });
  }

  Future<DownloadedMediaMeta?> getMediaMeta(String ext, String title) =>
      _loadMediaMeta(ext, title);

  Future<DownloadedMediaMeta?> _loadMediaMeta(
    String ext,
    String title, {
    String? mediaId,
  }) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Anime',
      title: title,
      extensionName: ext,
      mediaId: mediaId,
    );
    if (resolved == null) return null;
    final mediaDir = resolved.dirPath;
    final targetExt = resolved.extensionName;
    await _syncMediaFolderMeta(
      mediaDir: mediaDir,
      ext: targetExt,
      title: title,
      mediaType: 'Anime',
      rootPath: root.path,
    );
    final metaFile = File(p.join(mediaDir, 'metadata.json'));
    if (!await metaFile.exists()) return null;
    final raw =
        jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    final result = DownloadedMediaMeta.fromJson(raw, rootPath: root.path);
    _cacheMediaMeta(
      targetExt,
      result,
      title: title,
      folderName: p.basename(mediaDir),
    );
    return result;
  }

  Future<void> deleteMedia(
    String ext,
    String title, {
    String mediaType = 'Anime',
    String? displayTitle,
  }) async {
    final root = await _getRootDir();
    final sExt = DownloadPaths.sanitizeSegment(ext);
    final sTitle = DownloadPaths.sanitizeSegment(title);
    final candidates = <String>{
      p.join(root.path, mediaType, sTitle),
      p.join(root.path, mediaType, 'AnymeX', sTitle),
      p.join(root.path, mediaType, sExt, sTitle),
      p.join(root.path, sExt, sTitle),
    };
    final isSafeRawSegment = title.isNotEmpty &&
        p.basename(title) == title &&
        title != '.' &&
        title != '..';
    if (isSafeRawSegment && title != sTitle) {
      candidates.addAll([
        p.join(root.path, mediaType, title),
        p.join(root.path, mediaType, 'AnymeX', title),
        p.join(root.path, mediaType, sExt, title),
        p.join(root.path, sExt, title),
      ]);
    }
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: mediaType,
      title: title,
      extensionName: ext,
    );
    if (resolved != null) {
      candidates.add(resolved.dirPath);
    }
    for (final path in candidates) {
      final dir = Directory(path);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        await DownloadPaths.pruneEmptyParentDirs(dir, root.path);
      }
    }
    final cache = mediaType == 'Manga' ? mangaMetaCache : mediaMetaCache;
    for (final v in _titleKeyVariants(title, folderName: displayTitle)) {
      cache.remove(_cacheKey(ext, v));
      cache.remove(_cacheKey('AnymeX', v));
    }
    await _removeFromGlobalIndex(ext, title, mediaType: mediaType);
    if (ext != 'AnymeX') {
      await _removeFromGlobalIndex('AnymeX', title, mediaType: mediaType);
    }
    await _loadIndex();
  }

  Future<void> deleteEpisode(String ext, String title, String epNumber,
      Map<String, String> sortMap) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Anime',
      title: title,
      extensionName: ext,
    );
    if (resolved == null) return;
    final targetExt = resolved.extensionName;
    final metaFile = File(p.join(resolved.dirPath, 'metadata.json'));
    if (!await metaFile.exists()) return;

    await _withFileLock(metaFile.path, () async {
      if (!await metaFile.exists()) return;
      final raw =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      var meta = DownloadedMediaMeta.fromJson(raw, rootPath: root.path);

      final ep = meta.episodes.firstWhereOrNull(
        (e) => e.number == epNumber && _mapsEqual(e.sortMap, sortMap),
      );
      if (ep != null) {
        final epFile = File(ep.filePath);
        if (await epFile.exists()) await epFile.delete();
        for (final sub in ep.subtitles ?? const []) {
          final subPath = sub.file;
          if (subPath != null && subPath.isNotEmpty) {
            final subFile = File(subPath);
            if (await subFile.exists()) await subFile.delete();
          }
        }
      }

      meta = DownloadedMediaMeta(
        episodes: meta.episodes
            .where(
              (e) => !(e.number == epNumber && _mapsEqual(e.sortMap, sortMap)),
            )
            .toList(),
        watchedProgress: meta.watchedProgress,
        media: meta.media,
        layoutVersion: meta.layoutVersion,
      );
      await _atomicWriteFile(
        metaFile,
        jsonEncode(meta.toJson(rootPath: root.path)),
      );
      _cacheMediaMeta(
        targetExt,
        meta,
        title: title,
        folderName: p.basename(resolved.dirPath),
      );
    });
    await _loadIndex();
  }

  Future<void> deleteChapter(
    String ext,
    String title,
    double? chapterNum, {
    String? chapterLink,
    String? chapterTitle,
    String? imageDir,
  }) async {
    final root = await _getRootDir();
    final resolved = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: 'Manga',
      title: title,
      extensionName: ext,
    );
    if (resolved == null) return;
    final targetExt = resolved.extensionName;
    final metaFile = File(p.join(resolved.dirPath, 'metadata.json'));
    if (!await metaFile.exists()) return;

    await _withFileLock(metaFile.path, () async {
      if (!await metaFile.exists()) return;
      final raw =
          jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      var meta = DownloadedMangaMeta.fromJson(raw, rootPath: root.path);

      bool matches(DownloadedChapterMeta c) {
        if (imageDir != null &&
            imageDir.isNotEmpty &&
            p.normalize(c.imageDir) == p.normalize(imageDir)) {
          return true;
        }
        return chaptersMatch(
          c.chapter,
          number: chapterNum,
          link: chapterLink,
          title: chapterTitle,
        );
      }

      final ch = meta.chapters.firstWhereOrNull(matches);

      if (ch != null) {
        final chDir = Directory(ch.imageDir);
        if (await chDir.exists()) await chDir.delete(recursive: true);
      }

      meta = DownloadedMangaMeta(
        chapters: meta.chapters.where((c) => !matches(c)).toList(),
        media: meta.media,
        layoutVersion: meta.layoutVersion,
      );

      await _atomicWriteFile(
        metaFile,
        jsonEncode(meta.toJson(rootPath: root.path)),
      );
      _cacheMangaMeta(
        targetExt,
        meta,
        title: title,
        folderName: p.basename(resolved.dirPath),
      );
    });
    await _loadIndex();
  }

  Future<void> _removeFromGlobalIndex(
    String ext,
    String title, {
    String? mediaType,
  }) async {
    final root = await _getRootDir();
    final indexFile = await _getStateFile(
      'metadata.json',
      rootPath: root.path,
    );
    if (!await indexFile.exists()) return;

    await _withFileLock(indexFile.path, () async {
      if (!await indexFile.exists()) return;
      final raw =
          jsonDecode(await indexFile.readAsString()) as Map<String, dynamic>;
      final items = (raw['items'] as List<dynamic>? ?? [])
          .map((e) => e as Map<String, dynamic>)
          .where((i) {
            if (mediaType != null && i['mediaType'] != mediaType) {
              return true;
            }
            return !(i['extensionName'] == ext &&
                (i['folderName'] == title || i['title'] == title));
          })
          .toList();
      await _atomicWriteFile(indexFile, jsonEncode({'items': items}));
    });
  }

  bool _mapsEqual(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (a[key] != b[key]) return false;
    }
    return true;
  }

  List<ActiveDownloadTask> get pendingOrActiveTasks => activeTasks
      .where((t) =>
          t.status == DownloadStatus.queued ||
          t.status == DownloadStatus.downloading)
      .toList();

  List<ActiveMangaDownloadTask> get pendingOrActiveMangaTasks =>
      activeMangaTasks
          .where((t) =>
              t.status == MangaDownloadStatus.queued ||
              t.status == MangaDownloadStatus.fetchingPages ||
              t.status == MangaDownloadStatus.downloading)
          .toList();

  Future<void> manualSelectServerForTask(
      ActiveDownloadTask task, hive.Video selectedVideo) async {
    task.videoUrl = selectedVideo.url ?? selectedVideo.originalUrl ?? '';
    task.videoHeaders = selectedVideo.headers ?? {};
    task.status = DownloadStatus.queued;

    if (selectedVideo.subtitles != null &&
        selectedVideo.subtitles!.isNotEmpty) {
      await _downloadSubtitles(task, selectedVideo.subtitles!);
    }

    activeTasks.refresh();
    _saveActiveTasks();

    _runEpisodeDownload(task: task);
  }

  Future<void> _downloadSubtitles(
      ActiveDownloadTask task, List<hive.Track> subs) async {
    try {
      final root = await _getRootDir();
      final mediaDir = await DownloadPaths.resolveTargetTitleDir(
        rootPath: root.path,
        mediaType: 'Anime',
        title: task.mediaTitle,
        extensionName: task.extensionName,
        mediaId: task.media?.mediaId,
      );
      final epStem = 'Episode_${DownloadPaths.sanitizeSegment(task.episode.number)}';

      final localSubs = <hive.Track>[];
      for (final sub in subs) {
        if (sub.file == null || sub.file!.isEmpty) continue;

        try {
          final ext = MediaDownloader.getSubtitleExtension(sub.file!);
          final safeLabel =
              DownloadPaths.sanitizeSegment(sub.label ?? 'Unknown');
          final fileName = '$epStem.$safeLabel$ext';
          final filePath = p.join(mediaDir.dirPath, fileName);
          final response = await http.get(Uri.parse(sub.file!));
          if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
            await File(filePath).writeAsBytes(response.bodyBytes);
            localSubs.add(hive.Track(
              file: filePath,
              label: sub.label,
            ));
          }
        } catch (e) {
          debugPrint('Error downloading subtitle ${sub.label}: $e');
        }
      }
      if (localSubs.isNotEmpty) {
        task.subtitles = localSubs;
      }
    } catch (e) {
      debugPrint('Error creating subtitle directory: $e');
    }
  }
}

class _ScrapeRequest {
  final ActiveDownloadTask task;
  final Source source;
  final String preferredQuality;

  _ScrapeRequest({
    required this.task,
    required this.source,
    required this.preferredQuality,
  });
}

class _MangaScrapeRequest {
  final ActiveMangaDownloadTask task;
  final Source source;
  final bool forceCookieSync;

  _MangaScrapeRequest({
    required this.task,
    required this.source,
    this.forceCookieSync = false,
  });
}

class _EarlyExitException implements Exception {}
