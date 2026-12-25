import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';

import '../Models/Source.dart';
import '../Services/Aniyomi/Models/Source.dart';
import '../Settings/KvStore.dart';
import 'SourceMethods.dart';

abstract class Extension {
  String get id;
  String get name;
  String get icon;

  bool get supportsAnime => true;
  bool get supportsManga => true;
  bool get supportsNovel => true;

  bool get requiresPlugin => false;

  SourceMethods createSourceMethods(Source source);

  final Map<ItemType, Rx<List<Source>>> _installed = {
    ItemType.anime: Rx<List<Source>>([]),
    ItemType.manga: Rx<List<Source>>([]),
    ItemType.novel: Rx<List<Source>>([]),
  };

  final Map<ItemType, Rx<List<Source>>> _available = {
    ItemType.anime: Rx<List<Source>>([]),
    ItemType.manga: Rx<List<Source>>([]),
    ItemType.novel: Rx<List<Source>>([]),
  };
  final Map<ItemType, Rx<List<Source>>> _availableRaw = {
    ItemType.anime: Rx<List<Source>>([]),
    ItemType.manga: Rx<List<Source>>([]),
    ItemType.novel: Rx<List<Source>>([]),
  };
  final Map<ItemType, Rx<List<Repo>>> _repos = {
    ItemType.anime: Rx<List<Repo>>([]),
    ItemType.manga: Rx<List<Repo>>([]),
    ItemType.novel: Rx<List<Repo>>([]),
  };

  String _cacheKey(ItemType type, {bool raw = false}) =>
      'ext_cache_${id}_${type.name}${raw ? '_raw' : ''}';

  String _installedCacheKey(ItemType type) =>
      'ext_installed_cache_${id}_${type.name}';

  String _repoFetchTsKey(ItemType type) =>
      'ext_repo_fetch_ts_${id}_${type.name}';

  static const Duration defaultRepoRefreshCooldown = Duration(minutes: 15);

  static const Map<String, String> repoNoCacheHeaders = {
    'Cache-Control': 'no-cache, no-store, must-revalidate',
    'Pragma': 'no-cache',
  };

  bool get shouldFetchInstalledOnInit => true;

  void saveCachedSources(ItemType type, List<Source> sources, {bool raw = false}) {
    try {
      final key = _cacheKey(type, raw: raw);
      final jsonList = sources.map((s) => s.toJson()).toList();
      setVal(key, jsonEncode(jsonList));
    } catch (e) {
      debugPrint('Failed to cache sources for $id ($type): $e');
    }
  }

  void saveCachedInstalled(ItemType type, List<Source> sources) {
    try {
      final key = _installedCacheKey(type);
      final jsonList = sources.map((s) => s.toJson()).toList();
      setVal(key, jsonEncode(jsonList));
    } catch (e) {
      debugPrint('Failed to cache installed sources for $id ($type): $e');
    }
  }

  List<Source> loadCachedSources(ItemType type, {bool raw = false}) {
    try {
      final rawStr = getVal<String>(_cacheKey(type, raw: raw));
      if (rawStr == null || rawStr.isEmpty) return [];
      final decoded = jsonDecode(rawStr);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => parseSourceJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      debugPrint('Failed to load cached sources for $id ($type): $e');
      return [];
    }
  }

  Future<List<Source>> _loadSourcesFromKeyAsync(String key) async {
    try {
      final rawStr = getVal<String>(key);
      if (rawStr == null || rawStr.isEmpty) return [];
      final decoded = jsonDecode(rawStr);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => parseSourceJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      debugPrint('Failed to load cached sources for $id ($key): $e');
      return [];
    }
  }

  Future<List<Source>> loadCachedSourcesAsync(ItemType type, {bool raw = false}) =>
      _loadSourcesFromKeyAsync(_cacheKey(type, raw: raw));

  Future<List<Source>> loadCachedInstalledAsync(ItemType type) =>
      _loadSourcesFromKeyAsync(_installedCacheKey(type));

  Source parseSourceJson(Map<String, dynamic> json) => Source.fromJson(json);

  bool supportsType(ItemType type) {
    switch (type) {
      case ItemType.anime:
        return supportsAnime;
      case ItemType.manga:
        return supportsManga;
      case ItemType.novel:
        return supportsNovel;
    }
  }

  static String? resolveRepoIconUrl(String repoUrl, {String? explicitIconUrl}) {
    if (explicitIconUrl != null && explicitIconUrl.trim().isNotEmpty) {
      return explicitIconUrl.trim();
    }
    final uri = Uri.tryParse(repoUrl.trim());
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    String? owner;
    if ((host == 'raw.githubusercontent.com' || host == 'github.com') &&
        segments.isNotEmpty) {
      owner = segments.first;
    } else if (host.endsWith('jsdelivr.net') &&
        segments.length >= 2 &&
        segments.first == 'gh') {
      owner = segments[1];
    } else if (host.endsWith('.github.io')) {
      owner = host.split('.').first;
    }
    if (owner == null || owner.isEmpty) return null;
    return 'https://github.com/$owner.png';
  }

