import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Where translated outputs synced from Better Koharu are placed in Mangayomi.
enum KoharuOutputDestination {
  /// A dedicated named local folder (default: `Koharu Translated`),
  /// automatically registered in Mangayomi's local library folders.
  dedicatedLocalFolder,

  /// Mangayomi's default `local/` library folder.
  defaultLocalLibrary,

  /// A user-chosen custom folder (also registered as a local folder when syncing).
  customFolder,
}

enum KoharuExportImageFormat { png, jpeg, webp }

/// Persistent user configuration for Better Koharu integration.
class KoharuSettings {
  const KoharuSettings({
    this.enabled = true,
    this.koharuAppPath = '/Applications/Better Koharu.app',
    this.projectsDirectory = '',
    this.appSupportDirectory = '',
    this.configTomlPath = '',
    this.outputDestination = KoharuOutputDestination.dedicatedLocalFolder,
    this.dedicatedFolderName = 'Koharu Translated',
    this.customOutputDirectory = '',
    this.watchedExportDirectory = '',
    this.exportAsCbz = true,
    this.exportImageFormat = KoharuExportImageFormat.png,
    this.autoWatchDisk = true,
    this.autoImportWatchedExports = false,
    this.showLibraryBadges = true,
    this.autoOpenKoharuOnSend = true,
    this.skipDuplicatePagesOnSend = true,
    this.mangaProjectLinks = const {},
    this.chapterProjectLinks = const {},
  });

  final bool enabled;
  final String koharuAppPath;
  final String projectsDirectory;
  final String appSupportDirectory;
  final String configTomlPath;
  final KoharuOutputDestination outputDestination;
  final String dedicatedFolderName;
  final String customOutputDirectory;
  final String watchedExportDirectory;
  final bool exportAsCbz;
  final KoharuExportImageFormat exportImageFormat;
  final bool autoWatchDisk;
  final bool autoImportWatchedExports;
  final bool showLibraryBadges;
  final bool autoOpenKoharuOnSend;
  final bool skipDuplicatePagesOnSend;

  /// Explicit manga -> Koharu project stem (`name` without `.khr`).
  final Map<String, String> mangaProjectLinks;

  /// Explicit chapter -> Koharu project stem (`name` without `.khr`).
  final Map<String, String> chapterProjectLinks;

  static final Map<String, String> _bundleIdCache = <String, String>{};

  static String get _homeDir =>
      Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '';

  /// Resolves the Tauri/macOS bundle identifier for [resolvedKoharuAppPath],
  /// matching upstream Koharu's `dirs::data_local_dir().join(identifier)` layout.
  String get resolvedBundleIdentifier {
    final appPath = resolvedKoharuAppPath;
    final cached = _bundleIdCache[appPath];
    if (cached != null) return cached;

    String? detected;
    if (Platform.isMacOS) {
      try {
        final plist = File(p.join(appPath, 'Contents', 'Info.plist'));
        if (plist.existsSync()) {
          final raw = plist.readAsStringSync();
          final match = RegExp(
            r'<key>CFBundleIdentifier</key>\s*<string>([^<]+)</string>',
          ).firstMatch(raw);
          final id = match?.group(1)?.trim();
          if (id != null && id.isNotEmpty) {
            detected = id;
          }
        }
      } catch (_) {}
    }

    if (detected == null) {
      final lower = appPath.toLowerCase();
      if (lower.contains('gcp')) {
        detected = 'Koharu.Better.GCP';
      } else if (lower.contains('better')) {
        detected = 'Koharu.Better';
      } else {
        detected = 'Koharu';
      }
    }
    _bundleIdCache[appPath] = detected;
    return detected;
  }

  String get resolvedAppSupportDirectory {
    if (appSupportDirectory.trim().isNotEmpty) {
      return appSupportDirectory.trim();
    }
    final id = resolvedBundleIdentifier;
    if (Platform.isMacOS) {
      return p.join(_homeDir, 'Library', 'Application Support', id);
    }
    if (Platform.isWindows) {
      final localAppData =
          Platform.environment['LOCALAPPDATA'] ??
          p.join(_homeDir, 'AppData', 'Local');
      return p.join(localAppData, id);
    }
    final xdgData = Platform.environment['XDG_DATA_HOME'];
    final base = (xdgData != null && xdgData.isNotEmpty)
        ? xdgData
        : p.join(_homeDir, '.local', 'share');
    return p.join(base, id);
  }

