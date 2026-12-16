import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Discovers and dynamically registers fonts downloaded by Better Koharu
/// (from its HuggingFace `mayocream/fonts` cache) into Flutter's [FontLoader].
///
/// Koharu downloads comic fonts like `CCWildWords Regular.otf` into its own
/// cache directory (`~/Library/Caches/Koharu/packages/hugging-face/datasets/
/// mayocream--fonts/snapshots/<rev>/`) rather than installing them as OS fonts,
/// so Flutter must load them explicitly before painting text layers.
class KoharuFontLoader {
  KoharuFontLoader._();

  static final Set<String> _loadedFamilies = <String>{};
  static _FontCatalogCache? _catalogCache;

  /// Clears cached state (for unit tests).
  static void resetForTesting() {
    _loadedFamilies.clear();
    _catalogCache = null;
  }

  /// Default directories where Koharu stores downloaded font snapshots.
  static List<Directory> defaultSnapshotRoots() {
    final home = Platform.environment['HOME'];
    final roots = <String>[];

    if (Platform.isMacOS && home != null && home.isNotEmpty) {
      roots.addAll([
        p.join(
          home,
          'Library',
          'Caches',
          'koharu',
          'store',
          'huggingface',
          'datasets',
          'mayocream--fonts',
          'snapshots',
        ),
        p.join(
          home,
          'Library',
          'Caches',
          'Koharu',
          'store',
          'huggingface',
          'datasets',
          'mayocream--fonts',
          'snapshots',
        ),
        p.join(
          home,
          'Library',
          'Caches',
          'Koharu',
          'packages',
          'hugging-face',
          'datasets',
          'mayocream--fonts',
          'snapshots',
        ),
      ]);
    } else if (Platform.isLinux) {
      final xdg = Platform.environment['XDG_CACHE_HOME'];
      final cacheRoot = (xdg != null && xdg.isNotEmpty)
          ? xdg
          : (home != null && home.isNotEmpty ? p.join(home, '.cache') : null);
      if (cacheRoot != null) {
        for (final appDir in const ['koharu', 'Koharu']) {
          roots.addAll([
            p.join(
              cacheRoot,
              appDir,
              'packages',
              'hugging-face',
              'datasets',
              'mayocream--fonts',
              'snapshots',
            ),
            p.join(
              cacheRoot,
              appDir,
              'store',
              'huggingface',
              'datasets',
              'mayocream--fonts',
              'snapshots',
            ),
          ]);
        }
      }
    } else if (Platform.isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        roots.addAll([
          p.join(
            localAppData,
            'koharu',
            'packages',
            'hugging-face',
            'datasets',
            'mayocream--fonts',
            'snapshots',
          ),
          p.join(
            localAppData,
            'koharu',
            'store',
            'huggingface',
            'datasets',
            'mayocream--fonts',
            'snapshots',
          ),
        ]);
      }
    }