  static bool isMatchingRepoUrl(String? sourceRepo, String targetRepoUrl) {
    if (sourceRepo == null || sourceRepo.trim().isEmpty) return false;

    String clean(String u) {
      var s = u.trim().toLowerCase();
      s = s.replaceAll(RegExp(r'^https?://'), '');
      s = s.replaceAll(RegExp(r'/(index\.min\.json|index\.json|index\.pb\.gz|index\.pb|manifest\.json|plugin\.jar|plugins\.json)$'), '');
      s = s.replaceAll(RegExp(r'/+$'), '');
      return s;
    }

    final cSource = clean(sourceRepo);
    final cTarget = clean(targetRepoUrl);

    if (cSource == cTarget) return true;
    if (cSource.startsWith('$cTarget/') || cTarget.startsWith('$cSource/')) return true;
    return false;
  }

  void purgeRepoFromAvailable(String repoUrl, ItemType type) {
    final avail = getAvailableRx(type);
    avail.value = avail.value.where((s) => !isMatchingRepoUrl(s.repo ?? s.baseUrl, repoUrl)).toList();
    saveCachedSources(type, avail.value);

    final raw = getRawAvailableRx(type);
    raw.value = raw.value.where((s) => !isMatchingRepoUrl(s.repo ?? s.baseUrl, repoUrl)).toList();
    saveCachedSources(type, raw.value, raw: true);
  }

  void loadCachedAvailable() {
    for (final type in ItemType.values) {
      if (!supportsType(type)) continue;

      final cached = loadCachedSources(type);
      if (cached.isNotEmpty) {
        getAvailableRx(type).value = cached;
      }
      final cachedRaw = loadCachedSources(type, raw: true);
      if (cachedRaw.isNotEmpty) {
        getRawAvailableRx(type).value = cachedRaw;
      }
    }
  }

  Future<void> loadCachedAvailableAsync() async {
    for (final type in ItemType.values) {
      if (!supportsType(type)) continue;
      final cached = await loadCachedSourcesAsync(type);
      if (cached.isNotEmpty) {
        getAvailableRx(type).value = cached;
      }
      final cachedRaw = await loadCachedSourcesAsync(type, raw: true);
      if (cachedRaw.isNotEmpty) {
        getRawAvailableRx(type).value = cachedRaw;
      }
    }
  }

  Future<void> loadAllCachedInstalledAsync() async {
    for (final type in ItemType.values) {
      if (!supportsType(type)) continue;
      if (getInstalledRx(type).value.isNotEmpty) continue;
      final cached = await loadCachedInstalledAsync(type);
      if (cached.isNotEmpty) {
        getInstalledRx(type).value = cached;
      }
    }
  }

  static bool cachedNeedsBaseUrlRefresh(List<Source> cached) =>
      cached.isNotEmpty &&
      cached.every((s) => (s.baseUrl ?? '').trim().isEmpty);

  bool shouldRefreshCachedAvailable(ItemType type, List<Source> cached) =>
      false;

  bool isRepoStale(ItemType type) => _shouldFetchRepoOnInit(type);

  bool _shouldFetchRepoOnInit(ItemType type) {
    final cached = getAvailableRx(type).value;
    if (cached.isEmpty) {
      final rawStr = getVal<String>(_cacheKey(type));
      if (rawStr == null || rawStr.isEmpty) return true;
    } else if (shouldRefreshCachedAvailable(type, cached)) {
      return true;
    }
    final lastMs = getVal<int>(_repoFetchTsKey(type)) ?? 0;
    if (lastMs <= 0) return true;
    return DateTime.now().millisecondsSinceEpoch - lastMs >
        defaultRepoRefreshCooldown.inMilliseconds;
  }

  void markRepoFetched(ItemType type) {
    setVal(_repoFetchTsKey(type), DateTime.now().millisecondsSinceEpoch);
  }

  Future<void> _fetchTypeWithCooldown(
    ItemType type,
    Future<void> Function() fetcher,
  ) async {
    if (!_shouldFetchRepoOnInit(type)) return;
    await fetcher();
    markRepoFetched(type);
  }

  @mustCallSuper
  Future<void> initialize() async {
    try {
      await loadAllCachedInstalledAsync();
      await loadCachedAvailableAsync();

      if (supportsAnime) {
        if (shouldFetchInstalledOnInit) {
          await fetchInstalledAnimeExtensions();
        }
        unawaited(_fetchTypeWithCooldown(ItemType.anime, fetchAnimeExtensions));
      }

      if (supportsManga) {
        if (shouldFetchInstalledOnInit) {
          await fetchInstalledMangaExtensions();
        }
        unawaited(_fetchTypeWithCooldown(ItemType.manga, fetchMangaExtensions));
      }

      if (supportsNovel) {
        if (shouldFetchInstalledOnInit) {
          await fetchInstalledNovelExtensions();
        }
        unawaited(_fetchTypeWithCooldown(ItemType.novel, fetchNovelExtensions));
      }
    } catch (e, s) {
      debugPrint('Error initializing extension $id: $e\n$s');
    }
  }