  /// Upstream Koharu stores `.khr` project files in `<app_local_data_dir>/projects`.
  String get resolvedProjectsDirectory => projectsDirectory.trim().isNotEmpty
      ? projectsDirectory.trim()
      : p.join(resolvedAppSupportDirectory, 'projects');

  /// Upstream Koharu (`koharu-config`) stores settings in `~/.koharu/config.toml`.
  String get resolvedConfigTomlPath {
    if (configTomlPath.trim().isNotEmpty) {
      return configTomlPath.trim();
    }
    final upstream = p.join(_homeDir, '.koharu', 'config.toml');
    if (File(upstream).existsSync()) {
      return upstream;
    }
    final legacyBetter = p.join(_homeDir, '.better-koharu', 'config.toml');
    if (File(legacyBetter).existsSync()) {
      return legacyBetter;
    }
    final legacyGcp = p.join(_homeDir, '.better-koharu-gcp', 'config.toml');
    if (File(legacyGcp).existsSync()) {
      return legacyGcp;
    }
    return upstream;
  }

  String get resolvedKoharuAppPath {
    final trimmed = koharuAppPath.trim();
    if (trimmed.isEmpty) {
      return '/Applications/Better Koharu.app';
    }
    if (Platform.isMacOS &&
        trimmed == '/Applications/Better Koharu GCP.app' &&
        !Directory(trimmed).existsSync() &&
        Directory('/Applications/Better Koharu.app').existsSync()) {
      return '/Applications/Better Koharu.app';
    }
    return trimmed;
  }

