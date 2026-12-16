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

  /// Lightweight TOML parser for `~/.koharu/config.toml` (supports both
  /// upstream v0.117+ `[pipeline.translator]` / `[renderer.styles]` and legacy
  /// `[pipeline.translation]` / `[typesetting]` layouts).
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
    String? translationProvider;
    String? translationModel;
    String? targetLanguage;
    String? detectionModel;
    String? ocrModel;
    String? inpaintingModel;
    String? batching;
    int? pagesPerRequest;
    int? parallelRequests;
    final fonts = <String>[];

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
          fonts
            ..clear()
            ..addAll(_extractQuotedStrings(fontBuf.toString()));
          fontBuf.clear();
        }
        continue;
      }

      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim();
        continue;
      }

      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      final key = line.substring(0, eq).trim();
      final val = line.substring(eq + 1).trim();

      if (section == 'typesetting' && key == 'font_families') {
        if (val.contains(']')) {
          fonts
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
        case 'pipeline.detection':
          if (key == 'model') detectionModel = strVal;
        case 'pipeline.recognizer':
        case 'pipeline.ocr':
          if (key == 'model') ocrModel = strVal;
        case 'pipeline.inpainter':
        case 'pipeline.inpainting':
          if (key == 'model') inpaintingModel = strVal;
        case 'pipeline.translator':
          if (key == 'target') targetLanguage = strVal;
          if (key == 'model' && strVal != null) {
            final slash = strVal.indexOf('/');
            if (slash > 0) {
              translationProvider = strVal.substring(0, slash);
              translationModel = strVal.substring(slash + 1);
            } else {
              translationModel = strVal;
            }
          }
        case 'pipeline.translator.batching':
          if (key == 'mode') batching = strVal;
          if (key == 'pages' || key == 'pages_per_request') {
            pagesPerRequest = intVal;
          }
          if (key == 'parallel' || key == 'parallel_requests') {
            parallelRequests = intVal;
          }
        case 'pipeline.translation':
          if (key == 'target_language') targetLanguage ??= strVal;
          if (key == 'batching') batching ??= strVal;
          if (key == 'pages_per_request') pagesPerRequest ??= intVal;
          if (key == 'parallel_requests') parallelRequests ??= intVal;
        case 'pipeline.translation.model':
          if (key == 'provider') translationProvider ??= strVal;
          if (key == 'model') translationModel ??= strVal;
        default:
          if (section.startsWith('renderer.styles.antique') &&
              key == 'family' &&
              strVal != null &&
              strVal.isNotEmpty &&
              !fonts.contains(strVal)) {
            fonts.add(strVal);
          }
      }
    }

    return KoharuAppConfigInfo(
      translationProvider: translationProvider,
      translationModel: translationModel,
      targetLanguage: targetLanguage,
      detectionModel: detectionModel,
      ocrModel: ocrModel,
      inpaintingModel: inpaintingModel,
      fontFamilies: fonts.isEmpty ? const ['CCWildWords'] : fonts,
      batching: batching,
      pagesPerRequest: pagesPerRequest,
      parallelRequests: parallelRequests,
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
