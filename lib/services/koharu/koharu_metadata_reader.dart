import 'dart:convert';
import 'dart:io';

import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:path/path.dart' as p;

/// Reads Better Koharu's App Support JSON trackers (`exports.json`,
/// `last-runs.json`, `last-pages.json`, `run-settings.json`) and
/// `~/.koharu/config.toml`.
class KoharuMetadataReader {
  const KoharuMetadataReader();

  Future<KoharuAppSupportSnapshot> readAppSupport(String appSupportDir) async {
    final exports = await _readExports(p.join(appSupportDir, 'exports.json'));
    final lastRuns = await _readLastRuns(
      p.join(appSupportDir, 'last-runs.json'),
    );
    final lastPagesPath = p.join(appSupportDir, 'last-pages.json');
    final lastPages = await _readLastPages(lastPagesPath);
    int? lastPagesModifiedMs;
    try {
      final f = File(lastPagesPath);
      if (await f.exists()) {
        lastPagesModifiedMs = (await f.stat()).modified.millisecondsSinceEpoch;
      }
    } catch (_) {}
    final runSettings = await _readRunSettings(
      p.join(appSupportDir, 'run-settings.json'),
    );
    return KoharuAppSupportSnapshot(
      exports: exports,
      lastRuns: lastRuns,
      lastPages: lastPages,
      lastPagesModifiedMs: lastPagesModifiedMs,
      runSettings: runSettings,
    );
  }

  /// Atomically persists [pageId] as the last viewed page for [projectPath] in
  /// Koharu's `<appSupportDir>/last-pages.json` so Better Koharu resumes there too.
  Future<void> writeLastPage(
    String appSupportDir,
    String projectPath,
    String pageId,
  ) async {
    try {
      final trackerPath = p.join(appSupportDir, 'last-pages.json');
      final existing = await _readJsonObject(trackerPath);
      final normalized = _normalizeKey(projectPath);
      final updated = <String, dynamic>{...existing};
      if (updated[normalized] == pageId) return;
      updated[normalized] = pageId;
      final file = File(trackerPath);
      await file.parent.create(recursive: true);
      final tmp = File('$trackerPath.tmp');
      await tmp.writeAsString(jsonEncode(updated), flush: true);
      await tmp.rename(trackerPath);
    } catch (_) {
      // Best-effort cross-app sync; never block reading on IO errors.
    }
  }

  /// Removes [projectPath] from Koharu's `last-pages.json` when deleted.
  Future<void> removeLastPage(String appSupportDir, String projectPath) async {
    try {
      final trackerPath = p.join(appSupportDir, 'last-pages.json');
      final existing = await _readJsonObject(trackerPath);
      if (existing.isEmpty) return;
      final normalized = _normalizeKey(projectPath);
      final targetStem = KoharuAppSupportSnapshot._foldFileName(
        p.basenameWithoutExtension(projectPath),
      );
      final updated = <String, dynamic>{};
      var changed = false;
      for (final entry in existing.entries) {
        final keyNorm = _normalizeKey(entry.key);
        final keyStem = KoharuAppSupportSnapshot._foldFileName(
          p.basenameWithoutExtension(entry.key),
        );
        if (keyNorm == normalized ||
            (keyStem == targetStem && entry.key.toLowerCase().endsWith('.khr'))) {
          changed = true;
          continue;
        }
        updated[entry.key] = entry.value;
      }
      if (!changed) return;
      final tmp = File('$trackerPath.tmp');
      await tmp.writeAsString(jsonEncode(updated), flush: true);
      await tmp.rename(trackerPath);
    } catch (_) {}
  }

  Future<Map<String, KoharuExportRecord>> _readExports(String path) async {
    final map = await _readJsonObject(path);
    final out = <String, KoharuExportRecord>{};
    for (final entry in map.entries) {
      final val = entry.value;
      if (val is! Map) continue;
      final pagesRaw = val['pages'];
      final pageEpochs = <String, int>{};
      if (pagesRaw is Map) {
        for (final pEntry in pagesRaw.entries) {
          if (pEntry.key is String && pEntry.value is num) {
            pageEpochs[pEntry.key as String] = (pEntry.value as num).toInt();
          }
        }
      }
      out[_normalizeKey(entry.key)] = KoharuExportRecord(
        atMs: (val['at'] as num?)?.toInt() ?? 0,
        format: val['format']?.toString() ?? 'cbz',
        order: (val['order'] as num?)?.toInt() ?? 0,
        pageEpochs: pageEpochs,
      );
    }
    return out;
  }