  KoharuSettings copyWith({
    bool? enabled,
    String? koharuAppPath,
    String? projectsDirectory,
    String? appSupportDirectory,
    String? configTomlPath,
    KoharuOutputDestination? outputDestination,
    String? dedicatedFolderName,
    String? customOutputDirectory,
    String? watchedExportDirectory,
    bool? exportAsCbz,
    KoharuExportImageFormat? exportImageFormat,
    bool? autoWatchDisk,
    bool? autoImportWatchedExports,
    bool? showLibraryBadges,
    bool? autoOpenKoharuOnSend,
    bool? skipDuplicatePagesOnSend,
    Map<String, String>? mangaProjectLinks,
    Map<String, String>? chapterProjectLinks,
  }) {
    return KoharuSettings(
      enabled: enabled ?? this.enabled,
      koharuAppPath: koharuAppPath ?? this.koharuAppPath,
      projectsDirectory: projectsDirectory ?? this.projectsDirectory,
      appSupportDirectory: appSupportDirectory ?? this.appSupportDirectory,
      configTomlPath: configTomlPath ?? this.configTomlPath,
      outputDestination: outputDestination ?? this.outputDestination,
      dedicatedFolderName: dedicatedFolderName ?? this.dedicatedFolderName,
      customOutputDirectory:
          customOutputDirectory ?? this.customOutputDirectory,
      watchedExportDirectory:
          watchedExportDirectory ?? this.watchedExportDirectory,
      exportAsCbz: exportAsCbz ?? this.exportAsCbz,
      exportImageFormat: exportImageFormat ?? this.exportImageFormat,
      autoWatchDisk: autoWatchDisk ?? this.autoWatchDisk,
      autoImportWatchedExports:
          autoImportWatchedExports ?? this.autoImportWatchedExports,
      showLibraryBadges: showLibraryBadges ?? this.showLibraryBadges,
      autoOpenKoharuOnSend: autoOpenKoharuOnSend ?? this.autoOpenKoharuOnSend,
      skipDuplicatePagesOnSend:
          skipDuplicatePagesOnSend ?? this.skipDuplicatePagesOnSend,
      mangaProjectLinks: mangaProjectLinks ?? this.mangaProjectLinks,
      chapterProjectLinks: chapterProjectLinks ?? this.chapterProjectLinks,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'koharuAppPath': koharuAppPath,
    'projectsDirectory': projectsDirectory,
    'appSupportDirectory': appSupportDirectory,
    'configTomlPath': configTomlPath,
    'outputDestination': outputDestination.name,
    'dedicatedFolderName': dedicatedFolderName,
    'customOutputDirectory': customOutputDirectory,
    'watchedExportDirectory': watchedExportDirectory,
    'exportAsCbz': exportAsCbz,
    'exportImageFormat': exportImageFormat.name,
    'autoWatchDisk': autoWatchDisk,
    'autoImportWatchedExports': autoImportWatchedExports,
    'showLibraryBadges': showLibraryBadges,
    'autoOpenKoharuOnSend': autoOpenKoharuOnSend,
    'skipDuplicatePagesOnSend': skipDuplicatePagesOnSend,
    'mangaProjectLinks': mangaProjectLinks,
    'chapterProjectLinks': chapterProjectLinks,
  };

  factory KoharuSettings.fromJson(Map<String, dynamic> json) {
    final destStr = json['outputDestination'] as String?;
    final dest = KoharuOutputDestination.values.firstWhere(
      (e) => e.name == destStr,
      orElse: () => KoharuOutputDestination.dedicatedLocalFolder,
    );
    final fmtStr = json['exportImageFormat'] as String?;
    final fmt = KoharuExportImageFormat.values.firstWhere(
      (e) => e.name == fmtStr,
      orElse: () => KoharuExportImageFormat.png,
    );
    return KoharuSettings(
      enabled: json['enabled'] as bool? ?? true,
      koharuAppPath:
          json['koharuAppPath'] as String? ??
          '/Applications/Better Koharu.app',
      projectsDirectory: json['projectsDirectory'] as String? ?? '',
      appSupportDirectory: json['appSupportDirectory'] as String? ?? '',
      configTomlPath: json['configTomlPath'] as String? ?? '',
      outputDestination: dest,
      dedicatedFolderName:
          json['dedicatedFolderName'] as String? ?? 'Koharu Translated',
      customOutputDirectory: json['customOutputDirectory'] as String? ?? '',
      watchedExportDirectory: json['watchedExportDirectory'] as String? ?? '',
      exportAsCbz: json['exportAsCbz'] as bool? ?? true,
      exportImageFormat: fmt,
      autoWatchDisk: json['autoWatchDisk'] as bool? ?? true,
      autoImportWatchedExports:
          json['autoImportWatchedExports'] as bool? ?? false,
      showLibraryBadges: json['showLibraryBadges'] as bool? ?? true,
      autoOpenKoharuOnSend: json['autoOpenKoharuOnSend'] as bool? ?? true,
      skipDuplicatePagesOnSend:
          json['skipDuplicatePagesOnSend'] as bool? ?? true,
      mangaProjectLinks: _decodeStringMap(json['mangaProjectLinks']),
      chapterProjectLinks: _decodeStringMap(json['chapterProjectLinks']),
    );
  }

  static Map<String, String> _decodeStringMap(Object? raw) {
    if (raw is! Map) return const {};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.key is String && entry.value is String) {
        out[entry.key as String] = entry.value as String;
      }
    }
    return Map.unmodifiable(out);
  }

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Summary of `~/.koharu/config.toml` relevant to AnymeX.
class KoharuAppConfigInfo {
  const KoharuAppConfigInfo({
    this.translationProvider,
    this.translationModel,
    this.targetLanguage,
    this.detectionModel,
    this.ocrModel,
    this.inpaintingModel,
    this.fontFamilies = const ['CCWildWords'],
    this.batching,
    this.pagesPerRequest,
    this.parallelRequests,
  });

  final String? translationProvider;
  final String? translationModel;
  final String? targetLanguage;
  final String? detectionModel;
  final String? ocrModel;
  final String? inpaintingModel;
  final List<String> fontFamilies;
  final String? batching;
  final int? pagesPerRequest;
  final int? parallelRequests;

