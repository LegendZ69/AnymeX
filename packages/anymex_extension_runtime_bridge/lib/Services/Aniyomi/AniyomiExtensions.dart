import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'PbDecoder.dart';
import 'package:device_apps/device_apps.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:install_plugin/install_plugin.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:get/get.dart';
import '../../Logger.dart';
import '../../Settings/KvStore.dart';
import '../../anymex_extension_runtime_bridge.dart';
import '../Mangayomi/http/m_client.dart';
import 'AniyomiSourceMethods.dart';
import 'Models/Source.dart';

class AniyomiExtensions extends Extension {
  final _client = MClient.init();

  @override
  String get id => 'aniyomi';

  @override
  String get name => 'Aniyomi';

  @override
  String get icon => 'https://aniyomi.org/img/logo-128px.png';

  @override
  SourceMethods createSourceMethods(Source source) =>
      AniyomiSourceMethods(source);

  static const platform = MethodChannel('aniyomiExtensionBridge');

  @override
  bool get supportsNovel => false;

  @override
  bool get requiresPlugin => true;

  @override
  Map<String, ExtensionSetting>? get settings => {
        'use_internal_anime_extension_loading': ExtensionSetting(
          label: 'Aniyomi Internal Anime Extensions',
          description:
              'Install anime extensions only to AnymeX (No Package Manager)',
          value: getVal<bool>('use_internal_anime_extension_loading',
                  defaultValue: false) ??
              false,
          type: 'bool',
          onChanged: (val) {
            setVal('use_internal_anime_extension_loading', val as bool);
          },
        ),
        'use_internal_manga_extension_loading': ExtensionSetting(
          label: 'Aniyomi Internal Manga Extensions',
          description:
              'Install manga extensions only to AnymeX (No Package Manager)',
          value: getVal<bool>('use_internal_manga_extension_loading',
                  defaultValue: false) ??
              false,
          type: 'bool',
          onChanged: (val) {
            setVal('use_internal_manga_extension_loading', val as bool);
          },
        ),
        'custom_anime_apk_path': ExtensionSetting(
          label: 'Custom Anime APK Path',
          description: 'Custom path to load anime extension APKs from',
          value:
              getVal<String>('custom_anime_apk_path', defaultValue: '') ?? '',
          type: 'string',
          onChanged: (val) {
            setVal('custom_anime_apk_path', val as String);
          },
        ),
        'custom_manga_apk_path': ExtensionSetting(
          label: 'Custom Manga APK Path',
          description: 'Custom path to load manga extension APKs from',
          value:
              getVal<String>('custom_manga_apk_path', defaultValue: '') ?? '',
          type: 'string',
          onChanged: (val) {
            setVal('custom_manga_apk_path', val as String);
          },
        ),
      };

  @override
  Source parseSourceJson(Map<String, dynamic> json) => ASource.fromJson(json);

  @override
  bool shouldRefreshCachedAvailable(ItemType type, List<Source> cached) =>
      Extension.cachedNeedsBaseUrlRefresh(cached);