  static String? _extractFailureMessage(dynamic raw) {
    if (raw == null) return null;
    if (raw is String) {
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (raw is Map) {
      final message = raw['message']?.toString().trim();
      if (message != null && message.isNotEmpty) return message;
      final cause = raw['cause']?.toString().trim();
      if (cause != null && cause.isNotEmpty) return cause;
      final stage = raw['stage']?.toString().trim();
      if (stage != null && stage.isNotEmpty) return stage;
      return raw.toString();
    }
    final text = raw.toString().trim();
    return text.isEmpty ? null : text;
  }

  Future<Map<String, KoharuLastRunRecord>> _readLastRuns(String path) async {
    final map = await _readJsonObject(path);
    final out = <String, KoharuLastRunRecord>{};
    for (final entry in map.entries) {
      final val = entry.value;
      if (val is! Map) continue;
      out[_normalizeKey(entry.key)] = KoharuLastRunRecord(
        id: val['id']?.toString() ?? '',
        state: val['state']?.toString() ?? '',
        endedMs: (val['ended'] as num?)?.toInt(),
        failure: _extractFailureMessage(val['failure']),
      );
    }
    return out;
  }

  Future<Map<String, String>> _readLastPages(String path) async {
    final map = await _readJsonObject(path);
    final out = <String, String>{};
    for (final entry in map.entries) {
      if (entry.value is String) {
        out[_normalizeKey(entry.key)] = entry.value as String;
      }
    }
    return out;
  }

  Future<Map<String, KoharuRunSettingsRecord>> _readRunSettings(
    String path,
  ) async {
    final map = await _readJsonObject(path);
    final out = <String, KoharuRunSettingsRecord>{};
    for (final entry in map.entries) {
      final val = entry.value;
      if (val is! Map) continue;
      final modelObj = val['model'];
      String? provider;
      String? model;
      if (modelObj is Map) {
        provider = modelObj['provider']?.toString();
        model = modelObj['model']?.toString();
      }
      final stagesRaw = val['stages'];
      final stages = stagesRaw is List
          ? stagesRaw.whereType<String>().toList(growable: false)
          : const <String>[];
      out[_normalizeKey(entry.key)] = KoharuRunSettingsRecord(
        provider: provider,
        model: model,
        scope: val['scope']?.toString(),
        stages: stages,
      );
    }
    return out;
  }

  Future<Map<String, dynamic>> _readJsonObject(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return const {};
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return const {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }

  /// Koharu v0.117+ pipeline stage defaults (omitted from `~/.koharu/config.toml`
  /// by `koharu-config` whenever a stage uses its default model).
  static const defaultDetectionModel = 'koharu-layout-highres';
  static const defaultRecognizerModel = 'hayai-ocr';
  static const defaultInpainterModel = 'lama';
  static const defaultTranslationProvider = 'koharu';
  static const defaultTranslationModel = 'index-translate-9b';
  static const defaultTargetLanguage = 'en';
  static const defaultFontFamilies = [
    'CCWildWords',
    'Adobe 黑体 Std',
    '微軟正黑體',
    '小塚ゴシック Pr6N',
  ];

  /// Lightweight TOML parser for `~/.koharu/config.toml` (supports both
  /// upstream v0.117+ `[pipeline.detector]` / `[pipeline.recognizer]` /
  /// `[pipeline.inpainter]` / `[pipeline.translator]` / `[renderer.styles]`
  /// and legacy pre-v0.117 `[pipeline.detection]` / `[pipeline.ocr]` /
  /// `[pipeline.inpainting]` / `[pipeline.translation]` / `[typesetting]`).
  ///
  /// Because `koharu-config` omits keys that match their defaults and leaves
  /// unknown/legacy tables untouched in `config.toml`, modern configs never
  /// fall back to dead legacy pipeline tables (such as `[pipeline.ocr]`) and
  /// instead resolve omitted modern stages to Koharu's active defaults.
  Future<KoharuAppConfigInfo> readConfigToml(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return const KoharuAppConfigInfo();
      return parseConfigToml(await file.readAsString());
    } catch (_) {
      return const KoharuAppConfigInfo();
    }
  }

  KoharuAppConfigInfo parseConfigToml(String content) {
    String section = '';

    var hasModernSection = false;
    var hasLegacyPipelineSection = false;

    String? modernTranslationProvider;
    String? modernTranslationModel;
    String? modernTargetLanguage;
    String? modernDetectionModel;
    String? modernOcrModel;
    String? modernInpaintingModel;
    String? modernBatching;
    int? modernPagesPerRequest;
    int? modernParallelRequests;
    final modernFonts = <String>[];

    String? legacyTranslationProvider;
    String? legacyTranslationModel;
    String? legacyTargetLanguage;
    String? legacyDetectionModel;
    String? legacyOcrModel;
    String? legacyInpaintingModel;
    String? legacyBatching;
    int? legacyPagesPerRequest;
    int? legacyParallelRequests;
    final legacyFonts = <String>[];

    final lines = const LineSplitter().convert(content);
    var inFontArray = false;
    final fontBuf = StringBuffer();

    for (final rawLine in lines) {
      final line = _stripTomlComment(rawLine).trim();
      if (line.isEmpty) continue;

      if (inFontArray) {
        fontBuf.write(' ');
        fontBuf.write(line);
        if (line.contains(']')) {
          inFontArray = false;
          legacyFonts
            ..clear()
            ..addAll(_extractQuotedStrings(fontBuf.toString()));
          fontBuf.clear();
        }
        continue;
      }

      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim();
        if (section == 'pipeline.detector' ||
            section == 'pipeline.recognizer' ||
            section == 'pipeline.inpainter' ||
            section == 'pipeline.translator' ||
            section.startsWith('pipeline.translator.') ||
            section == 'renderer' ||
            section.startsWith('renderer.') ||
            section == 'providers' ||
            section.startsWith('providers.') ||
            section == 'agent' ||
            section.startsWith('agent.')) {
          hasModernSection = true;
        } else if (section == 'pipeline.detection' ||
            section == 'pipeline.ocr' ||
            section == 'pipeline.inpainting' ||
            section == 'pipeline.translation' ||
            section.startsWith('pipeline.translation.')) {
          hasLegacyPipelineSection = true;
        }
        continue;
      }

      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      final val = line.substring(eq + 1).trim();

      if (section == 'typesetting' && key == 'font_families') {
        if (val.contains(']')) {
          legacyFonts
            ..clear()
            ..addAll(_extractQuotedStrings(val));
        } else {
          inFontArray = true;
          fontBuf
            ..clear()
            ..write(val);
        }
        continue;
      }

      final strVal = _unquote(val);
      final intVal = int.tryParse(val);

      switch (section) {
        case 'pipeline.detector':
          if (key == 'model') modernDetectionModel = strVal;
        case 'pipeline.detection':
          if (key == 'model') legacyDetectionModel = strVal;
        case 'pipeline.recognizer':
          if (key == 'model') modernOcrModel = strVal;
        case 'pipeline.ocr':
          if (key == 'model') legacyOcrModel = strVal;
        case 'pipeline.inpainter':
          if (key == 'model') modernInpaintingModel = strVal;
        case 'pipeline.inpainting':
          if (key == 'model') legacyInpaintingModel = strVal;
        case 'pipeline.translator':
          if (key == 'target') modernTargetLanguage = strVal;
          if (key == 'model' && strVal != null) {
            final slash = strVal.indexOf('/');
            if (slash > 0) {
              modernTranslationProvider = strVal.substring(0, slash);
              modernTranslationModel = strVal.substring(slash + 1);
            } else {
              modernTranslationModel = strVal;
            }
          }
        case 'pipeline.translator.batching':
          if (key == 'mode') modernBatching = strVal;
          if (key == 'pages' || key == 'pages_per_request') {
            modernPagesPerRequest = intVal;
          }
          if (key == 'parallel' || key == 'parallel_requests') {
            modernParallelRequests = intVal;
          }
        case 'pipeline.translation':
          if (key == 'target_language') legacyTargetLanguage = strVal;
          if (key == 'batching') legacyBatching = strVal;
          if (key == 'pages_per_request') legacyPagesPerRequest = intVal;
          if (key == 'parallel_requests') legacyParallelRequests = intVal;
        case 'pipeline.translation.model':
          if (key == 'provider') legacyTranslationProvider = strVal;
          if (key == 'model') legacyTranslationModel = strVal;
        default:
          if (section.startsWith('renderer.styles.antique') &&
              key == 'family' &&
              strVal != null &&
              strVal.isNotEmpty &&
              !modernFonts.contains(strVal)) {
            modernFonts.add(strVal);
          }
      }
    }

    final useModernSchema = hasModernSection || !hasLegacyPipelineSection;

    if (useModernSchema) {
      return KoharuAppConfigInfo(
        translationProvider:
            modernTranslationProvider ?? defaultTranslationProvider,
        translationModel: modernTranslationModel ?? defaultTranslationModel,
        targetLanguage: modernTargetLanguage ?? defaultTargetLanguage,
        detectionModel: modernDetectionModel ?? defaultDetectionModel,
        ocrModel: modernOcrModel ?? defaultRecognizerModel,
        inpaintingModel: modernInpaintingModel ?? defaultInpainterModel,
        fontFamilies: modernFonts.isNotEmpty ? modernFonts : defaultFontFamilies,
        batching: modernBatching,
        pagesPerRequest: modernPagesPerRequest,
        parallelRequests: modernParallelRequests,
      );
    }

    return KoharuAppConfigInfo(
      translationProvider: legacyTranslationProvider,
      translationModel: legacyTranslationModel,
      targetLanguage: legacyTargetLanguage,
      detectionModel: legacyDetectionModel,
      ocrModel: legacyOcrModel,
      inpaintingModel: legacyInpaintingModel,
      fontFamilies: legacyFonts.isNotEmpty ? legacyFonts : const ['CCWildWords'],
      batching: legacyBatching,
      pagesPerRequest: legacyPagesPerRequest,
      parallelRequests: legacyParallelRequests,
    );
  }