  static const Map<String, String> _detectorNames = {
    'koharu-layout-highres': 'Koharu Layout HighRes',
  };

  static const Map<String, String> _recognizerNames = {
    'hayai-ocr': 'Hayai OCR',
    'manga-ocr-ar': 'Manga OCR AR',
    'baberu-ocr': 'Baberu OCR',
  };

  static const Map<String, String> _inpainterNames = {
    'lama': 'LaMa',
    'flux3-klein': 'FLUX.3 Klein',
    'qwen-image': 'Qwen-Image 2.1 Turbo',
    'qwen-image-uncensored': 'Qwen-Image 2.1 Uncensored',
    'ideogram-4.6': 'Ideogram 4.6 dev',
  };

  String? get detectionDisplayLabel =>
      _formatModelLabel(detectionModel, _detectorNames);

  String? get ocrDisplayLabel =>
      _formatModelLabel(ocrModel, _recognizerNames);

  String? get inpaintingDisplayLabel =>
      _formatModelLabel(inpaintingModel, _inpainterNames);

  static String? _formatModelLabel(String? id, Map<String, String> names) {
    final trimmed = id?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    final friendly = names[trimmed];
    return friendly != null ? '$friendly ($trimmed)' : trimmed;
  }
}

class KoharuExportRecord {
  const KoharuExportRecord({
    required this.atMs,
    required this.format,
    required this.order,
    required this.pageEpochs,
  });

  final int atMs;
  final String format;
  final int order;
  final Map<String, int> pageEpochs;

  DateTime get exportedAt => DateTime.fromMillisecondsSinceEpoch(atMs);
}

class KoharuLastRunRecord {
  const KoharuLastRunRecord({
    required this.id,
    required this.state,
    this.endedMs,
    this.failure,
  });

  final String id;
  final String state; // "finished" | "failed" | "stopped" | ...
  final int? endedMs;
  final String? failure;

  bool get isFailed => state == 'failed' || (failure?.isNotEmpty ?? false);
  bool get isFinished => state == 'finished';
  DateTime? get endedAt =>
      endedMs == null ? null : DateTime.fromMillisecondsSinceEpoch(endedMs!);
}

class KoharuRunSettingsRecord {
  const KoharuRunSettingsRecord({
    this.provider,
    this.model,
    this.scope,
    this.stages = const [],
  });

  final String? provider;
  final String? model;
  final String? scope;
  final List<String> stages;
}

class KoharuPageOverview {
  const KoharuPageOverview({
    required this.id,
    required this.index,
    required this.label,
    required this.width,
    required this.height,
    required this.epoch,
    this.sourceBlobPath,
    required this.hasDetection,
    required this.hasOcr,
    required this.hasInpainting,
    required this.hasTranslation,
    required this.textBlockCount,
    required this.translatedBlockCount,
  });

  final String id;
  final int index;
  final String label;
  final double width;
  final double height;
  final int epoch;
  final String? sourceBlobPath;
  final bool hasDetection;
  final bool hasOcr;
  final bool hasInpainting;
  final bool hasTranslation;
  final int textBlockCount;
  final int translatedBlockCount;

