import 'package:anymex/utils/extension_browser_url.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';

String normalizeExtensionRepoUrl(String? raw) {
  if (raw == null) return '';
  return raw.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');
}

String _normalizeCloudStreamName(String? value) {
  if (value == null) return '';
  return value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
}

String sourceManagerBucket(Source source) {
  if (source.runtimeType == Source) {
    return (source.managerId ?? '').trim().toLowerCase();
  }
  return '';
}

String? sourcePackageName(Source source) {
  if (source is ASource) {
    final pkg = source.pkgName?.trim() ?? '';
    return pkg.isNotEmpty ? pkg : null;
  }
  if (source is PackagedSource) {
    final pkg = source.pkgName?.trim() ?? '';
    return pkg.isNotEmpty ? pkg : null;
  }
  return null;
}

bool _sameExtensionFamily(Source a, Source b) {
  if (a.runtimeType != b.runtimeType) return false;
  if (a.itemType != null && b.itemType != null && a.itemType != b.itemType) {
    return false;
  }
  return sourceManagerBucket(a) == sourceManagerBucket(b);
}

bool _matchesCloudStreamNames(CloudStreamSource a, CloudStreamSource b) {
  final aName = _normalizeCloudStreamName(a.name);
  final aInternal = _normalizeCloudStreamName(a.internalName);
  final bName = _normalizeCloudStreamName(b.name);
  final bInternal = _normalizeCloudStreamName(b.internalName);

  if (aName.isNotEmpty && (aName == bName || aName == bInternal)) {
    return true;
  }
  if (aInternal.isNotEmpty && (aInternal == bName || aInternal == bInternal)) {
    return true;
  }
  return false;
}

bool _matchesNameAndLangFallback(Source a, Source b) {
  final pkgA = sourcePackageName(a);
  final pkgB = sourcePackageName(b);
  if (pkgA != null && pkgB != null && pkgA != pkgB) {
    return false;
  }

  final nameA = a.name?.trim().toLowerCase() ?? '';
  final nameB = b.name?.trim().toLowerCase() ?? '';
  if (nameA.isEmpty || nameA != nameB) return false;

  final langA = a.lang?.trim().toLowerCase() ?? '';
  final langB = b.lang?.trim().toLowerCase() ?? '';
  return langA == langB;
}

bool isSameExtensionSource(Source a, Source b) {
  if (identical(a, b)) return true;
  if (!_sameExtensionFamily(a, b)) return false;

  final idA = a.id?.trim() ?? '';
  final idB = b.id?.trim() ?? '';
  if (idA.isNotEmpty && idB.isNotEmpty && idA == idB) {
    return true;
  }

  final pkgA = sourcePackageName(a);
  final pkgB = sourcePackageName(b);
  if (pkgA != null && pkgB != null && pkgA == pkgB) {
    return true;
  }

  if (a is CloudStreamSource && b is CloudStreamSource) {
    if (_matchesCloudStreamNames(a, b)) return true;
  }

  if (sourceManagerBucket(a) == 'stremio') {
    final baseA = a.baseUrl?.trim() ?? '';
    final baseB = b.baseUrl?.trim() ?? '';
    if (baseA.isNotEmpty && baseA == baseB) {
      return true;
    }
  }

  return _matchesNameAndLangFallback(a, b);
}

Source? findMatchingInstalledSource(
  Source candidate,
  Iterable<Source> installedSources,
) {
  final candidateId = candidate.id?.trim() ?? '';
  final candidatePkg = sourcePackageName(candidate);
  final candidateBucket = sourceManagerBucket(candidate);

  if (candidateId.isNotEmpty) {
    for (final inst in installedSources) {
      if (!_sameExtensionFamily(candidate, inst)) continue;
      if ((inst.id?.trim() ?? '') == candidateId) {
        return inst;
      }
    }
  }

  if (candidatePkg != null) {
    for (final inst in installedSources) {
      if (!_sameExtensionFamily(candidate, inst)) continue;
      if (sourcePackageName(inst) == candidatePkg) {
        return inst;
      }
    }
  }

  if (candidate is CloudStreamSource) {
    for (final inst in installedSources) {
      if (inst is CloudStreamSource &&
          _sameExtensionFamily(candidate, inst) &&
          _matchesCloudStreamNames(candidate, inst)) {
        return inst;
      }
    }
  }

  if (candidateBucket == 'stremio') {
    final baseUrl = candidate.baseUrl?.trim() ?? '';
    if (baseUrl.isNotEmpty) {
      for (final inst in installedSources) {
        if (!_sameExtensionFamily(candidate, inst)) continue;
        if ((inst.baseUrl?.trim() ?? '') == baseUrl) {
          return inst;
        }
      }
    }
  }

  for (final inst in installedSources) {
    if (!_sameExtensionFamily(candidate, inst)) continue;
    if (_matchesNameAndLangFallback(candidate, inst)) {
      return inst;
    }
  }

  return null;
}

