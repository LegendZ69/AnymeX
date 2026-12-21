import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:collection/collection.dart';
import '../Aniyomi/PbDecoder.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../Models/Source.dart';
import '../../Extensions/Extensions.dart';
import '../../Extensions/SourceMethods.dart';
import '../../Runtime/Bridge/BridgeDispatcher.dart';
import '../../Runtime/DesktopExtensionBase.dart';
import 'package:get/get.dart';
import '../Aniyomi/Models/Source.dart';
import '../Mangayomi/http/m_client.dart';
import 'DesktopAniyomiSourceMethods.dart';

class DesktopAniyomiExtensions extends DesktopExtensionBase {
  final _client = MClient.init();
  final Set<String> _pkgsNeedingRepair = <String>{};
  final Set<String> _repairAttemptedKeys = <String>{};
  final Map<String, Set<String>> _loadedJarPathsByPkg = <String, Set<String>>{};
  final Map<String, Set<String>> _loadedJarPathsById = <String, Set<String>>{};
  bool _isRepairingDamaged = false;
  bool _repairRepoRefreshTriggered = false;

  @override
  String get id => 'aniyomi-desktop';

  @override
  String get name => 'Aniyomi';

  @override
  String get icon => 'https://aniyomi.org/img/logo-128px.png';

  @override
  bool get supportsNovel => false;

  @override
  bool get requiresPlugin => true;

  @override
  SourceMethods createSourceMethods(Source source) =>
      DesktopAniyomiSourceMethods(source);

  Future<String> _getExtensionsPath() async {
    return getExtensionsPath('Aniyomi');
  }

  Future<String> _getToolsPath() async {
    return getToolsPath();
  }

  @override
  Source parseSourceJson(Map<String, dynamic> json) => ASource.fromJson(json);

  @override
  bool shouldRefreshCachedAvailable(ItemType type, List<Source> cached) =>
      Extension.cachedNeedsBaseUrlRefresh(cached);

  static String? readEmbeddedJarPkgName(File jarFile) {
    InputFileStream? input;
    try {
      input = InputFileStream(jarFile.path);
      final archive = ZipDecoder().decodeStream(input);
      for (final name in const [
        'META-INF/anymex-extension.json',
        'META-INF/miwayomi-extension.json',
      ]) {
        final entry = archive.findFile(name);
        if (entry != null) {
          final bytes = entry.readBytes();
          if (bytes != null && bytes.isNotEmpty) {
            final decoded = jsonDecode(utf8.decode(bytes));
            if (decoded is Map) {
              final pkg = decoded['pkgName']?.toString().trim();
              if (pkg != null && pkg.isNotEmpty) return pkg;
            }
          }
        }
      }
    } catch (_) {
      // Ignore unreadable or non-zip files
    } finally {
      try {
        input?.closeSync();
      } catch (_) {}
    }
    return null;
  }

  static List<File> findMatchingExtensionJars(
    String extPath, {
    String? pkgName,
    String? jarPath,
    Iterable<String> extraJarPaths = const [],
  }) {
    final extDir = Directory(extPath);
    if (!extDir.existsSync()) return const [];

    final normalizedExtDir = p.normalize(extDir.absolute.path);
    final matchesByNormalizedPath = <String, File>{};

    bool isSafeJarPath(String candidatePath) {
      final trimmed = candidatePath.trim();
      if (trimmed.isEmpty) return false;
      final normalized = p.normalize(File(trimmed).absolute.path);
      if (!p.equals(p.dirname(normalized), normalizedExtDir)) return false;
      return normalized.toLowerCase().endsWith('.jar');
    }

    void addIfExists(String? candidatePath) {
      if (candidatePath == null || !isSafeJarPath(candidatePath)) return;
      final file = File(candidatePath);
      if (file.existsSync()) {
        matchesByNormalizedPath[p.normalize(file.absolute.path)] = file;
      }
    }

    addIfExists(jarPath);
    for (final extra in extraJarPaths) {
      addIfExists(extra);
    }

    final cleanPkg = pkgName?.trim() ?? '';
    if (cleanPkg.isNotEmpty) {
      addIfExists(p.join(extPath, '$cleanPkg.jar'));

      try {
        for (final entity in extDir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          final normalized = p.normalize(entity.absolute.path);
          if (!normalized.toLowerCase().endsWith('.jar')) continue;
          if (matchesByNormalizedPath.containsKey(normalized)) continue;

          final embeddedPkg = readEmbeddedJarPkgName(entity);
          if (embeddedPkg != null && embeddedPkg == cleanPkg) {
            matchesByNormalizedPath[normalized] = entity;
          }
        }
      } catch (e) {
        Logger.log('Error scanning extension jars in $extPath: $e');
      }
    }

    return matchesByNormalizedPath.values.toList(growable: false);
  }

  static String? extractSourceBaseUrl(
    Map<String, dynamic> map,
    String cleanName,
  ) {
    final direct = (map['baseUrl'] ?? map['homeUrl'])?.toString().trim() ?? '';
    if (direct.isNotEmpty) return direct;

    final rawSources = map['sources'];
    if (rawSources is List && rawSources.isNotEmpty) {
      final cleanLower = cleanName.trim().toLowerCase();
      String? fallback;
      for (final entry in rawSources) {
        if (entry is! Map) continue;
        final candidate =
            (entry['baseUrl'] ?? entry['homeUrl'])?.toString().trim() ?? '';
        if (candidate.isEmpty) continue;
        final entryName = entry['name']?.toString().trim().toLowerCase() ?? '';
        if (cleanLower.isNotEmpty && entryName == cleanLower) {
          return candidate;
        }
        fallback ??= candidate;
      }
      if (fallback != null) return fallback;
    }
    return null;
  }