  Future<void> addRepo(String repoUrl, ItemType type);

  Future<void> removeRepo(String repoUrl, ItemType type);

  Future<void> installSource(Source source);

  Future<void> uninstallSource(Source source);

  Future<void> updateSource(Source source);

  Future<void> cancelRequest(String token) async {}

  Future<void> fetchAnimeExtensions();

  Future<void> fetchMangaExtensions();

  Future<void> fetchNovelExtensions();

  Future<void> fetchInstalledAnimeExtensions();

  Future<void> fetchInstalledMangaExtensions();

  Future<void> fetchInstalledNovelExtensions();

  Set<String> get schemes => {};

  void handleSchemes(Uri uri) {}

  Rx<List<Source>> getInstalledRx(ItemType type) => _installed[type]!;

  Rx<List<Source>> getAvailableRx(ItemType type) => _available[type]!;
  Rx<List<Source>> getRawAvailableRx(ItemType type) => _availableRaw[type]!;

  Rx<List<Repo>> getReposRx(ItemType type) => _repos[type]!;

  Future<void> setInstalled(ItemType type, List<Source> sources) async {
    getInstalledRx(type).value = sources;
  }

  /// Updates an installed source's live [baseUrl] in-place (for example after
  /// saving a Custom Base URL preference or when a KeiSource dynamically
  /// resolves a rotated domain) and persists the installed snapshot.
  ///
  /// When [forceNotify] is true, any matched installed entry still re-emits
  /// [getInstalledRx] and persists the snapshot even if the caller already
  /// mutated the shared [Source] object's `baseUrl` in-place.
  bool updateInstalledSourceBaseUrl(
    String sourceId,
    ItemType type,
    String newBaseUrl, {
    bool forceNotify = false,
  }) {
    final trimmedId = sourceId.trim();
    final trimmedUrl = newBaseUrl.trim();
    if (trimmedId.isEmpty || trimmedUrl.isEmpty) return false;

    final rx = getInstalledRx(type);
    final list = rx.value;
    bool matched = false;
    bool valueChanged = false;
    for (final s in list) {
      if ((s.id?.trim() ?? '') == trimmedId) {
        matched = true;
        if ((s.baseUrl?.trim() ?? '') != trimmedUrl) {
          s.baseUrl = trimmedUrl;
          valueChanged = true;
        }
      }
      if (s is ASource && s.langs != null) {
        for (final sub in s.langs!) {
          if ((sub.id?.trim() ?? '') == trimmedId) {
            matched = true;
            if ((sub.baseUrl?.trim() ?? '') != trimmedUrl) {
              sub.baseUrl = trimmedUrl;
              valueChanged = true;
            }
          }
        }
      }
    }
    if (valueChanged || (forceNotify && matched)) {
      rx.value = List<Source>.unmodifiable(list);
      saveCachedInstalled(type, rx.value);
      return true;
    }
    return false;
  }

  int compareVersions(String v1, String v2) {
    final clean1 = v1.toLowerCase().replaceAll(RegExp(r'[^0-9.]'), '');
    final clean2 = v2.toLowerCase().replaceAll(RegExp(r'[^0-9.]'), '');
    if (clean1.isEmpty && clean2.isEmpty) return 0;
    if (clean1.isEmpty) return -1;
    if (clean2.isEmpty) return 1;

    final a = clean1.split('.').map(int.tryParse).toList();
    final b = clean2.split('.').map(int.tryParse).toList();

    for (int i = 0; i < a.length || i < b.length; i++) {
      final n1 = i < a.length ? a[i] ?? 0 : 0;
      final n2 = i < b.length ? b[i] ?? 0 : 0;

      if (n1 != n2) return n1.compareTo(n2);
    }

    return 0;
  }

  Map<String, ExtensionSetting>? get settings => null;
}

class ExtensionSetting {
  final String label;
  final String description;
  final dynamic value;
  final List<dynamic>? options;
  final String type; 
  final void Function(dynamic newValue) onChanged;

  ExtensionSetting({
    required this.label,
    required this.description,
    required this.value,
    this.options,
    required this.type,
    required this.onChanged,
  });
}


class Repo {
  final String url;

  final String? name;
  final String? iconUrl;
  final String? extensions;
  final String? managerId;

  Repo({
    required this.url,
    this.name,
    this.iconUrl,
    this.extensions,
    this.managerId,
  });

  factory Repo.fromJson(Map<String, dynamic> json) {
    final rawExtensions = json['extensions'];
    final url = (json['url'] ?? '').toString();
    return Repo(
      url: url,
      name: json['name']?.toString(),
      iconUrl: Extension.resolveRepoIconUrl(
        url,
        explicitIconUrl: json['iconUrl']?.toString(),
      ),
      extensions: rawExtensions is List
          ? rawExtensions.map((e) => e.toString()).join(',')
          : rawExtensions?.toString(),
      managerId: json['managerId']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'name': name,
        'iconUrl': iconUrl,
        'extensions': extensions,
        'managerId': managerId,
      };
}