class InstalledSourceMatcher {
  final Map<(Type, String, String), Source> _byId = {};
  final Map<(Type, String), Source> _byPkg = {};
  final Map<String, Source> _byCloudStreamName = {};
  final Map<String, Source> _byStremioBaseUrl = {};
  final Map<(Type, String, String, String), Source> _byNameLang = {};

  InstalledSourceMatcher(Iterable<Source> installedSources) {
    for (final source in installedSources) {
      final type = source.runtimeType;
      final bucket = sourceManagerBucket(source);

      final id = source.id?.trim() ?? '';
      if (id.isNotEmpty) {
        _byId.putIfAbsent((type, bucket, id), () => source);
      }

      final pkg = sourcePackageName(source);
      if (pkg != null) {
        _byPkg.putIfAbsent((type, pkg), () => source);
      }

      if (source is CloudStreamSource) {
        final normInternal = _normalizeCloudStreamName(source.internalName);
        if (normInternal.isNotEmpty) {
          _byCloudStreamName.putIfAbsent(normInternal, () => source);
        }
        final normName = _normalizeCloudStreamName(source.name);
        if (normName.isNotEmpty) {
          _byCloudStreamName.putIfAbsent(normName, () => source);
        }
      }

      if (bucket == 'stremio') {
        final baseUrl = source.baseUrl?.trim() ?? '';
        if (baseUrl.isNotEmpty) {
          _byStremioBaseUrl.putIfAbsent(baseUrl, () => source);
        }
      }

      final lowerName = source.name?.trim().toLowerCase() ?? '';
      if (lowerName.isNotEmpty) {
        final lowerLang = source.lang?.trim().toLowerCase() ?? '';
        _byNameLang.putIfAbsent(
          (type, bucket, lowerName, lowerLang),
          () => source,
        );
      }
    }
  }

  Source? findMatch(Source candidate) {
    final type = candidate.runtimeType;
    final bucket = sourceManagerBucket(candidate);

    final id = candidate.id?.trim() ?? '';
    if (id.isNotEmpty) {
      final byId = _byId[(type, bucket, id)];
      if (byId != null && _sameExtensionFamily(candidate, byId)) {
        return byId;
      }
    }

    final pkg = sourcePackageName(candidate);
    if (pkg != null) {
      final byPkg = _byPkg[(type, pkg)];
      if (byPkg != null && _sameExtensionFamily(candidate, byPkg)) {
        return byPkg;
      }
    }

    if (candidate is CloudStreamSource) {
      final normInternal = _normalizeCloudStreamName(candidate.internalName);
      if (normInternal.isNotEmpty) {
        final match = _byCloudStreamName[normInternal];
        if (match != null && _sameExtensionFamily(candidate, match)) {
          return match;
        }
      }
      final normName = _normalizeCloudStreamName(candidate.name);
      if (normName.isNotEmpty) {
        final match = _byCloudStreamName[normName];
        if (match != null && _sameExtensionFamily(candidate, match)) {
          return match;
        }
      }
    }

    if (bucket == 'stremio') {
      final baseUrl = candidate.baseUrl?.trim() ?? '';
      if (baseUrl.isNotEmpty) {
        final match = _byStremioBaseUrl[baseUrl];
        if (match != null && _sameExtensionFamily(candidate, match)) {
          return match;
        }
      }
    }

    final lowerName = candidate.name?.trim().toLowerCase() ?? '';
    if (lowerName.isNotEmpty) {
      final lowerLang = candidate.lang?.trim().toLowerCase() ?? '';
      final byNameLang = _byNameLang[(type, bucket, lowerName, lowerLang)];
      if (byNameLang != null &&
          _sameExtensionFamily(candidate, byNameLang) &&
          _matchesNameAndLangFallback(candidate, byNameLang)) {
        return byNameLang;
      }
    }

    return null;
  }
}