    final seen = <String>{};
    return [
      for (final r in roots)
        if (seen.add(p.normalize(r))) Directory(r),
    ];
  }

  /// Resolves on-disk font file paths in Koharu's cache matching [familyName].
  static Future<List<File>> findCachedFontFiles(
    String familyName, {
    List<Directory>? snapshotRoots,
  }) async {
    final trimmed = familyName.trim();
    if (trimmed.isEmpty) return const [];
    final normalized = _normalizeFamily(trimmed);
    if (normalized.isEmpty) return const [];

    final catalog = await _loadCatalog(snapshotRoots: snapshotRoots);
    final exact = catalog.filesByNormalizedFamily[normalized];
    if (exact != null && exact.isNotEmpty) {
      return exact;
    }

    // Fallback: match without spaces/hyphens (e.g. "CC Wild Words" <-> "CCWildWords").
    final compact = _compactFamily(trimmed);
    final compactHit = catalog.filesByCompactFamily[compact];
    if (compactHit != null && compactHit.isNotEmpty) {
      return compactHit;
    }
    return const [];
  }

  /// Ensures all requested [families] that exist in Koharu's font cache are
  /// registered with Flutter's [FontLoader]. Returns the set of family names
  /// loaded from disk in this call or previously.
  static Future<Set<String>> ensureFontsLoaded(
    Iterable<String> families, {
    List<Directory>? snapshotRoots,
  }) async {
    final loaded = <String>{};
    for (final raw in families) {
      final family = raw.trim();
      if (family.isEmpty) continue;
      if (_loadedFamilies.contains(family)) {
        loaded.add(family);
        continue;
      }

      final files = await findCachedFontFiles(
        family,
        snapshotRoots: snapshotRoots,
      );
      if (files.isEmpty) continue;

      try {
        final loader = FontLoader(family);
        var addedAny = false;
        for (final file in files) {
          if (!await file.exists()) continue;
          final bytes = await file.readAsBytes();
          if (bytes.isEmpty) continue;
          loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
          addedAny = true;
        }
        if (addedAny) {
          await loader.load();
          _loadedFamilies.add(family);
          loaded.add(family);
        }
      } catch (_) {
        // Safe no-op in environments without a Flutter engine binding.
      }
    }
    return loaded;
  }

  /// Computes a deterministic signature of which cached font files are present
  /// for [families], so page caches invalidate automatically if Koharu later
  /// downloads a requested font.
  static Future<String> cachedFontFilesSignature(
    Iterable<String> families, {
    List<Directory>? snapshotRoots,
  }) async {
    final parts = <String>[];
    for (final raw in families) {
      final family = raw.trim();
      if (family.isEmpty) continue;
      final files = await findCachedFontFiles(
        family,
        snapshotRoots: snapshotRoots,
      );
      if (files.isEmpty) {
        parts.add('$family:none');
      } else {
        final names = files.map((f) => p.basename(f.path)).toList()..sort();
        parts.add('$family:${names.join("+")}');
      }
    }
    return parts.join('|');
  }

  static Future<_FontCatalogCache> _loadCatalog({
    List<Directory>? snapshotRoots,
  }) async {
    final useDefault = snapshotRoots == null;
    final now = DateTime.now();
    if (useDefault &&
        _catalogCache != null &&
        now.difference(_catalogCache!.scannedAt) < const Duration(seconds: 30)) {
      return _catalogCache!;
    }

    final roots = snapshotRoots ?? defaultSnapshotRoots();
    final byNormalized = <String, List<File>>{};
    final byCompact = <String, List<File>>{};
    final seenPaths = <String>{};

    void register(String familyName, File file) {
      final normPath = p.normalize(file.path);
      final normFamily = _normalizeFamily(familyName);
      final compFamily = _compactFamily(familyName);
      if (normFamily.isEmpty) return;

      final list = byNormalized.putIfAbsent(normFamily, () => <File>[]);
      if (!list.any((f) => p.normalize(f.path) == normPath)) {
        list.add(file);
      }
      if (compFamily.isNotEmpty) {
        final compList = byCompact.putIfAbsent(compFamily, () => <File>[]);
        if (!compList.any((f) => p.normalize(f.path) == normPath)) {
          compList.add(file);
        }
      }
      seenPaths.add(normPath);
    }

    for (final root in roots) {
      if (!await root.exists()) continue;
      final snapshotDirs = <Directory>[];
      try {
        await for (final entry in root.list(followLinks: false)) {
          if (entry is Directory) {
            snapshotDirs.add(entry);
          }
        }
      } catch (_) {
        continue;
      }

      // Also support passing a snapshot directory directly in tests.
      if (snapshotDirs.isEmpty && await File(p.join(root.path, 'index.json')).exists()) {
        snapshotDirs.add(root);
      }

      for (final snapDir in snapshotDirs) {
        // 1. Parse Koharu's index.json catalog when present.
        final indexFile = File(p.join(snapDir.path, 'index.json'));
        if (await indexFile.exists()) {
          try {
            final decoded = jsonDecode(await indexFile.readAsString());
            if (decoded is Map<String, dynamic>) {
              final families = decoded['families'];
              if (families is List) {
                for (final rawFamily in families) {
                  if (rawFamily is! Map<String, dynamic>) continue;
                  final familyName = rawFamily['family_name'] as String?;
                  if (familyName == null || familyName.trim().isEmpty) continue;
                  final weights = rawFamily['weights'];
                  if (weights is! List) continue;
                  for (final rawWeight in weights) {
                    if (rawWeight is! Map<String, dynamic>) continue;
                    final fonts = rawWeight['fonts'];
                    if (fonts is! List) continue;
                    for (final rawFont in fonts) {
                      if (rawFont is! Map<String, dynamic>) continue;
                      final fileName = rawFont['file_name'] as String?;
                      if (fileName == null || fileName.isEmpty) continue;
                      final file = File(p.join(snapDir.path, fileName));
                      if (await file.exists()) {
                        register(familyName, file);
                      }
                    }
                  }
                }
              }
            }
          } catch (_) {
            // Fall through to filename scanning below.
          }
        }

        // 2. Scan font binaries directly in snapshot directory for any faces
        // not listed in index.json (or if index.json is absent).
        try {
          await for (final entry in snapDir.list(followLinks: false)) {
            if (entry is! File) continue;
            final ext = p.extension(entry.path).toLowerCase();
            if (ext != '.otf' && ext != '.ttf' && ext != '.ttc') continue;
            final normPath = p.normalize(entry.path);
            if (seenPaths.contains(normPath)) continue;
            final stem = p.basenameWithoutExtension(entry.path);
            final guessedFamily = _stripStyleSuffix(stem);
            if (guessedFamily.isNotEmpty) {
              register(guessedFamily, entry);
            }
            register(stem, entry);
          }
        } catch (_) {}
      }
    }

    final result = _FontCatalogCache(
      scannedAt: now,
      filesByNormalizedFamily: byNormalized,
      filesByCompactFamily: byCompact,
    );
    if (useDefault) {
      _catalogCache = result;
    }
    return result;
  }

  static String _normalizeFamily(String name) => name.trim().toLowerCase();

  static String _compactFamily(String name) =>
      name.toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

  static String _stripStyleSuffix(String stem) {
    final cleaned = stem.replaceFirst(
      RegExp(
        r'[\s_-]+(Regular|Bold\s*Italic|Bold|Italic|Oblique|Medium|Light|SemiBold|ExtraBold|Black|Thin)$',
        caseSensitive: false,
      ),
      '',
    );
    return cleaned.trim();
  }
}

class _FontCatalogCache {
  const _FontCatalogCache({
    required this.scannedAt,
    required this.filesByNormalizedFamily,
    required this.filesByCompactFamily,
  });

  final DateTime scannedAt;
  final Map<String, List<File>> filesByNormalizedFamily;
  final Map<String, List<File>> filesByCompactFamily;
}