  @override
  Future<void> fetchInstalledAnimeExtensions() async {
    final list = await _loadInstalled(ItemType.anime);
    getInstalledRx(ItemType.anime).value = list;
    _filterCachedAvailable(ItemType.anime);
    final available = getRawAvailableRx(ItemType.anime).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.anime);
    }
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    final list = await _loadInstalled(ItemType.manga);
    getInstalledRx(ItemType.manga).value = list;
    _filterCachedAvailable(ItemType.manga);
    final available = getRawAvailableRx(ItemType.manga).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.manga);
    } else if (_hasPendingRepairs() &&
        !_repairRepoRefreshTriggered &&
        _loadRepos(ItemType.manga).isNotEmpty) {
      _repairRepoRefreshTriggered = true;
      unawaited(fetchMangaExtensions());
    }
  }

  static String _sourceDedupeKey(Source source) {
    if (source is ASource &&
        source.pkgName != null &&
        source.pkgName!.isNotEmpty) {
      return 'pkg:${source.pkgName}';
    }
    if (source.id != null && source.id!.isNotEmpty) {
      return 'id:${source.id}';
    }
    return 'name:${source.name ?? ''}_${source.repo ?? ''}';
  }

  static bool _isInstalledSource(
    Source candidate,
    Set<String?> installedIds,
    Set<String> installedPkgs,
  ) {
    if (candidate.id != null &&
        candidate.id!.isNotEmpty &&
        installedIds.contains(candidate.id)) {
      return true;
    }
    if (candidate is ASource &&
        candidate.pkgName != null &&
        candidate.pkgName!.isNotEmpty &&
        installedPkgs.contains(candidate.pkgName)) {
      return true;
    }
    return false;
  }

  void _filterCachedAvailable(ItemType type) {
    final raw = getRawAvailableRx(type).value;
    if (raw.isNotEmpty) {
      final installed = getInstalledRx(type).value;
      final installedIds = installed.map((e) => e.id).toSet();
      final installedPkgs = installed
          .whereType<ASource>()
          .map((e) => e.pkgName)
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toSet();
      getAvailableRx(type).value = List.unmodifiable(
        raw.where((s) => !_isInstalledSource(s, installedIds, installedPkgs)),
      );
    }
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  Future<List<Source>> _loadInstalled(ItemType type) async {
    try {
      final extPath = await _getExtensionsPath();
      final result = await BridgeDispatcher().invokeMethod('loadExtensions', {
        'folderPath': extPath,
      });

      List<dynamic> list = [];
      if (result is List) {
        list = result;
      } else if (result is String) {
        try {
          final decoded = jsonDecode(result);
          if (decoded is List) {
            list = decoded;
          } else if (decoded is Map && decoded['data'] is List) {
            list = decoded['data'] as List;
          }
        } catch (_) {}
      } else if (result is Map && result['data'] is List) {
        list = result['data'] as List;
      }

      final parsedById =
          <String, ({ASource source, String rawVersion, bool needsRepair, String? jarStem})>{};
      final typePkgsSeen = <String>{};

      for (final e in list) {
        final map = e as Map<String, dynamic>;
        final detectedType =
            map['type'] == 'anime' ? ItemType.anime : ItemType.manga;
        if (detectedType != type) continue;

        final className = map['className'] as String;
        final pkgName = (map['pkgName'] as String?)?.isNotEmpty == true
            ? map['pkgName'] as String
            : (className.contains('.')
                ? className.substring(0, className.lastIndexOf('.'))
                : className);
        final rawJarPath = (map['jarPath'] as String?)?.trim() ?? '';
        final rawJarFileName = (map['jarFileName'] as String?)?.trim() ?? '';
        final effectiveJarPath = rawJarPath.isNotEmpty
            ? rawJarPath
            : (rawJarFileName.isNotEmpty ? p.join(extPath, rawJarFileName) : null);
        final jarStem = effectiveJarPath != null && effectiveJarPath.isNotEmpty
            ? p.basenameWithoutExtension(effectiveJarPath)
            : null;
        final iconUrl = getVal<String>('desktop_ext_icon_$pkgName') ??
            (jarStem != null ? getVal<String>('desktop_ext_icon_$jarStem') : null) ??
            'https://aniyomi.org/img/logo-128px.png';
        final rawVersion = (map['version'] as String?)?.trim();
        final effectiveRawVersion =
            (rawVersion != null && rawVersion.isNotEmpty) ? rawVersion : '1.0.0';
        final savedVersion = getVal<String>('desktop_ext_version_$pkgName') ??
            (jarStem != null ? getVal<String>('desktop_ext_version_$jarStem') : null);
        final version = (savedVersion != null &&
                savedVersion.isNotEmpty &&
                compareVersions(savedVersion, effectiveRawVersion) >= 0)
            ? savedVersion
            : effectiveRawVersion;
        final needsRepair = map['needsRepair'] == true;
        final sourceId = map['id']?.toString() ?? className;

        typePkgsSeen.add(pkgName);
        if (effectiveJarPath != null && effectiveJarPath.isNotEmpty) {
          _loadedJarPathsByPkg
              .putIfAbsent(pkgName, () => <String>{})
              .add(effectiveJarPath);
          _loadedJarPathsById
              .putIfAbsent(sourceId, () => <String>{})
              .add(effectiveJarPath);
        }

        final aSource = ASource(
          id: sourceId,
          name: map['name'] as String?,
          lang: map['lang'] as String?,
          pkgName: pkgName,
          version: version,
          isNsfw: map['isNsfw'] as bool? ?? false,
          baseUrl: map['baseUrl'] as String?,
          itemType: detectedType,
          iconUrl: iconUrl,
          jarPath: effectiveJarPath,
        );
        aSource.managerId = id;

        final existing = parsedById[sourceId];
        if (existing == null) {
          parsedById[sourceId] = (
            source: aSource,
            rawVersion: effectiveRawVersion,
            needsRepair: needsRepair,
            jarStem: jarStem,
          );
        } else {
          final verCmp =
              compareVersions(effectiveRawVersion, existing.rawVersion);
          final candidateCanonical = jarStem == pkgName;
          final existingCanonical = existing.jarStem == existing.source.pkgName;
          final shouldReplace = verCmp > 0 ||
              (verCmp == 0 && !needsRepair && existing.needsRepair) ||
              (verCmp == 0 &&
                  needsRepair == existing.needsRepair &&
                  candidateCanonical &&
                  !existingCanonical);
          if (shouldReplace) {
            parsedById[sourceId] = (
              source: aSource,
              rawVersion: effectiveRawVersion,
              needsRepair: needsRepair,
              jarStem: jarStem,
            );
          }
        }
      }

      for (final pkg in typePkgsSeen) {
        final anyWinningNeedsRepair = parsedById.values.any(
          (entry) => entry.source.pkgName == pkg && entry.needsRepair,
        );
        if (anyWinningNeedsRepair) {
          _pkgsNeedingRepair.add(pkg);
        } else {
          _pkgsNeedingRepair.remove(pkg);
        }
      }

      return parsedById.values.map((e) => e.source).toList(growable: false);
    } catch (e) {
      Logger.log('Failed to load desktop extensions: $e');
      return [];
    }
  }

  @override
  Future<void> fetchAnimeExtensions() async {
    final res = await _fetchExtensions(ItemType.anime);
    getAvailableRx(ItemType.anime).value = res;
  }

  @override
  Future<void> fetchMangaExtensions() async {
    final res = await _fetchExtensions(ItemType.manga);
    getAvailableRx(ItemType.manga).value = res;
  }

  @override
  Future<void> fetchNovelExtensions() async {}

  Future<List<Source>> _fetchExtensions(ItemType type) async {
    final repos = _loadRepos(type);
    if (repos.isEmpty) {
      saveCachedSources(type, const [], raw: true);
      saveCachedSources(type, const []);
      getAvailableRx(type).value = const [];
      getRawAvailableRx(type).value = const [];
      return const [];
    }

    getReposRx(type).value = repos;

    final results = await Future.wait(repos.map((r) => _fetchRepo(r, type)));
    final all = results.expand((e) => e).toList(growable: false);

    if (repos.isNotEmpty && all.isEmpty) {
      Logger.log("No sources fetched for $id ($type). Keeping cached sources.");
      return getAvailableRx(type).value;
    }

    final installed = getInstalledRx(type).value;
    final installedIds = installed.map((e) => e.id).toSet();
    final installedPkgs = installed
        .whereType<ASource>()
        .map((e) => e.pkgName)
        .whereType<String>()
        .where((p) => p.isNotEmpty)
        .toSet();

    _detectUpdates(all.whereType<ASource>().toList(), type);

    getRawAvailableRx(type).value = List.unmodifiable(all);

    final available = List<Source>.unmodifiable(
      all.where((s) => !_isInstalledSource(s, installedIds, installedPkgs)),
    );

    saveCachedSources(type, all, raw: true);
    saveCachedSources(type, available);

    return available;
  }

  Future<List<Source>> _fetchRepo(Repo repo, ItemType type) async {
    try {
      final res = await _client.get(Uri.parse(repo.url));
      if (res.statusCode != 200) return const [];
      return await compute(_parseExtensions, (res.bodyBytes, repo.url, type));
    } catch (e) {
      Logger.log("Repo failed ${repo.url}: $e");
      return const [];
    }
  }

  static List<Source> _parseExtensions(
    (Uint8List bodyBytes, String repoUrl, ItemType itemType) args,
  ) {
    final (bodyBytes, repoUrl, targetType) = args;

    try {
      var bytes = bodyBytes as List<int>;
      if (bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B) {
        try {
          bytes = gzip.decode(bytes);
        } catch (e) {
          Logger.log("Failed to decompress gzip repo index: $e");
        }
      }

      final isJson = bytes.isNotEmpty && (bytes[0] == 0x7B || bytes[0] == 0x5B);
      final List<dynamic> decoded;
      if (isJson) {
        final body = utf8.decode(bytes);
        final parsed = jsonDecode(body);
        if (parsed is List) {
          decoded = parsed;
        } else if (parsed is Map && parsed['extensionList'] != null) {
          final extList = parsed['extensionList'];
          if (extList is Map && extList['extensions'] is List) {
            decoded = (extList['extensions'] as List).map((ext) {
              final extMap = ext as Map<String, dynamic>;
              final res = extMap['resources'] as Map<String, dynamic>?;
              final sources = extMap['sources'] as List<dynamic>?;
              final warning = extMap['contentWarning'];
              final isNsfw = warning == 'CONTENT_WARNING_NSFW' ||
                  warning == 'CONTENT_WARNING_MIXED' ||
                  warning == 2 ||
                  warning == 3;
              return {
                'name': extMap['name'],
                'pkg': extMap['packageName'] ?? extMap['pkg'],
                'apk': res?['apkUrl']?.toString().split('/').last ??
                    extMap['apk'],
                'apkUrl': res?['apkUrl'],
                'iconUrl': res?['iconUrl'],
                'lang': (sources != null && sources.isNotEmpty)
                    ? (sources.first as Map<String, dynamic>)['language'] ??
                        'all'
                    : 'all',
                'code': extMap['versionCode'] ?? extMap['code'],
                'version': extMap['versionName'] ?? extMap['version'],
                'isNsfw': isNsfw,
                'sources': sources?.map((s) {
                  final sm = s as Map<String, dynamic>;
                  return {
                    'id': sm['id'],
                    'name': sm['name'],
                    'lang': sm['language'] ?? sm['lang'],
                    'baseUrl': sm['homeUrl'] ?? sm['baseUrl'],
                  };
                }).toList(),
              };
            }).toList();
          } else {
            return const [];
          }
        } else {
          return const [];
        }
      } else {
        decoded = PbDecoder.decodeIndex(bytes);
      }

      var baseIconUrl = repoUrl
          .replaceAll('/index.min.json', '')
          .replaceAll('/index.json', '')
          .replaceAll('/index.pb.gz', '')
          .replaceAll('/index.pb', '');
      if (baseIconUrl.endsWith('/')) {
        baseIconUrl = baseIconUrl.substring(0, baseIconUrl.length - 1);
      }
      final sources = <Source>[];

      for (final item in decoded) {
        final map = item as Map<String, dynamic>;
        final name = map['name'] as String? ?? '';
        final pkg = map['pkg'] as String? ?? '';

        var detectedType = (name.startsWith('AniZen: ') ||
                name.startsWith('Aniyomi: '))
            ? ItemType.anime
            : name.startsWith('Tachiyomi: ')
                ? ItemType.manga
                : null;

        if (detectedType == null) {
          if (pkg.contains('.anime.')) {
            detectedType = ItemType.anime;
          } else if (pkg.contains('.manga.')) {
            detectedType = ItemType.manga;
          } else {
            detectedType = targetType;
          }
        }

        if (detectedType != targetType) continue;

        final rawIconUrl = map['iconUrl'] as String? ?? '';
        final rawApkUrl = map['apkUrl'] as String? ?? '';

        var cleanName = name;
        if (cleanName.startsWith('AniZen: ')) {
          cleanName = cleanName.substring(8);
        } else if (cleanName.startsWith('Aniyomi: ')) {
          cleanName = cleanName.substring(9);
        } else if (cleanName.startsWith('Tachiyomi: ')) {
          cleanName = cleanName.substring(10);
        }

        final rawSourceId = map["sources"] != null &&
                map["sources"] is List &&
                (map["sources"] as List).isNotEmpty
            ? (map["sources"] as List).first['id']?.toString() ?? ''
            : '';
        final fallbackId = pkg.isNotEmpty ? pkg : cleanName;
        final resolvedId = rawSourceId.isNotEmpty ? rawSourceId : fallbackId;
        final isNsfw = map['isNsfw'] == true ||
            map['nsfw'] == 1 ||
            map['nsfw'] == true ||
            map['nsfw']?.toString() == '1';

        final rawBaseUrl = extractSourceBaseUrl(map, cleanName);

        sources.add(
          ASource(
            id: resolvedId,
            name: cleanName,
            baseUrl: rawBaseUrl,
            pkgName: pkg.isNotEmpty ? pkg : null,
            apkName: (rawApkUrl.startsWith('http') ? rawApkUrl : map['apk'])?.toString(),
            lang: map['lang'] is List
                ? (map['lang'] as List).map((e) => e.toString()).join(',')
                : map['lang']?.toString(),
            version: map['version']?.toString(),
            isNsfw: isNsfw,
            itemType: detectedType,
            repo: repoUrl,
            iconUrl: rawIconUrl.startsWith('http')
                ? rawIconUrl
                : "$baseIconUrl/icon/${map['pkg']}.png",
          )..managerId = 'aniyomi-desktop',
        );
      }

      final Map<String, List<ASource>> grouped = {};
      for (final s in sources) {
        final key = (s as ASource).pkgName ?? s.name ?? "unknown";
        grouped.putIfAbsent(key, () => []).add(s);
      }

      final filtered = <ASource>[];
      for (final group in grouped.values) {
        if (group.length > 1) {
          final allSource = group.firstWhere((s) => s.lang == 'all',
              orElse: () => group.firstWhere((s) => s.lang == 'en',
                  orElse: () => group.first));
          if ((allSource.baseUrl?.trim().isEmpty ?? true)) {
            final fallbackUrl = group
                .map((s) => s.baseUrl?.trim() ?? '')
                .firstWhereOrNull((u) => u.isNotEmpty);
            if (fallbackUrl != null) {
              allSource.baseUrl = fallbackUrl;
            }
          }
          for (final s in group) {
            s.langs = group;
          }
          filtered.add(allSource);
        } else {
          filtered.add(group.first);
        }
      }

      return List.unmodifiable(filtered);
    } catch (e) {
      debugPrint(
          "AnymeXExtensionBridge: [Desktop Source] Failed to parse extensions from $repoUrl: $e");
      return const [];
    }
  }

  bool _hasPendingRepairs([List<ASource>? available]) {
    if (_pkgsNeedingRepair.isEmpty) return false;
    if (available == null) return true;
    return _pkgsNeedingRepair.any((pkg) {
      final repoMatch = available.firstWhereOrNull(
        (s) => s.pkgName == pkg && (s.apkUrl?.isNotEmpty ?? false),
      );
      if (repoMatch == null) return false;
      return !_repairAttemptedKeys.contains('$pkg|${repoMatch.apkUrl!}');
    });
  }

  Future<void> _repairDamagedPackages(
    List<ASource> available,
    ItemType type,
  ) async {
    if (_isRepairingDamaged) return;
    final candidates = _pkgsNeedingRepair.where((pkg) {
      final repoMatch = available.firstWhereOrNull(
        (s) => s.pkgName == pkg && (s.apkUrl?.isNotEmpty ?? false),
      );
      if (repoMatch == null) return false;
      return !_repairAttemptedKeys.contains('$pkg|${repoMatch.apkUrl!}');
    }).toList(growable: false);
    if (candidates.isEmpty) {
      if (_pkgsNeedingRepair.isNotEmpty &&
          !_repairRepoRefreshTriggered &&
          _loadRepos(type).isNotEmpty) {
        _repairRepoRefreshTriggered = true;
        if (type == ItemType.anime) {
          unawaited(fetchAnimeExtensions());
        } else {
          unawaited(fetchMangaExtensions());
        }
      }
      return;
    }

    _isRepairingDamaged = true;
    int repairedCount = 0;
    bool hadDownloadFailure = false;
    try {
      final extDir = await _getExtensionsPath();
      final installed =
          getInstalledRx(type).value.whereType<ASource>().toList();

      for (final pkgName in candidates) {
        final repoMatch = available.firstWhereOrNull(
          (s) => s.pkgName == pkgName && (s.apkUrl?.isNotEmpty ?? false),
        );
        if (repoMatch == null) continue;

        final apkUrl = repoMatch.apkUrl!;
        _repairAttemptedKeys.add('$pkgName|$apkUrl');
        final tempApk = File(p.join(
          Directory.systemTemp.path,
          'repair_${pkgName}_${DateTime.now().millisecondsSinceEpoch}.apk',
        ));
        final outJarPath = p.join(extDir, '$pkgName.jar');
        final tempJarPath = '$outJarPath.repair.tmp';

        try {
          Logger.log(
            '[AutoRepair] Re-converting $pkgName from $apkUrl to repair extension bytecode...',
          );
          final apkRes = await _client.get(Uri.parse(apkUrl));
          if (apkRes.statusCode != 200 || apkRes.bodyBytes.isEmpty) {
            hadDownloadFailure = true;
            Logger.log(
              '[AutoRepair] Failed to download APK for $pkgName: HTTP ${apkRes.statusCode}',
            );
            continue;
          }
          await tempApk.writeAsBytes(apkRes.bodyBytes);

          await BridgeDispatcher().invokeMethod('convertApk', {
            'apkPath': tempApk.path,
            'outJarPath': tempJarPath,
          });

          final tempJarFile = File(tempJarPath);
          if (!await tempJarFile.exists() || await tempJarFile.length() == 0) {
            Logger.log(
              '[AutoRepair] Conversion produced empty JAR for $pkgName',
            );
            continue;
          }

          for (final inst in installed.where((s) => s.pkgName == pkgName)) {
            if (inst.id != null && inst.id!.isNotEmpty) {
              try {
                await BridgeDispatcher().invokeMethod(
                  'unloadExtension',
                  {'sourceId': inst.id},
                );
              } catch (_) {}
            }
          }

          if (!_pkgsNeedingRepair.contains(pkgName)) {
            await tempJarFile.delete();
            Logger.log(
              '[AutoRepair] Skipped writing $pkgName.jar because it was uninstalled during repair',
            );
            continue;
          }

          final targetFile = File(outJarPath);
          if (await targetFile.exists()) {
            await targetFile.delete();
          }
          await tempJarFile.rename(outJarPath);

          // Remove any stale mismatched-filename JARs for the same package
          final normalizedTarget = p.normalize(targetFile.absolute.path);
          final staleJars = findMatchingExtensionJars(
            extDir,
            pkgName: pkgName,
            extraJarPaths: _loadedJarPathsByPkg[pkgName] ?? const [],
          );
          for (final stale in staleJars) {
            if (p.equals(p.normalize(stale.absolute.path), normalizedTarget)) {
              continue;
            }
            try {
              if (await stale.exists()) {
                await stale.delete();
                Logger.log(
                  '[AutoRepair] Removed stale duplicate JAR ${p.basename(stale.path)} for $pkgName',
                );
              }
            } catch (_) {}
          }

          if (repoMatch.version != null && repoMatch.version!.isNotEmpty) {
            setVal('desktop_ext_version_$pkgName', repoMatch.version);
          }
          _pkgsNeedingRepair.remove(pkgName);
          repairedCount++;
          Logger.log('[AutoRepair] Repaired $pkgName.jar successfully');
        } catch (e) {
          Logger.log('[AutoRepair] Error repairing $pkgName: $e');
          try {
            final tmpJar = File(tempJarPath);
            if (await tmpJar.exists()) await tmpJar.delete();
          } catch (_) {}
        } finally {
          try {
            if (await tempApk.exists()) await tempApk.delete();
          } catch (_) {}
        }
      }
    } finally {
      _isRepairingDamaged = false;
    }

    if (hadDownloadFailure &&
        _pkgsNeedingRepair.isNotEmpty &&
        !_repairRepoRefreshTriggered &&
        _loadRepos(type).isNotEmpty) {
      _repairRepoRefreshTriggered = true;
      if (type == ItemType.anime) {
        unawaited(fetchAnimeExtensions());
      } else {
        unawaited(fetchMangaExtensions());
      }
    }

    if (repairedCount > 0) {
      Logger.log(
        '[AutoRepair] Reloading extensions after repairing $repairedCount JAR(s)...',
      );
      if (type == ItemType.anime) {
        await fetchInstalledAnimeExtensions();
      } else {
        await fetchInstalledMangaExtensions();
      }
    }
  }

  void _detectUpdates(List<ASource> available, ItemType type) {
    final installed = getInstalledRx(type).value.whereType<ASource>().toList();

    bool changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      final repo = available.firstWhereOrNull((s) {
        if (inst.pkgName != null && inst.pkgName!.isNotEmpty) {
          return s.pkgName == inst.pkgName;
        }
        return s.id == inst.id || s.name == inst.name;
      });

      if (repo == null) continue;

      final needsRepair =
          inst.pkgName != null && _pkgsNeedingRepair.contains(inst.pkgName);
      if (compareVersions(repo.version ?? "0", inst.version ?? "0") > 0 ||
          needsRepair) {
        installed[i] = inst
          ..hasUpdate = true
          ..apkName = repo.apkName
          ..repo = repo.repo
          ..iconUrl = repo.iconUrl
          ..versionLast = repo.version;

        changed = true;
      }
    }

    if (changed) {
      getInstalledRx(type).value = List.unmodifiable(installed);
    }

    if (_hasPendingRepairs()) {
      unawaited(_repairDamagedPackages(available, type));
    }
  }

  static String normalizeRepoUrl(String rawUrl) {
    var trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return trimmed;

    // Convert github.com/<owner>/<repo>/raw/<branch>/<path> to raw.githubusercontent.com
    if (parsed.host.toLowerCase() == 'github.com') {
      final segs = parsed.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length >= 4 && segs[2] == 'raw') {
        final owner = segs[0];
        final repo = segs[1];
        final rest = segs.sublist(3).join('/');
        return 'https://raw.githubusercontent.com/$owner/$repo/$rest';
      }
      if (segs.length >= 4 && segs[2] == 'blob') {
        final owner = segs[0];
        final repo = segs[1];
        final rest = segs.sublist(3).join('/');
        return 'https://raw.githubusercontent.com/$owner/$repo/$rest';
      }
      // Bare GitHub repository URL like https://github.com/Nyora-Manga/nyora-mihon
      if (segs.length == 2) {
        final owner = segs[0];
        final repo = segs[1].replaceAll(RegExp(r'\.git$'), '');
        return 'https://raw.githubusercontent.com/$owner/$repo/main/index.min.json';
      }
    }
    return trimmed;
  }

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    try {
      final normalizedUrl = normalizeRepoUrl(repoUrl);
      final uri = Uri.tryParse(normalizedUrl);
      if (uri == null || !uri.hasScheme) {
        throw Exception("Invalid repo URL");
      }

      final repos = _loadRepos(type);
      if (repos.any((r) => Extension.isMatchingRepoUrl(r.url, normalizedUrl))) {
        return;
      }

      var effectiveUrl = normalizedUrl;
      var res = await _client.get(uri);
      if (res.statusCode != 200 &&
          effectiveUrl.endsWith('/main/index.min.json')) {
        // Fallback to /repo/index.pb or /repo/index.min.json for bare GitHub repo URLs.
        for (final candidate in [
          effectiveUrl.replaceFirst('/main/index.min.json', '/repo/index.pb'),
          effectiveUrl.replaceFirst(
              '/main/index.min.json', '/repo/index.min.json'),
          effectiveUrl.replaceFirst('/main/index.min.json', '/main/index.pb'),
        ]) {
          final tryRes = await _client.get(Uri.parse(candidate));
          if (tryRes.statusCode == 200) {
            effectiveUrl = candidate;
            res = tryRes;
            break;
          }
        }
      }
      if (res.statusCode != 200) {
        throw Exception("Failed to fetch repo");
      }

      final repo = Repo(
        url: effectiveUrl,
        iconUrl: Extension.resolveRepoIconUrl(effectiveUrl),
        managerId: id,
      );
      final updatedRepos = List<Repo>.from(repos)..add(repo);
      _saveRepos(updatedRepos, type);

      final parsed = await compute(
        _parseExtensions,
        (res.bodyBytes, effectiveUrl, type),
      );

      final rawRx = getRawAvailableRx(type);
      final mergedRaw = {
        for (final s in rawRx.value) _sourceDedupeKey(s): s,
        for (final s in parsed) _sourceDedupeKey(s): s,
      }.values.toList(growable: false);
      rawRx.value = List.unmodifiable(mergedRaw);

      final installed = getInstalledRx(type).value;
      final installedIds = installed.map((e) => e.id).toSet();
      final installedPkgs = installed
          .whereType<ASource>()
          .map((e) => e.pkgName)
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toSet();
      final available = mergedRaw
          .where((s) => !_isInstalledSource(s, installedIds, installedPkgs))
          .toList(growable: false);

      getAvailableRx(type).value = List.unmodifiable(available);
      saveCachedSources(type, mergedRaw, raw: true);
      saveCachedSources(type, available);
      getReposRx(type).value = updatedRepos;
    } catch (e) {
      Logger.log("Failed to add repo $repoUrl: $e");
      rethrow;
    }
  }

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {
    try {
      final repos = _loadRepos(type)
          .where((r) => !Extension.isMatchingRepoUrl(r.url, repoUrl))
          .toList(growable: false);
      _saveRepos(repos, type);
      getReposRx(type).value = repos;

      purgeRepoFromAvailable(repoUrl, type);
    } catch (e) {
      Logger.log("Failed to remove repo $repoUrl: $e");
    }
  }

  List<Repo> _loadRepos(ItemType type) {
    try {
      final newKey = 'aniyomi${type.name}Repos';
      final oldKey = 'aniyomi${type.name}ReposV2';

      final raw = getVal(newKey) ?? getVal(oldKey);
      if (raw == null) return const [];

      final repos = <Repo>[];
      if (raw is List) {
        for (final item in raw) {
          try {
            if (item is String) {
              final trimmed = item.trim();
              if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
                final decoded = jsonDecode(trimmed);
                if (decoded is Map<String, dynamic>) {
                  repos.add(Repo.fromJson(decoded));
                } else if (decoded is Map) {
                  repos.add(Repo.fromJson(Map<String, dynamic>.from(decoded)));
                }
              } else if (trimmed.isNotEmpty) {
                repos.add(Repo(
                  url: trimmed,
                  iconUrl: Extension.resolveRepoIconUrl(trimmed),
                  managerId: id,
                ));
              }
            } else if (item is Map<String, dynamic>) {
              repos.add(Repo.fromJson(item));
            } else if (item is Map) {
              repos.add(Repo.fromJson(Map<String, dynamic>.from(item)));
            }
          } catch (_) {}
        }
      }
      return repos.toSet().toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  void _saveRepos(List<Repo> repos, ItemType type) {
    final key = 'aniyomi${type.name}Repos';
    setVal(
      key,
      repos.toSet().map((e) => jsonEncode(e.toJson())).toList(growable: false),
    );
  }

  @override
  Future<void> installSource(Source source, {String? customPath}) async {
    var aSource = source as ASource;
    if (aSource.apkUrl == null || aSource.apkUrl!.isEmpty) {
      final type = aSource.itemType ?? ItemType.anime;
      final available = [
        ...getRawAvailableRx(type).value.whereType<ASource>(),
        ...getAvailableRx(type).value.whereType<ASource>(),
      ];
      final repoMatch = available.firstWhereOrNull((s) =>
          (s.pkgName != null && s.pkgName == aSource.pkgName) ||
          s.id == aSource.id ||
          s.name == aSource.name);
      if (repoMatch != null) {
        aSource.apkName = repoMatch.apkName;
        aSource.iconUrl = repoMatch.iconUrl;
        aSource.repo = repoMatch.repo;
        if (repoMatch.version != null && repoMatch.version!.isNotEmpty) {
          aSource.versionLast = repoMatch.version;
          aSource.hasUpdate = true;
        }
      }
    }

    if (aSource.apkUrl == null || aSource.apkUrl!.isEmpty) {
      return Future.error('Source APK URL is required for installation.');
    }

    try {
      final pkgName = aSource.pkgName ??
          aSource.apkName?.replaceAll('.apk', '') ??
          'unknown_ext';

      final extDir = await _getExtensionsPath();
      final tempZipFile = File(p.join(
          Directory.systemTemp.path,
          '${pkgName}_${DateTime.now().millisecondsSinceEpoch}.apk'));

      final apkRes = await _client.get(Uri.parse(aSource.apkUrl!));
      if (apkRes.statusCode != 200) {
        throw Exception(
            'Failed to download extension APK: HTTP ${apkRes.statusCode}');
      }
      await tempZipFile.writeAsBytes(apkRes.bodyBytes);

      final outJarPath = p.join(extDir, '$pkgName.jar');
      Logger.log("Converting Aniyomi APK to JAR via sidecar (embedded dex2jar)...");

      try {
        await BridgeDispatcher().invokeMethod('convertApk', {
          'apkPath': tempZipFile.path,
          'outJarPath': outJarPath,
        });
      } finally {
        try {
          if (await tempZipFile.exists()) await tempZipFile.delete();
        } catch (_) {}
      }

      if (!File(outJarPath).existsSync()) {
        throw Exception("Conversion finished but output JAR was not created at $outJarPath");
      }

      // Remove any older mismatched-filename JARs belonging to the same package
      final normalizedOutJar = p.normalize(File(outJarPath).absolute.path);
      final staleJars = findMatchingExtensionJars(
        extDir,
        pkgName: pkgName,
        jarPath: aSource.jarPath,
        extraJarPaths: _loadedJarPathsByPkg[pkgName] ?? const [],
      );
      for (final stale in staleJars) {
        if (p.equals(p.normalize(stale.absolute.path), normalizedOutJar)) {
          continue;
        }
        try {
          if (await stale.exists()) {
            await stale.delete();
            Logger.log(
              'Removed stale mismatched extension JAR: ${p.basename(stale.path)}',
            );
          }
        } catch (_) {}
      }
      _pkgsNeedingRepair.remove(pkgName);

      if (aSource.iconUrl != null) {
        setVal('desktop_ext_icon_$pkgName', aSource.iconUrl);
      }
      final versionToSave = aSource.hasUpdate == true ? aSource.versionLast : aSource.version;
      if (versionToSave != null) {
        setVal('desktop_ext_version_$pkgName', versionToSave);
      }

      final targetType = aSource.itemType ?? ItemType.manga;
      final avail = getAvailableRx(targetType);
      avail.value = avail.value.where((e) => e.id != aSource.id).toList();
      saveCachedSources(targetType, avail.value);

      if (targetType == ItemType.anime) {
        await fetchInstalledAnimeExtensions();
      } else {
        await fetchInstalledMangaExtensions();
      }
    } catch (e) {
      Logger.log('Error installing desktop source: $e');
      rethrow;
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source is ASource ? source : ASource.fromJson(source.toJson());
    final pkgName = s.pkgName?.trim() ?? '';
    final sourceId = s.id?.trim() ?? '';
    final jarPath = s.jarPath?.trim() ?? '';
    if (pkgName.isEmpty && sourceId.isEmpty && jarPath.isEmpty) {
      throw Exception('Source ID required');
    }

    final type = s.itemType ?? ItemType.manga;

    try {
      final extPath = await _getExtensionsPath();
      final currentInstalled = getInstalledRx(type).value;

      final extraPaths = <String>{
        if (pkgName.isNotEmpty) ...?_loadedJarPathsByPkg[pkgName],
        if (sourceId.isNotEmpty) ...?_loadedJarPathsById[sourceId],
      };

      final matchingJars = findMatchingExtensionJars(
        extPath,
        pkgName: pkgName.isNotEmpty ? pkgName : null,
        jarPath: jarPath.isNotEmpty ? jarPath : null,
        extraJarPaths: extraPaths,
      );
      final deletedJarNormalizedPaths =
          matchingJars.map((f) => p.normalize(f.absolute.path)).toSet();

      final idsToUnload = <String>{
        if (sourceId.isNotEmpty) sourceId,
      };
      for (final inst in currentInstalled) {
        final instId = inst.id?.trim() ?? '';
        if (instId.isEmpty) continue;
        final matchesPkg =
            pkgName.isNotEmpty && inst is ASource && inst.pkgName == pkgName;
        final matchesJar = inst is ASource &&
            (inst.jarPath?.trim().isNotEmpty ?? false) &&
            deletedJarNormalizedPaths
                .contains(p.normalize(File(inst.jarPath!).absolute.path));
        if (matchesPkg || matchesJar) {
          idsToUnload.add(instId);
        }
      }

      for (final idToUnload in idsToUnload) {
        try {
          await BridgeDispatcher()
              .invokeMethod('unloadExtension', {'sourceId': idToUnload});
        } catch (e) {
          Logger.log(
              'Warning: Could not natively unload extension $idToUnload from JVM: $e');
        }
      }

      final stemsToClear = <String>{
        if (pkgName.isNotEmpty) pkgName,
      };
      for (final jarFile in matchingJars) {
        stemsToClear.add(p.basenameWithoutExtension(jarFile.path));
        if (await jarFile.exists()) {
          await jarFile.delete();
          Logger.log('Deleted desktop extension JAR: ${jarFile.path}');
        }
      }

      for (final jarFile in matchingJars) {
        if (await jarFile.exists()) {
          throw Exception(
              'Failed to remove extension file: ${p.basename(jarFile.path)}');
        }
      }

      for (final stem in stemsToClear) {
        await KvStore.remove('desktop_ext_icon_$stem');
        await KvStore.remove('desktop_ext_version_$stem');
        _pkgsNeedingRepair.remove(stem);
        _repairAttemptedKeys
            .removeWhere((k) => k == stem || k.startsWith('$stem|'));
        _loadedJarPathsByPkg.remove(stem);
      }
      for (final idToUnload in idsToUnload) {
        _loadedJarPathsById.remove(idToUnload);
      }

      final installed = currentInstalled.where((e) {
        if (e.id != null && idsToUnload.contains(e.id)) return false;
        if (pkgName.isNotEmpty && e is ASource && e.pkgName == pkgName) {
          return false;
        }
        if (e is ASource && (e.jarPath?.trim().isNotEmpty ?? false)) {
          if (deletedJarNormalizedPaths
              .contains(p.normalize(File(e.jarPath!).absolute.path))) {
            return false;
          }
        }
        return true;
      }).toList(growable: false);
      getInstalledRx(type).value = List.unmodifiable(installed);

      _filterCachedAvailable(type);
      saveCachedSources(type, getAvailableRx(type).value);

      Logger.log(
          'Successfully uninstalled desktop package: ${pkgName.isNotEmpty ? pkgName : sourceId}');
    } catch (e) {
      Logger.log(
          'Error uninstalling ${pkgName.isNotEmpty ? pkgName : sourceId}: $e');
      rethrow;
    }
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Set<String> get schemes => {"aniyomi", "tachiyomi", "anizen", "mihon"};

  @override
  void handleSchemes(Uri uri) {
    final url = uri.queryParameters["url"];
    if (url != null && url.isNotEmpty) {
      final scheme = uri.scheme.toLowerCase();
      addRepo(
        url,
        (scheme == "aniyomi" || scheme == "anizen")
            ? ItemType.anime
            : ItemType.manga,
      );
    }
  }
}