int _compareExtensionVersionStrings(String? a, String? b) {
  final cleanA = (a ?? '').toLowerCase().replaceAll(RegExp(r'[^0-9.]'), '');
  final cleanB = (b ?? '').toLowerCase().replaceAll(RegExp(r'[^0-9.]'), '');
  if (cleanA.isEmpty && cleanB.isEmpty) return 0;
  if (cleanA.isEmpty) return -1;
  if (cleanB.isEmpty) return 1;

  final partsA = cleanA.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  final partsB = cleanB.split('.').map((e) => int.tryParse(e) ?? 0).toList();
  final maxLen = partsA.length > partsB.length ? partsA.length : partsB.length;
  for (var i = 0; i < maxLen; i++) {
    final pa = i < partsA.length ? partsA[i] : 0;
    final pb = i < partsB.length ? partsB[i] : 0;
    if (pa != pb) return pa.compareTo(pb);
  }
  return 0;
}

class ExtensionRepoLookup {
  final Map<String, List<({String norm, String raw, String? version})>>
      _entries = {};
  final Map<String, ({String url, String? version})> _baseUrls = {};

  ExtensionRepoLookup(Iterable<Source> availableSources) {
    for (final s in availableSources) {
      final keys = _keysForSource(s).toList(growable: false);

      final raw = s.repo?.trim() ?? '';
      final norm = normalizeExtensionRepoUrl(raw);
      if (norm.isNotEmpty) {
        final entry = (norm: norm, raw: raw, version: s.version);
        for (final key in keys) {
          final list = _entries.putIfAbsent(key, () => []);
          final existingIdx = list.indexWhere((existing) => existing.norm == norm);
          if (existingIdx < 0) {
            list.add(entry);
          } else if (_compareExtensionVersionStrings(
                  s.version, list[existingIdx].version) >
              0) {
            list[existingIdx] = entry;
          }
        }
      }

      final browserUrl = resolveExtensionBrowserUrl(s);
      if (browserUrl != null) {
        for (final key in keys) {
          final existing = _baseUrls[key];
          if (existing == null ||
              _compareExtensionVersionStrings(s.version, existing.version) > 0) {
            _baseUrls[key] = (url: browserUrl, version: s.version);
          }
        }
      }
    }
  }

  static Iterable<String> _keysForSource(Source s) sync* {
    final typeName = s.runtimeType.toString();
    final bucket = sourceManagerBucket(s);

    final id = s.id?.trim() ?? '';
    if (id.isNotEmpty) {
      yield 'id:$typeName:$bucket:$id';
    }

    final pkg = sourcePackageName(s);
    if (pkg != null) {
      yield 'pkg:$typeName:$pkg';
    }

    if (s is CloudStreamSource) {
      final normInternal = _normalizeCloudStreamName(s.internalName);
      if (normInternal.isNotEmpty) {
        yield 'cs:$normInternal';
      }
      final normName = _normalizeCloudStreamName(s.name);
      if (normName.isNotEmpty) {
        yield 'cs:$normName';
      }
    }

    final lowerName = s.name?.trim().toLowerCase() ?? '';
    if (lowerName.isNotEmpty) {
      final lowerLang = s.lang?.trim().toLowerCase() ?? '';
      yield 'sig:$typeName:$bucket:${lowerName}_$lowerLang';
    }
  }

  String? resolveRepoUrl(Source source) {
    final direct = source.repo?.trim() ?? '';
    if (direct.isNotEmpty) return direct;
    for (final key in _keysForSource(source)) {
      final list = _entries[key];
      if (list != null && list.isNotEmpty) {
        var best = list.first;
        for (var i = 1; i < list.length; i++) {
          if (_compareExtensionVersionStrings(list[i].version, best.version) >
              0) {
            best = list[i];
          }
        }
        return best.raw;
      }
    }
    return null;
  }