  factory KoharuPageOverview.fromJson(Map<String, dynamic> json) {
    return KoharuPageOverview(
      id: json['id'] as String? ?? '',
      index: (json['index'] as num?)?.toInt() ?? 0,
      label: json['label'] as String? ?? '',
      width: (json['width'] as num?)?.toDouble() ?? 0,
      height: (json['height'] as num?)?.toDouble() ?? 0,
      epoch: (json['epoch'] as num?)?.toInt() ?? 0,
      sourceBlobPath: json['sourceBlobPath'] as String?,
      hasDetection: json['hasDetection'] as bool? ?? false,
      hasOcr: json['hasOcr'] as bool? ?? false,
      hasInpainting: json['hasInpainting'] as bool? ?? false,
      hasTranslation: json['hasTranslation'] as bool? ?? false,
      textBlockCount: (json['textBlockCount'] as num?)?.toInt() ?? 0,
      translatedBlockCount: (json['translatedBlockCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Complete live status of a `.khr` project enriched with Better Koharu metadata.
class KoharuProjectInfo {
  const KoharuProjectInfo({
    required this.name,
    required this.path,
    required this.documentId,
    required this.revision,
    required this.pageOrderEpoch,
    required this.pageCount,
    required this.detectedPageCount,
    required this.ocrPageCount,
    required this.inpaintedPageCount,
    required this.translatedPageCount,
    required this.totalTextBlocks,
    required this.translatedTextBlocks,
    this.sourceLocale,
    this.targetLocales = const [],
    this.coverBlobPath,
    required this.lastModifiedMs,
    required this.isOpenInKoharu,
    this.pageEpochs = const {},
    this.pages = const [],
    this.exportRecord,
    this.lastRun,
    this.lastPageId,
    this.lastPagesModifiedMs,
    this.runSettings,
  });

  final String name;
  final String path;
  final String documentId;
  final int revision;
  final int pageOrderEpoch;
  final int pageCount;
  final int detectedPageCount;
  final int ocrPageCount;
  final int inpaintedPageCount;
  final int translatedPageCount;
  final int totalTextBlocks;
  final int translatedTextBlocks;
  final String? sourceLocale;
  final List<String> targetLocales;
  final String? coverBlobPath;
  final int lastModifiedMs;
  final bool isOpenInKoharu;
  final Map<String, int> pageEpochs;
  final List<KoharuPageOverview> pages;
  final KoharuExportRecord? exportRecord;
  final KoharuLastRunRecord? lastRun;
  final String? lastPageId;
  final int? lastPagesModifiedMs;
  final KoharuRunSettingsRecord? runSettings;

  DateTime get lastModified =>
      DateTime.fromMillisecondsSinceEpoch(lastModifiedMs);

  double get translationProgress {
    if (totalTextBlocks > 0) {
      return (translatedTextBlocks / totalTextBlocks).clamp(0.0, 1.0);
    }
    if (pageCount > 0) {
      return (translatedPageCount / pageCount).clamp(0.0, 1.0);
    }
    return 0.0;
  }

  int get translationPercent => (translationProgress * 100).round();

  bool get hasAnyTranslation =>
      translatedTextBlocks > 0 || translatedPageCount > 0;

  bool get isFullyTranslated =>
      pageCount > 0 &&
      ((totalTextBlocks > 0 && translatedTextBlocks >= totalTextBlocks) ||
          translatedPageCount >= pageCount);

  bool get isExported => exportRecord != null;

  /// True when the project was modified after its last export in Koharu
  /// (either page order changed or any page's epoch exceeds what was exported).
  bool get hasUnexportedChanges {
    final exp = exportRecord;
    if (exp == null) return hasAnyTranslation;
    if (pageOrderEpoch != exp.order) return true;
    for (final entry in pageEpochs.entries) {
      final exportedEpoch = exp.pageEpochs[entry.key];
      if (exportedEpoch == null || entry.value > exportedEpoch) {
        return true;
      }
    }
    return false;
  }

  int get lastViewedPageIndex {
    if (lastPageId == null) return 0;
    final idx = pages.indexWhere((p) => p.id == lastPageId);
    return idx >= 0 ? idx : 0;
  }

  String get shortBadgeLabel {
    if (lastRun?.isFailed == true) return 'KH !';
    if (isExported && !hasUnexportedChanges) return 'KH ✓';
    if (hasAnyTranslation) return 'KH $translationPercent%';
    return 'KH';
  }

  KoharuProjectInfo copyWith({bool? isOpenInKoharu}) {
    return KoharuProjectInfo(
      name: name,
      path: path,
      documentId: documentId,
      revision: revision,
      pageOrderEpoch: pageOrderEpoch,
      pageCount: pageCount,
      detectedPageCount: detectedPageCount,
      ocrPageCount: ocrPageCount,
      inpaintedPageCount: inpaintedPageCount,
      translatedPageCount: translatedPageCount,
      totalTextBlocks: totalTextBlocks,
      translatedTextBlocks: translatedTextBlocks,
      sourceLocale: sourceLocale,
      targetLocales: targetLocales,
      coverBlobPath: coverBlobPath,
      lastModifiedMs: lastModifiedMs,
      isOpenInKoharu: isOpenInKoharu ?? this.isOpenInKoharu,
      pageEpochs: pageEpochs,
      pages: pages,
      exportRecord: exportRecord,
      lastRun: lastRun,
      lastPageId: lastPageId,
      lastPagesModifiedMs: lastPagesModifiedMs,
      runSettings: runSettings,
    );
  }

  KoharuProjectInfo withMetadata({
    KoharuExportRecord? exportRecord,
    KoharuLastRunRecord? lastRun,
    String? lastPageId,
    int? lastPagesModifiedMs,
    KoharuRunSettingsRecord? runSettings,
  }) {
    return KoharuProjectInfo(
      name: name,
      path: path,
      documentId: documentId,
      revision: revision,
      pageOrderEpoch: pageOrderEpoch,
      pageCount: pageCount,
      detectedPageCount: detectedPageCount,
      ocrPageCount: ocrPageCount,
      inpaintedPageCount: inpaintedPageCount,
      translatedPageCount: translatedPageCount,
      totalTextBlocks: totalTextBlocks,
      translatedTextBlocks: translatedTextBlocks,
      sourceLocale: sourceLocale,
      targetLocales: targetLocales,
      coverBlobPath: coverBlobPath,
      lastModifiedMs: lastModifiedMs,
      isOpenInKoharu: isOpenInKoharu,
      pageEpochs: pageEpochs,
      pages: pages,
      exportRecord: exportRecord ?? this.exportRecord,
      lastRun: lastRun ?? this.lastRun,
      lastPageId: lastPageId ?? this.lastPageId,
      lastPagesModifiedMs: lastPagesModifiedMs ?? this.lastPagesModifiedMs,
      runSettings: runSettings ?? this.runSettings,
    );
  }

  factory KoharuProjectInfo.fromRustJson(Map<String, dynamic> json) {
    final rawEpochs = json['pageEpochs'];
    final epochs = <String, int>{};
    if (rawEpochs is Map) {
      for (final e in rawEpochs.entries) {
        if (e.key is String && e.value is num) {
          epochs[e.key as String] = (e.value as num).toInt();
        }
      }
    }
    final rawPages = json['pages'] as List? ?? const [];
    final rawTargets = json['targetLocales'] as List? ?? const [];
    return KoharuProjectInfo(
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '',
      documentId: json['documentId'] as String? ?? '',
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      pageOrderEpoch: (json['pageOrderEpoch'] as num?)?.toInt() ?? 0,
      pageCount: (json['pageCount'] as num?)?.toInt() ?? 0,
      detectedPageCount: (json['detectedPageCount'] as num?)?.toInt() ?? 0,
      ocrPageCount: (json['ocrPageCount'] as num?)?.toInt() ?? 0,
      inpaintedPageCount: (json['inpaintedPageCount'] as num?)?.toInt() ?? 0,
      translatedPageCount: (json['translatedPageCount'] as num?)?.toInt() ?? 0,
      totalTextBlocks: (json['totalTextBlocks'] as num?)?.toInt() ?? 0,
      translatedTextBlocks: (json['translatedTextBlocks'] as num?)?.toInt() ?? 0,
      sourceLocale: json['sourceLocale'] as String?,
      targetLocales: rawTargets.whereType<String>().toList(growable: false),
      coverBlobPath: json['coverBlobPath'] as String?,
      lastModifiedMs: (json['lastModifiedMs'] as num?)?.toInt() ?? 0,
      isOpenInKoharu: json['isOpenInKoharu'] as bool? ?? false,
      pageEpochs: epochs,
      pages: rawPages
          .whereType<Map<String, dynamic>>()
          .map(KoharuPageOverview.fromJson)
          .toList(growable: false),
    );
  }
}

class KoharuRect {
  const KoharuRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  factory KoharuRect.fromJson(Map<String, dynamic> json) => KoharuRect(
    x: (json['x'] as num?)?.toDouble() ?? 0,
    y: (json['y'] as num?)?.toDouble() ?? 0,
    width: (json['width'] as num?)?.toDouble() ?? 0,
    height: (json['height'] as num?)?.toDouble() ?? 0,
  );
}

class KoharuRasterLayer {
  const KoharuRasterLayer({
    required this.id,
    required this.kind,
    this.name,
    required this.blobPath,
    required this.visible,
    required this.opacity,
    required this.bounds,
  });

  final String id;
  final String kind;
  final String? name;
  final String blobPath;
  final bool visible;
  final double opacity;
  final KoharuRect bounds;

  factory KoharuRasterLayer.fromJson(Map<String, dynamic> json) =>
      KoharuRasterLayer(
        id: json['id'] as String? ?? '',
        kind: json['kind'] as String? ?? 'cleanup',
        name: json['name'] as String?,
        blobPath: json['blobPath'] as String? ?? '',
        visible: json['visible'] as bool? ?? true,
        opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
        bounds: KoharuRect.fromJson(
          json['bounds'] as Map<String, dynamic>? ?? const {},
        ),
      );
}

class KoharuPoint {
  const KoharuPoint(this.x, this.y);

  final double x;
  final double y;
}

class KoharuTextLayer {
  const KoharuTextLayer({
    required this.id,
    required this.contentId,
    this.sourceText,
    this.translation,
    required this.visible,
    required this.opacity,
    required this.bounds,
    required this.angleDegrees,
    required this.layoutKind,
    this.preferredFont,
    this.fontWeight,
    this.fontStyle,
    this.fontSize,
    required this.autoFit,
    this.color,
    this.strokeColor,
    this.strokeWidth,
    this.alignment,
    required this.writingMode,
    this.language,
    this.isBubble = false,
    this.balloonContour = const [],
  });

  final String id;
  final String contentId;
  final String? sourceText;
  final String? translation;
  final bool visible;
  final double opacity;
  final KoharuRect bounds;
  final double angleDegrees;
  final String layoutKind;
  final String? preferredFont;
  final int? fontWeight;
  final String? fontStyle;
  final double? fontSize;
  final bool autoFit;
  final List<int>? color;
  final List<int>? strokeColor;
  final double? strokeWidth;
  final String? alignment;
  final String writingMode;
  final String? language;
  final bool isBubble;
  final List<KoharuPoint> balloonContour;

  bool get isVertical => writingMode == 'vertical';
  bool get hasTranslation => (translation?.trim().isNotEmpty ?? false);
  bool get isPointText => !isBubble && layoutKind == 'point';

  factory KoharuTextLayer.fromJson(Map<String, dynamic> json) {
    List<int>? parseRgba(Object? raw) {
      if (raw is! List || raw.length != 4) return null;
      return raw.map((e) => (e as num).toInt().clamp(0, 255)).toList();
    }

    List<KoharuPoint> parseContour(Object? raw) {
      if (raw is! List) return const [];
      final points = <KoharuPoint>[];
      for (final item in raw) {
        if (item is List && item.length >= 2) {
          final x = (item[0] as num?)?.toDouble();
          final y = (item[1] as num?)?.toDouble();
          if (x != null && y != null && x.isFinite && y.isFinite) {
            points.add(KoharuPoint(x, y));
          }
        }
      }
      return points;
    }

    final contour = parseContour(json['balloonContour']);
    final isBubble = json['isBubble'] as bool? ?? contour.length >= 3;

    return KoharuTextLayer(
      id: json['id'] as String? ?? '',
      contentId: json['contentId'] as String? ?? '',
      sourceText: json['sourceText'] as String?,
      translation: json['translation'] as String?,
      visible: json['visible'] as bool? ?? true,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
      bounds: KoharuRect.fromJson(
        json['bounds'] as Map<String, dynamic>? ?? const {},
      ),
      angleDegrees: (json['angleDegrees'] as num?)?.toDouble() ?? 0.0,
      layoutKind: json['layoutKind'] as String? ?? 'paragraph',
      preferredFont: json['preferredFont'] as String?,
      fontWeight: (json['fontWeight'] as num?)?.toInt(),
      fontStyle: json['fontStyle'] as String?,
      fontSize: (json['fontSize'] as num?)?.toDouble(),
      autoFit: json['autoFit'] as bool? ?? true,
      color: parseRgba(json['color']),
      strokeColor: parseRgba(json['strokeColor']),
      strokeWidth: (json['strokeWidth'] as num?)?.toDouble(),
      alignment: json['alignment'] as String?,
      writingMode: json['writingMode'] as String? ?? 'horizontal',
      language: json['language'] as String?,
      isBubble: isBubble,
      balloonContour: contour,
    );
  }
}

class KoharuPageScene {
  const KoharuPageScene({
    required this.projectPath,
    required this.projectRevision,
    required this.pageId,
    required this.pageIndex,
    required this.label,
    required this.width,
    required this.height,
    this.sourceBlobPath,
    this.rasterLayers = const [],
    this.textLayers = const [],
  });

  final String projectPath;
  final int projectRevision;
  final String pageId;
  final int pageIndex;
  final String label;
  final double width;
  final double height;
  final String? sourceBlobPath;
  final List<KoharuRasterLayer> rasterLayers;
  final List<KoharuTextLayer> textLayers;

  factory KoharuPageScene.fromJson(Map<String, dynamic> json) {
    final rasters = (json['rasterLayers'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(KoharuRasterLayer.fromJson)
        .toList(growable: false);
    final texts = (json['textLayers'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(KoharuTextLayer.fromJson)
        .toList(growable: false);
    return KoharuPageScene(
      projectPath: json['projectPath'] as String? ?? '',
      projectRevision: (json['projectRevision'] as num?)?.toInt() ?? 0,
      pageId: json['pageId'] as String? ?? '',
      pageIndex: (json['pageIndex'] as num?)?.toInt() ?? 0,
      label: json['label'] as String? ?? '',
      width: (json['width'] as num?)?.toDouble() ?? 0,
      height: (json['height'] as num?)?.toDouble() ?? 0,
      sourceBlobPath: json['sourceBlobPath'] as String?,
      rasterLayers: rasters,
      textLayers: texts,
    );
  }
}

class KoharuProjectLockProbe {
  const KoharuProjectLockProbe({
    required this.path,
    required this.isOpenInKoharu,
    required this.stateModifiedMs,
  });

  final String path;
  final bool isOpenInKoharu;
  final int stateModifiedMs;

  factory KoharuProjectLockProbe.fromJson(Map<String, dynamic> json) =>
      KoharuProjectLockProbe(
        path: json['path'] as String? ?? '',
        isOpenInKoharu: json['isOpenInKoharu'] as bool? ?? false,
        stateModifiedMs: (json['stateModifiedMs'] as num?)?.toInt() ?? 0,
      );
}

class KoharuWriteResult {
  const KoharuWriteResult({
    required this.projectPath,
    required this.documentId,
    required this.revision,
    required this.created,
    required this.addedPages,
    required this.skippedDuplicates,
    required this.totalPages,
  });

  final String projectPath;
  final String documentId;
  final int revision;
  final bool created;
  final int addedPages;
  final int skippedDuplicates;
  final int totalPages;

  String get projectName => p.basenameWithoutExtension(projectPath);

  factory KoharuWriteResult.fromJson(Map<String, dynamic> json) =>
      KoharuWriteResult(
        projectPath: json['projectPath'] as String? ?? '',
        documentId: json['documentId'] as String? ?? '',
        revision: (json['revision'] as num?)?.toInt() ?? 0,
        created: json['created'] as bool? ?? false,
        addedPages: (json['addedPages'] as num?)?.toInt() ?? 0,
        skippedDuplicates: (json['skippedDuplicates'] as num?)?.toInt() ?? 0,
        totalPages: (json['totalPages'] as num?)?.toInt() ?? 0,
      );
}