  static String _stripTomlComment(String line) {
    var inQuotes = false;
    var escaped = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == '#' && !inQuotes) {
        return line.substring(0, i);
      }
    }
    return line;
  }

  static String? _unquote(String value) {
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      return value.substring(1, value.length - 1);
    }
    if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
      return value.substring(1, value.length - 1);
    }
    return null;
  }

  static List<String> _extractQuotedStrings(String raw) {
    final matches = RegExp(r'"([^"]+)"|' "'" r"([^']+)'").allMatches(raw);
    return [
      for (final m in matches) (m.group(1) ?? m.group(2) ?? '').trim(),
    ].where((s) => s.isNotEmpty).toList();
  }

  static String _normalizeKey(String path) => p.normalize(path);
}

class KoharuAppSupportSnapshot {
  const KoharuAppSupportSnapshot({
    this.exports = const {},
    this.lastRuns = const {},
    this.lastPages = const {},
    this.lastPagesModifiedMs,
    this.runSettings = const {},
  });

  final Map<String, KoharuExportRecord> exports;
  final Map<String, KoharuLastRunRecord> lastRuns;
  final Map<String, String> lastPages;
  final int? lastPagesModifiedMs;
  final Map<String, KoharuRunSettingsRecord> runSettings;

  KoharuProjectInfo enrich(KoharuProjectInfo project) {
    final normalized = p.normalize(project.path);
    final exportRec =
        exports[normalized] ?? _findByBasename(exports, project.path);
    final lastRun =
        lastRuns[normalized] ?? _findByBasename(lastRuns, project.path);
    final lastPage =
        lastPages[normalized] ?? _findByBasename(lastPages, project.path);
    final runSett =
        runSettings[normalized] ?? _findByBasename(runSettings, project.path);
    return project.withMetadata(
      exportRecord: exportRec,
      lastRun: lastRun,
      lastPageId: lastPage,
      lastPagesModifiedMs: lastPagesModifiedMs,
      runSettings: runSett,
    );
  }

  /// macOS paths can differ in Unicode NFC vs NFD form between `read_dir` and JSON keys,
  /// and legacy trackers may hold `.khrproj` stems; compare folded stems when exact lookup misses.
  static T? _findByBasename<T>(Map<String, T> map, String targetPath) {
    final targetName = _foldFileName(p.basenameWithoutExtension(targetPath));
    for (final entry in map.entries) {
      if (_foldFileName(p.basenameWithoutExtension(entry.key)) == targetName) {
        return entry.value;
      }
    }
    return null;
  }

  static String _foldFileName(String s) {
    // Strip combining diacritical marks (U+0300..U+036F) and kana voiced marks
    // (U+3099..U+309A) so NFC and NFD Japanese filenames match reliably.
    return s
        .replaceAll(RegExp(r'[\u0300-\u036f\u3099\u309a]'), '')
        .toLowerCase()
        .trim();
  }
}