  String? resolveBaseUrl(Source source) {
    final direct = resolveExtensionBrowserUrl(source);
    if (direct != null) return direct;
    for (final key in _keysForSource(source)) {
      final matched = _baseUrls[key];
      if (matched != null && matched.url.isNotEmpty) {
        return matched.url;
      }
    }
    return null;
  }

  bool matchesNormalizedRepo(Source source, String normalizedSelectedRepo) {
    if (normalizedSelectedRepo.isEmpty) return true;
    final direct = normalizeExtensionRepoUrl(source.repo);
    if (direct.isNotEmpty && direct == normalizedSelectedRepo) {
      return true;
    }
    for (final key in _keysForSource(source)) {
      final list = _entries[key];
      if (list != null && list.any((e) => e.norm == normalizedSelectedRepo)) {
        return true;
      }
    }
    return false;
  }
}

class AvailableExtensionEntry {
  final Source source;
  final String? resolvedRepoUrl;
  final String? resolvedBaseUrl;
  final bool isInstalled;

  const AvailableExtensionEntry({
    required this.source,
    required this.resolvedRepoUrl,
    this.resolvedBaseUrl,
    required this.isInstalled,
  });
}

List<AvailableExtensionEntry> buildAvailableExtensionEntries({
  required List<Source> installedSources,
  required List<Source> filteredAvailable,
  required List<Source> filteredInstalled,
  required String? Function(Source source) resolveRepoUrl,
  String? Function(Source source)? resolveBaseUrl,
}) {
  final matcher = InstalledSourceMatcher(installedSources);
  final emittedInstalledIndex = Map<Source, int>.identity();
  final emittedInstalledVersion = Map<Source, String?>.identity();
  final emittedAvailableKeys = <String>{};
  final entries = <AvailableExtensionEntry>[];

  for (final avail in filteredAvailable) {
    final installedMatch = matcher.findMatch(avail);
    final directRepo = avail.repo?.trim() ?? '';
    final repoUrl = directRepo.isNotEmpty
        ? directRepo
        : resolveRepoUrl(installedMatch ?? avail);
    final baseUrl = resolveExtensionBrowserUrl(
      installedMatch ?? avail,
      fallbackBaseUrl: resolveExtensionBrowserUrl(
        avail,
        fallbackBaseUrl: resolveBaseUrl?.call(installedMatch ?? avail) ??
            resolveBaseUrl?.call(avail),
      ),
    );

    if (installedMatch != null) {
      final existingIdx = emittedInstalledIndex[installedMatch];
      if (existingIdx == null) {
        emittedInstalledIndex[installedMatch] = entries.length;
        emittedInstalledVersion[installedMatch] = avail.version;
        entries.add(
          AvailableExtensionEntry(
            source: installedMatch,
            resolvedRepoUrl: repoUrl,
            resolvedBaseUrl: baseUrl,
            isInstalled: true,
          ),
        );
      } else if (_compareExtensionVersionStrings(
              avail.version, emittedInstalledVersion[installedMatch]) >
          0) {
        emittedInstalledVersion[installedMatch] = avail.version;
        entries[existingIdx] = AvailableExtensionEntry(
          source: installedMatch,
          resolvedRepoUrl: repoUrl,
          resolvedBaseUrl: baseUrl,
          isInstalled: true,
        );
      }
    } else {
      final dedupeKey =
          '${avail.runtimeType}|${sourceManagerBucket(avail)}|${avail.uniqueId}|${normalizeExtensionRepoUrl(repoUrl)}';
      if (emittedAvailableKeys.add(dedupeKey)) {
        entries.add(
          AvailableExtensionEntry(
            source: avail,
            resolvedRepoUrl: repoUrl,
            resolvedBaseUrl: baseUrl,
            isInstalled: false,
          ),
        );
      }
    }
  }

  for (final inst in filteredInstalled) {
    if (!emittedInstalledIndex.containsKey(inst)) {
      emittedInstalledIndex[inst] = entries.length;
      entries.add(
        AvailableExtensionEntry(
          source: inst,
          resolvedRepoUrl: resolveRepoUrl(inst),
          resolvedBaseUrl: resolveExtensionBrowserUrl(
            inst,
            fallbackBaseUrl: resolveBaseUrl?.call(inst),
          ),
          isInstalled: true,
        ),
      );
    }
  }

  return entries;
}