  static String? _extractSourceBaseUrl(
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
    final path =
        getVal<String>('custom_anime_apk_path', defaultValue: '') ?? '';
    final list = await _loadInstalled(
        'getInstalledAnimeExtensions', ItemType.anime, path);
    getInstalledRx(ItemType.anime).value = list;
    _filterCachedAvailable(ItemType.anime);
    final available =
        getRawAvailableRx(ItemType.anime).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.anime);
    }
  }

  @override
  Future<void> fetchInstalledMangaExtensions() async {
    final path =
        getVal<String>('custom_manga_apk_path', defaultValue: '') ?? '';
    final list = await _loadInstalled(
        'getInstalledMangaExtensions', ItemType.manga, path);
    getInstalledRx(ItemType.manga).value = list;
    _filterCachedAvailable(ItemType.manga);
    final available =
        getRawAvailableRx(ItemType.manga).value.whereType<ASource>().toList();
    if (available.isNotEmpty) {
      _detectUpdates(available, ItemType.manga);
    }
  }

  void _filterCachedAvailable(ItemType type) {
    final raw = getRawAvailableRx(type).value;
    if (raw.isNotEmpty) {
      final installedIds = getInstalledRx(type).value.map((e) => e.id).toSet();
      getAvailableRx(type).value = List.unmodifiable(
        raw.where((s) => !installedIds.contains(s.id)),
      );
    }
  }

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  Future<List<Source>> _loadInstalled(
      String method, ItemType type, String path) async {
    try {
      final List<dynamic> result = await platform.invokeMethod(method, path);
      final parsed = result
          .map((e) =>
              ASource.fromJson(Map<String, dynamic>.from(e))..managerId = id)
          .where((s) => s.itemType == type)
          .toList(growable: false);

      final Map<String, List<ASource>> grouped = {};
      for (final s in parsed) {
        if (s.pkgName != null && s.pkgName!.isNotEmpty) {
          try {
            final isSys = await DeviceApps.isAppInstalled(s.pkgName!);
            s.isPrivate = !isSys;
          } catch (_) {}
        }
        final key = s.pkgName ?? s.name ?? "unknown";
        grouped.putIfAbsent(key, () => []).add(s);
      }

      final filtered = <ASource>[];
      for (final group in grouped.values) {
        if (group.length > 1) {
          final allSource = group.firstWhere((s) => s.lang == 'all',
              orElse: () => group.firstWhere((s) => s.lang == 'en',
                  orElse: () => group.first));
          for (final s in group) {
            s.langs = group;
          }
          filtered.add(allSource);
        } else {
          filtered.add(group.first);
        }
      }

      return filtered;
    } catch (e) {
      return [];
    }
  }

  Future<List<Source>> getInstalledAnimeExtensions() async {
    await fetchInstalledAnimeExtensions();
    return getInstalledRx(ItemType.anime).value;
  }

  Future<List<Source>> getInstalledMangaExtensions() async {
    await fetchInstalledMangaExtensions();
    return getInstalledRx(ItemType.manga).value;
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

    _detectUpdates(all.whereType<ASource>().toList(), type);

    getRawAvailableRx(type).value = List.unmodifiable(all);

    final available = List<Source>.unmodifiable(
      all.where((s) => !installedIds.contains(s.id)),
    );

    saveCachedSources(type, all, raw: true);
    saveCachedSources(type, available);

    return available;
  }

  Future<List<Source>> _fetchRepo(Repo repo, ItemType type) async {
    try {
      final res = await _client.get(
        Uri.parse(repo.url),
        headers: Extension.repoNoCacheHeaders,
      );
      if (res.statusCode != 200) return const [];
      return await compute(_parseExtensions, (res.bodyBytes, repo.url, type, id));
    } catch (e) {
      Logger.log("Repo failed ${repo.url}: $e");
      return const [];
    }
  }

  static List<Source> _parseExtensions(
    (
      Uint8List bodyBytes,
      String repoUrl,
      ItemType itemType,
      String managerId
    ) args,
  ) {
    final (bodyBytes, repoUrl, targetType, managerId) = args;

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

        final rawBaseUrl = _extractSourceBaseUrl(map, cleanName);

        sources.add(
          ASource(
            id: map["sources"] != null &&
                    map["sources"] is List &&
                    (map["sources"] as List).isNotEmpty
                ? (map["sources"] as List).first['id']?.toString() ?? ''
                : '',
            name: cleanName,
            baseUrl: rawBaseUrl,
            pkgName: map['pkg']?.toString(),
            apkName: (rawApkUrl.startsWith('http') ? rawApkUrl : map['apk'])?.toString(),
            lang: map['lang'] is List
                ? (map['lang'] as List).map((e) => e.toString()).join(',')
                : map['lang']?.toString(),
            version: map['version']?.toString(),
            isNsfw: map['isNsfw'] ?? false,
            itemType: detectedType,
            repo: repoUrl,
            iconUrl: rawIconUrl.startsWith('http')
                ? rawIconUrl
                : "$baseIconUrl/icon/${map['pkg']}.png",
          )..managerId = managerId,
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
          if (allSource.baseUrl?.trim().isEmpty ?? true) {
            for (final s in group) {
              final candidate = s.baseUrl?.trim() ?? '';
              if (candidate.isNotEmpty) {
                allSource.baseUrl = candidate;
                break;
              }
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
      Logger.log("Failed to parse extensions from $repoUrl: $e");
      return const [];
    }
  }

  ASource? _pickHighestVersionRepoMatch(
    Iterable<ASource> available, {
    String? pkgName,
    String? id,
    String? name,
    String? managerId,
    bool requireApkUrl = false,
  }) {
    final cleanPkg = pkgName?.trim().toLowerCase() ?? '';
    final cleanId = id?.trim() ?? '';
    final cleanName = name?.trim().toLowerCase() ?? '';

    ASource? pickBest(Iterable<ASource> matches) {
      ASource? best;
      for (final cand in matches) {
        if (requireApkUrl && (cand.apkUrl?.trim().isEmpty ?? true)) continue;
        if (best == null) {
          best = cand;
          continue;
        }
        final cmp = compareVersions(cand.version ?? '0', best.version ?? '0');
        if (cmp > 0) {
          best = cand;
        } else if (cmp == 0) {
          final candHasApk = cand.apkUrl?.trim().isNotEmpty ?? false;
          final bestHasApk = best.apkUrl?.trim().isNotEmpty ?? false;
          if (candHasApk && !bestHasApk) best = cand;
        }
      }
      return best;
    }

    if (cleanPkg.isNotEmpty) {
      final byPkg = pickBest(
        available.where((s) => (s.pkgName?.trim().toLowerCase() ?? '') == cleanPkg),
      );
      if (byPkg != null) return byPkg;
    }
    if (cleanId.isNotEmpty) {
      final byId = pickBest(available.where((s) => (s.id?.trim() ?? '') == cleanId));
      if (byId != null) return byId;
    }
    if (cleanName.isNotEmpty) {
      return pickBest(
        available.where((s) {
          if ((s.name?.trim().toLowerCase() ?? '') != cleanName) return false;
          if (s.managerId != null && managerId != null) {
            return s.managerId == managerId;
          }
          return true;
        }),
      );
    }
    return null;
  }

  void _detectUpdates(List<ASource> available, ItemType type) {
    final installed = getInstalledRx(type).value.whereType<ASource>().toList();

    bool changed = false;

    for (var i = 0; i < installed.length; i++) {
      final inst = installed[i];
      final repo = _pickHighestVersionRepoMatch(
        available,
        pkgName: inst.pkgName,
        id: inst.id,
        name: inst.name,
        managerId: inst.managerId,
      );

      if (repo == null) continue;

      if (compareVersions(repo.version ?? "0", inst.version ?? "0") > 0) {
        installed[i] = inst
          ..hasUpdate = true
          ..apkName = repo.apkName
          ..repo = repo.repo
          ..iconUrl = repo.iconUrl ?? inst.iconUrl
          ..versionLast = repo.version;

        changed = true;
      } else {
        final nextRepo = repo.repo ?? inst.repo;
        if (inst.hasUpdate == true || inst.repo != nextRepo) {
          installed[i] = inst
            ..hasUpdate = false
            ..versionLast = null
            ..repo = nextRepo;
          changed = true;
        }
      }
    }

    if (changed) {
      getInstalledRx(type).value = List.unmodifiable(installed);
    }
  }

  @override
  Future<void> installSource(Source source, {String? customPath}) async {
    var aSource = source as ASource;

    final allAvailable = [
      ...getRawAvailableRx(ItemType.anime).value.whereType<ASource>(),
      ...getRawAvailableRx(ItemType.manga).value.whereType<ASource>(),
      ...getAvailableRx(ItemType.anime).value.whereType<ASource>(),
      ...getAvailableRx(ItemType.manga).value.whereType<ASource>(),
    ];

    final repoMatch = _pickHighestVersionRepoMatch(
      allAvailable,
      pkgName: aSource.pkgName,
      id: aSource.id,
      name: aSource.name,
      managerId: aSource.managerId,
      requireApkUrl: true,
    );

    if (repoMatch != null) {
      final currentTargetVersion =
          aSource.hasUpdate == true ? aSource.versionLast : aSource.version;
      if ((aSource.apkUrl?.isEmpty ?? true) ||
          compareVersions(repoMatch.version ?? '0', currentTargetVersion ?? '0') >= 0) {
        aSource.apkName = repoMatch.apkName;
        aSource.iconUrl = repoMatch.iconUrl ?? aSource.iconUrl;
        aSource.repo = repoMatch.repo;
        aSource.itemType ??= repoMatch.itemType;
        aSource.pkgName ??= repoMatch.pkgName;
      }
    }

    if (aSource.apkUrl == null || aSource.apkUrl!.isEmpty) {
      return Future.error('Source APK URL is required for installation.');
    }

    try {
      final packageName =
          aSource.apkUrl!.split('/').last.replaceAll('.apk', '');

      final res = await _client.get(
        Uri.parse(aSource.apkUrl!),
        headers: Extension.repoNoCacheHeaders,
      );

      if (res.statusCode != 200) {
        throw Exception('Failed to download APK: HTTP ${res.statusCode}');
      }

      final defaultTempDir = await getTemporaryDirectory();
      final apkFileName = '$packageName.apk';

      String? targetDir = customPath;
      if (targetDir == null || targetDir.isEmpty) {
        if (aSource.itemType == ItemType.anime) {
          targetDir =
              getVal<String>('custom_anime_apk_path', defaultValue: '') ?? '';
        } else if (aSource.itemType == ItemType.manga) {
          targetDir =
              getVal<String>('custom_manga_apk_path', defaultValue: '') ?? '';
        }
      }

      File apkFile;
      bool isCustomPath = false;

      if (targetDir != null && targetDir.isNotEmpty) {
        try {
          final dir = Directory(targetDir);
          if (!await dir.exists()) {
            await dir.create(recursive: true);
          }
          apkFile = File(path.join(dir.path, apkFileName));
          await apkFile.writeAsBytes(res.bodyBytes);
          isCustomPath = true;
          Logger.log('Saved APK to custom storage path: ${apkFile.path}');
        } catch (e) {
          Logger.log(
              'Permission issue or write failure at custom path "$targetDir": $e. Falling back to default temporary directory.');
          apkFile = File(path.join(defaultTempDir.path, apkFileName));
          await apkFile.writeAsBytes(res.bodyBytes);
        }
      } else {
        apkFile = File(path.join(defaultTempDir.path, apkFileName));
        await apkFile.writeAsBytes(res.bodyBytes);
      }

      final useInternalSetting = aSource.itemType == ItemType.anime
          ? (getVal<bool>('use_internal_anime_extension_loading',
                  defaultValue: false) ??
              false)
          : (getVal<bool>('use_internal_manga_extension_loading',
                  defaultValue: false) ??
              false);

      final allInstalled = [
        ...getInstalledRx(ItemType.anime).value.whereType<ASource>(),
        ...getInstalledRx(ItemType.manga).value.whereType<ASource>(),
      ];
      final currentlyInstalled = allInstalled.firstWhereOrNull((s) =>
          (s.pkgName != null &&
              aSource.pkgName != null &&
              s.pkgName == aSource.pkgName) ||
          s.id == aSource.id ||
          s.name == aSource.name);

      bool isSystemInstalled = false;
      if (aSource.pkgName != null && aSource.pkgName!.isNotEmpty) {
        try {
          isSystemInstalled = await DeviceApps.isAppInstalled(aSource.pkgName!);
        } catch (_) {}
      }

      final bool shouldInstallInternal;
      if (isSystemInstalled) {
        shouldInstallInternal = false;
      } else if (currentlyInstalled != null &&
          currentlyInstalled.isPrivate != null) {
        shouldInstallInternal = currentlyInstalled.isPrivate!;
      } else if (aSource.isPrivate != null) {
        shouldInstallInternal = aSource.isPrivate!;
      } else {
        shouldInstallInternal = useInternalSetting;
      }

      if (shouldInstallInternal) {
        final success = await installSourceInternal(source, apkFile.path);
        if (!success) {
          throw Exception('Internal installation failed for ${aSource.name}');
        }
      } else {
        final result = await InstallPlugin.installApk(
          apkFile.path,
          appId: packageName,
        );

        if (result['isSuccess'] != true) {
          throw Exception(
            'Installation failed: ${result['errorMessage'] ?? 'Unknown error'}',
          );
        }
      }

      if (!isCustomPath) {
        if (await apkFile.exists()) {
          await apkFile.delete();
        }
      }

      final avail = getAvailableRx(aSource.itemType!);
      avail.value = avail.value.where((e) => e.id != aSource.id).toList();
      saveCachedSources(aSource.itemType!, avail.value);

      switch (aSource.itemType) {
        case ItemType.anime:
          await fetchInstalledAnimeExtensions();
          break;
        case ItemType.manga:
          await fetchInstalledMangaExtensions();
          break;
        case ItemType.novel:
          break;
        default:
          throw Exception('Unsupported item type: ${source.itemType}');
      }

      Logger.log('Successfully installed package: $packageName');
    } catch (e) {
      Logger.log('Error installing source: $e');
      rethrow;
    }
  }

  Future<bool> installSourceInternal(Source source, String apkPath) async {
    final s = source as ASource;
    try {
      final success =
          await platform.invokeMethod<bool>('installSourceInternal', {
        'apkPath': apkPath,
        'isAnime': s.itemType == ItemType.anime,
      });
      return success ?? false;
    } catch (e) {
      Logger.log('Error in installSourceInternal: $e');
      return false;
    }
  }

  @override
  Future<void> uninstallSource(Source source) async {
    final s = source as ASource;
    final packageName = s.pkgName;
    if (packageName == null || packageName.isEmpty) {
      throw Exception('Source ID is required for uninstallation.');
    }
    final type = source.itemType ??
        (packageName.contains('animeextension')
            ? ItemType.anime
            : ItemType.manga);

    try {
      try {
        await platform.invokeMethod<bool>('uninstallSourceInternal', {
          'packageName': packageName,
          'isAnime': type == ItemType.anime,
        });
      } catch (_) {}

      final isSystemInstalled = await DeviceApps.isAppInstalled(packageName);
      if (isSystemInstalled) {
        final success = await DeviceApps.uninstallApp(packageName);
        if (!success) {
          throw Exception(
              'Failed to initiate uninstallation for: $packageName');
        }

        const timeout = Duration(seconds: 10);
        final start = DateTime.now();

        while (DateTime.now().difference(start) < timeout) {
          final stillInstalled = await DeviceApps.isAppInstalled(packageName);
          if (!stillInstalled) break;
          await Future.delayed(const Duration(milliseconds: 500));
        }

        final finalCheck = await DeviceApps.isAppInstalled(packageName);
        if (finalCheck) {
          throw Exception('Uninstallation timed out or was cancelled by user.');
        }
      }

      getInstalledRx(type).value = getInstalledRx(type)
          .value
          .where((e) =>
              e.id != s.id && (e is ASource ? e.pkgName : null) != packageName)
          .toList();

      switch (type) {
        case ItemType.anime:
          await fetchInstalledAnimeExtensions();
          break;
        case ItemType.manga:
          await fetchInstalledMangaExtensions();
          break;
        default:
          break;
      }

      Logger.log('Successfully uninstalled package: $packageName');
    } catch (e) {
      Logger.log('Error uninstalling $packageName: $e');
      rethrow;
    }
  }

  @override
  Future<void> updateSource(Source source) async {
    await installSource(source);
  }

  @override
  Future<void> cancelRequest(String token) async {
    await AnymeXRuntimeBridge.cancelRequest(token);
  }

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {
    try {
      final uri = Uri.tryParse(repoUrl);
      if (uri == null || !uri.hasScheme) {
        throw Exception("Invalid repo URL");
      }

      final repos = _loadRepos(type);
      if (repos.any((r) => r.url == repoUrl)) return;

      final res = await _client.get(uri, headers: Extension.repoNoCacheHeaders);
      if (res.statusCode != 200) {
        throw Exception("Failed to fetch repo");
      }

      final repo = Repo(
        url: repoUrl,
        iconUrl: Extension.resolveRepoIconUrl(repoUrl),
        managerId: id,
      );
      final updatedRepos = List<Repo>.from(repos)..add(repo);
      _saveRepos(updatedRepos, type);

      final parsed = await compute(
        _parseExtensions,
        (res.bodyBytes, repoUrl, type, id),
      );

      String dedupeKey(Source s) {
        final normRepo =
            (s.repo ?? '').trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');
        if (s is ASource && (s.pkgName?.isNotEmpty ?? false)) {
          return 'pkg:${s.pkgName}|repo:$normRepo';
        }
        return 'id:${s.id ?? s.name ?? ''}|repo:$normRepo';
      }

      final rawRx = getRawAvailableRx(type);
      final mergedRaw = <String, Source>{
        for (final s in rawRx.value) dedupeKey(s): s,
        for (final s in parsed) dedupeKey(s): s,
      }.values.toList(growable: false);
      rawRx.value = List.unmodifiable(mergedRaw);
      saveCachedSources(type, mergedRaw, raw: true);

      _detectUpdates(mergedRaw.whereType<ASource>().toList(), type);

      final installedIds = getInstalledRx(type).value.map((e) => e.id).toSet();
      final available = mergedRaw
          .where((s) => !installedIds.contains(s.id))
          .toList(growable: false);

      getAvailableRx(type).value = List.unmodifiable(available);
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
      final newKey = '$id${type.name}Repos';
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
    final key = '$id${type.name}Repos';
    setVal(
      key,
      repos.toSet().map((e) => jsonEncode(e.toJson())).toList(growable: false),
    );
  }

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
