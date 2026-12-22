import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';

enum CuratedSourceId {
  everythingMoeMangaRaws,
  everythingMoeManhwaRaws,
  fmhyMangaStars,
  fmhyNonEnglishManga,
  fmhyNonEnglishJapaneseReading,
  clarasGuideRawMangaz,
  wotakuManga,
  justIndexManga;

  String get id => switch (this) {
        CuratedSourceId.everythingMoeMangaRaws => 'everythingmoe_manga_raws',
        CuratedSourceId.everythingMoeManhwaRaws => 'everythingmoe_manhwa_raws',
        CuratedSourceId.fmhyMangaStars => 'fmhy_manga_stars',
        CuratedSourceId.fmhyNonEnglishManga => 'fmhy_non_english_manga',
        CuratedSourceId.fmhyNonEnglishJapaneseReading =>
          'fmhy_non_english_japanese_reading',
        CuratedSourceId.clarasGuideRawMangaz => 'claras_guide_rawmangaz',
        CuratedSourceId.wotakuManga => 'wotaku_manga',
        CuratedSourceId.justIndexManga => 'justindex_manga',
      };

  String get label => switch (this) {
        CuratedSourceId.everythingMoeMangaRaws => 'EverythingMoe Manga (Raws)',
        CuratedSourceId.everythingMoeManhwaRaws => 'EverythingMoe Manhwa (Raws)',
        CuratedSourceId.fmhyMangaStars => 'FMHY Manga (★ Stars)',
        CuratedSourceId.fmhyNonEnglishManga => 'FMHY Non-English (Chinese Manga)',
        CuratedSourceId.fmhyNonEnglishJapaneseReading =>
          'FMHY Non-English (JP Reading / 読書)',
        CuratedSourceId.clarasGuideRawMangaz => "Clara's Guide (Raw Manga)",
        CuratedSourceId.wotakuManga => 'Wotaku Wiki (Manga)',
        CuratedSourceId.justIndexManga => 'JustIndex (Manga)',
      };

  String get shortLabel => switch (this) {
        CuratedSourceId.everythingMoeMangaRaws => 'EM Manga Raws',
        CuratedSourceId.everythingMoeManhwaRaws => 'EM Manhwa Raws',
        CuratedSourceId.fmhyMangaStars => 'FMHY ★ Manga',
        CuratedSourceId.fmhyNonEnglishManga => 'FMHY ZH Manga',
        CuratedSourceId.fmhyNonEnglishJapaneseReading => 'FMHY JP 読書',
        CuratedSourceId.clarasGuideRawMangaz => "Clara's Raws",
        CuratedSourceId.wotakuManga => 'Wotaku Manga',
        CuratedSourceId.justIndexManga => 'JustIndex',
      };

  String get sourceUrl => switch (this) {
        CuratedSourceId.everythingMoeMangaRaws =>
          'https://everythingmoe.com/section/manga?filter=Raws',
        CuratedSourceId.everythingMoeManhwaRaws =>
          'https://everythingmoe.com/section/manhwa?filter=Raws',
        CuratedSourceId.fmhyMangaStars =>
          'https://fmhy.pages.dev/reading#manga',
        CuratedSourceId.fmhyNonEnglishManga =>
          'https://fmhy.pages.dev/non-english#manga',
        CuratedSourceId.fmhyNonEnglishJapaneseReading =>
          'https://fmhy.pages.dev/non-english#reading-%E8%AA%AD%E6%9B%B8',
        CuratedSourceId.clarasGuideRawMangaz =>
          'https://clarasguide.valeena.workers.dev/Guides/rawmangaz/',
        CuratedSourceId.wotakuManga =>
          'https://wotaku.wiki/websites#manga',
        CuratedSourceId.justIndexManga =>
          'https://justindex.cc/section/manga',
      };

  static CuratedSourceId? fromId(String? raw) {
    for (final value in CuratedSourceId.values) {
      if (value.id == raw) return value;
    }
    return null;
  }
}

class CuratedMirrorLink {
  const CuratedMirrorLink({
    required this.label,
    required this.url,
    this.retired = false,
    this.isCommunity = false,
  });

  final String label;
  final String url;
  final bool retired;
  final bool isCommunity;

  Map<String, dynamic> toJson() => {
        'label': label,
        'url': url,
        'retired': retired,
        'isCommunity': isCommunity,
      };

  factory CuratedMirrorLink.fromJson(Map<String, dynamic> json) {
    return CuratedMirrorLink(
      label: json['label']?.toString() ?? '',
      url: json['url']?.toString() ?? '',
      retired: json['retired'] == true,
      isCommunity: json['isCommunity'] == true,
    );
  }
}

class CuratedSiteEntry {
  const CuratedSiteEntry({
    required this.id,
    required this.sourceId,
    required this.slug,
    required this.name,
    required this.primaryUrl,
    this.iconUrl,
    this.rank,
    this.isNew = false,
    this.isStarred = false,
    this.note,
    this.positives = const [],
    this.negatives = const [],
    this.mirrors = const [],
  });

  final String id;
  final CuratedSourceId sourceId;
  final String slug;
  final String name;
  final String primaryUrl;
  final String? iconUrl;
  final int? rank;
  final bool isNew;
  final bool isStarred;
  final String? note;
  final List<String> positives;
  final List<String> negatives;
  final List<CuratedMirrorLink> mirrors;

  List<CuratedMirrorLink> get activeMirrors =>
      mirrors.where((m) => !m.retired && !m.isCommunity).toList(growable: false);

  List<CuratedMirrorLink> get retiredMirrors =>
      mirrors.where((m) => m.retired && !m.isCommunity).toList(growable: false);

  List<CuratedMirrorLink> get communityLinks =>
      mirrors.where((m) => m.isCommunity).toList(growable: false);

  List<String> get allSiteUrls => [
        primaryUrl,
        ...activeMirrors.map((m) => m.url),
        ...retiredMirrors.map((m) => m.url),
      ];

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId.id,
        'slug': slug,
        'name': name,
        'primaryUrl': primaryUrl,
        'iconUrl': iconUrl,
        'rank': rank,
        'isNew': isNew,
        'isStarred': isStarred,
        'note': note,
        'positives': positives,
        'negatives': negatives,
        'mirrors': mirrors.map((m) => m.toJson()).toList(),
      };

  factory CuratedSiteEntry.fromJson(Map<String, dynamic> json) {
    return CuratedSiteEntry(
      id: json['id']?.toString() ?? '',
      sourceId: CuratedSourceId.fromId(json['sourceId']?.toString()) ??
          CuratedSourceId.everythingMoeMangaRaws,
      slug: json['slug']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      primaryUrl: json['primaryUrl']?.toString() ?? '',
      iconUrl: json['iconUrl']?.toString(),
      rank: json['rank'] is int
          ? json['rank'] as int
          : int.tryParse(json['rank']?.toString() ?? ''),
      isNew: json['isNew'] == true,
      isStarred: json['isStarred'] == true,
      note: json['note']?.toString(),
      positives: (json['positives'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
      negatives: (json['negatives'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
      mirrors: (json['mirrors'] as List?)
              ?.whereType<Map>()
              .map((m) => CuratedMirrorLink.fromJson(Map<String, dynamic>.from(m)))
              .toList(growable: false) ??
          const [],
    );
  }
}

class MatchedExtensionRecord {
  const MatchedExtensionRecord({
    required this.stableKey,
    required this.name,
    required this.lang,
    required this.isInstalled,
    required this.hasUpdate,
    required this.isRemovedFromRepo,
    required this.matchedVia,
    this.pkgName,
    this.sourceId,
    this.baseUrl,
    this.iconUrl,
    this.repoUrl,
    this.installedVersion,
    this.latestVersion,
    this.matchedUrl,
    this.domainDrifted = false,
    this.curatedSiteName,
    this.curatedSourceId,
    this.installedSource,
    this.availableSource,
  });

  final String stableKey;
  final String? pkgName;
  final String? sourceId;
  final String name;
  final String lang;
  final String? baseUrl;
  final String? iconUrl;
  final String? repoUrl;
  final String? installedVersion;
  final String? latestVersion;
  final bool isInstalled;
  final bool hasUpdate;
  final bool isRemovedFromRepo;
  final String matchedVia;
  final String? matchedUrl;
  final bool domainDrifted;
  final String? curatedSiteName;
  final CuratedSourceId? curatedSourceId;
  final Source? installedSource;
  final Source? availableSource;

  String get displayVersion {
    if (isInstalled && installedVersion != null && installedVersion!.isNotEmpty) {
      if (hasUpdate && latestVersion != null && latestVersion!.isNotEmpty) {
        return 'v$installedVersion → v$latestVersion';
      }
      return 'v$installedVersion';
    }
    if (latestVersion != null && latestVersion!.isNotEmpty) {
      return 'v$latestVersion';
    }
    return 'Unknown';
  }
}

class CuratedSiteCheckResult {
  const CuratedSiteCheckResult({
    required this.entry,
    required this.matches,
    this.isNewlyAddedToList = false,
    this.addedMirrors = const [],
    this.removedMirrors = const [],
    this.primaryUrlChangedFrom,
  });

  final CuratedSiteEntry entry;
  final List<MatchedExtensionRecord> matches;
  final bool isNewlyAddedToList;
  final List<String> addedMirrors;
  final List<String> removedMirrors;
  final String? primaryUrlChangedFrom;

  bool get hasAnyExtension => matches.isNotEmpty;
  bool get hasInstalled => matches.any((m) => m.isInstalled);
  bool get hasUpdate => matches.any((m) => m.isInstalled && m.hasUpdate);
  bool get hasInstallableMissing =>
      matches.any((m) => !m.isInstalled && m.availableSource != null);
  bool get isFullyInstalled =>
      matches.isNotEmpty && matches.every((m) => m.isInstalled);
  bool get hasMirrorChanges =>
      addedMirrors.isNotEmpty ||
      removedMirrors.isNotEmpty ||
      primaryUrlChangedFrom != null;
}

enum RemovedReason {
  droppedFromCuratedList,
  removedFromRepo,
  droppedAndRemovedFromRepo;

  String get label => switch (this) {
        RemovedReason.droppedFromCuratedList => 'Removed from curated list',
        RemovedReason.removedFromRepo => 'Removed from extension repos',
        RemovedReason.droppedAndRemovedFromRepo =>
          'Removed from curated list & repos',
      };
}

class RemovedExtensionRecord {
  const RemovedExtensionRecord({
    required this.reason,
    required this.title,
    this.siteId,
    this.sourceId,
    this.primaryUrl,
    this.lastSeenAt,
    this.mirrors = const [],
    this.extension,
  });

  final RemovedReason reason;
  final String title;
  final String? siteId;
  final CuratedSourceId? sourceId;
  final String? primaryUrl;
  final DateTime? lastSeenAt;
  final List<CuratedMirrorLink> mirrors;
  final MatchedExtensionRecord? extension;
}

class UnlistedExtensionRecord {
  const UnlistedExtensionRecord({
    required this.extension,
  });

  final MatchedExtensionRecord extension;
}

class ExtensionCheckerReport {
  const ExtensionCheckerReport({
    required this.checkedAt,
    required this.sourceErrors,
    required this.curatedResults,
    required this.updates,
    required this.missingInstallable,
    required this.removed,
    required this.mirrorResults,
    required this.unlisted,
    required this.totalCuratedSites,
    required this.totalMirrors,
    required this.installedCuratedCount,
    required this.newSinceLastSnapshotCount,
  });

  final DateTime checkedAt;
  final Map<CuratedSourceId, String> sourceErrors;
  final List<CuratedSiteCheckResult> curatedResults;
  final List<MatchedExtensionRecord> updates;
  final List<CuratedSiteCheckResult> missingInstallable;
  final List<RemovedExtensionRecord> removed;
  final List<CuratedSiteCheckResult> mirrorResults;
  final List<UnlistedExtensionRecord> unlisted;
  final int totalCuratedSites;
  final int totalMirrors;
  final int installedCuratedCount;
  final int newSinceLastSnapshotCount;

  int get missingExtensionCount {
    final seen = <String>{};
    for (final site in missingInstallable) {
      for (final match in site.matches) {
        if (!match.isInstalled && match.availableSource != null) {
          seen.add(match.stableKey);
        }
      }
    }
    return seen.length;
  }
}

class SnapshotSiteRecord {
  const SnapshotSiteRecord({
    required this.id,
    required this.sourceId,
    required this.name,
    required this.primaryUrl,
    required this.activeMirrors,
    required this.retiredMirrors,
    required this.matchedExtKeys,
  });

  final String id;
  final CuratedSourceId sourceId;
  final String name;
  final String primaryUrl;
  final List<String> activeMirrors;
  final List<String> retiredMirrors;
  final List<String> matchedExtKeys;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId.id,
        'name': name,
        'primaryUrl': primaryUrl,
        'activeMirrors': activeMirrors,
        'retiredMirrors': retiredMirrors,
        'matchedExtKeys': matchedExtKeys,
      };

  factory SnapshotSiteRecord.fromJson(Map<String, dynamic> json) {
    return SnapshotSiteRecord(
      id: json['id']?.toString() ?? '',
      sourceId: CuratedSourceId.fromId(json['sourceId']?.toString()) ??
          CuratedSourceId.everythingMoeMangaRaws,
      name: json['name']?.toString() ?? '',
      primaryUrl: json['primaryUrl']?.toString() ?? '',
      activeMirrors: (json['activeMirrors'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
      retiredMirrors: (json['retiredMirrors'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
      matchedExtKeys: (json['matchedExtKeys'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
    );
  }
}

class SnapshotExtensionRecord {
  const SnapshotExtensionRecord({
    required this.key,
    required this.name,
    required this.lang,
    required this.version,
    this.pkgName,
    this.latestVersion,
    this.baseUrl,
    this.repoUrl,
    this.inCuratedList = false,
  });

  final String key;
  final String? pkgName;
  final String name;
  final String lang;
  final String version;
  final String? latestVersion;
  final String? baseUrl;
  final String? repoUrl;
  final bool inCuratedList;

  Map<String, dynamic> toJson() => {
        'key': key,
        'pkgName': pkgName,
        'name': name,
        'lang': lang,
        'version': version,
        'latestVersion': latestVersion,
        'baseUrl': baseUrl,
        'repoUrl': repoUrl,
        'inCuratedList': inCuratedList,
      };

  factory SnapshotExtensionRecord.fromJson(Map<String, dynamic> json) {
    return SnapshotExtensionRecord(
      key: json['key']?.toString() ?? '',
      pkgName: json['pkgName']?.toString(),
      name: json['name']?.toString() ?? '',
      lang: json['lang']?.toString() ?? '',
      version: json['version']?.toString() ?? '',
      latestVersion: json['latestVersion']?.toString(),
      baseUrl: json['baseUrl']?.toString(),
      repoUrl: json['repoUrl']?.toString(),
      inCuratedList: json['inCuratedList'] == true,
    );
  }
}

class HistoryChangeItem {
  const HistoryChangeItem({
    required this.kind,
    required this.title,
    required this.detail,
    this.url,
    this.sourceId,
  });

  final String kind;
  final String title;
  final String detail;
  final String? url;
  final String? sourceId;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'title': title,
        'detail': detail,
        if (url != null) 'url': url,
        if (sourceId != null) 'sourceId': sourceId,
      };

  factory HistoryChangeItem.fromJson(Map<String, dynamic> json) {
    return HistoryChangeItem(
      kind: json['kind']?.toString() ?? 'info',
      title: json['title']?.toString() ?? '',
      detail: json['detail']?.toString() ?? '',
      url: json['url']?.toString(),
      sourceId: json['sourceId']?.toString(),
    );
  }
}

class CheckerHistorySnapshot {
  const CheckerHistorySnapshot({
    required this.id,
    required this.timestamp,
    required this.trigger,
    required this.summary,
    required this.changes,
    this.sites = const [],
    this.extensions = const [],
  });

  final String id;
  final DateTime timestamp;
  final String trigger;
  final String summary;
  final List<HistoryChangeItem> changes;
  final List<SnapshotSiteRecord> sites;
  final List<SnapshotExtensionRecord> extensions;

  Map<String, dynamic> toJson({bool includeState = false}) => {
        'id': id,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'trigger': trigger,
        'summary': summary,
        'changes': changes.map((c) => c.toJson()).toList(),
        if (includeState) 'sites': sites.map((s) => s.toJson()).toList(),
        if (includeState)
          'extensions': extensions.map((e) => e.toJson()).toList(),
      };

  factory CheckerHistorySnapshot.fromJson(Map<String, dynamic> json) {
    return CheckerHistorySnapshot(
      id: json['id']?.toString() ?? '',
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '')
              ?.toLocal() ??
          DateTime.now(),
      trigger: json['trigger']?.toString() ?? 'check',
      summary: json['summary']?.toString() ?? '',
      changes: (json['changes'] as List?)
              ?.whereType<Map>()
              .map((c) => HistoryChangeItem.fromJson(Map<String, dynamic>.from(c)))
              .toList(growable: false) ??
          const [],
      sites: (json['sites'] as List?)
              ?.whereType<Map>()
              .map((s) => SnapshotSiteRecord.fromJson(Map<String, dynamic>.from(s)))
              .toList(growable: false) ??
          const [],
      extensions: (json['extensions'] as List?)
              ?.whereType<Map>()
              .map((e) =>
                  SnapshotExtensionRecord.fromJson(Map<String, dynamic>.from(e)))
              .toList(growable: false) ??
          const [],
    );
  }
}

class UpstreamCommitRecord {
  const UpstreamCommitRecord({
    required this.repoSlug,
    required this.label,
    required this.sha,
    required this.shortSha,
    required this.message,
    required this.author,
    required this.date,
    required this.htmlUrl,
    this.isFmhy = false,
    this.diffSnippet,
  });

  final String repoSlug;
  final String label;
  final String sha;
  final String shortSha;
  final String message;
  final String author;
  final String date;
  final String htmlUrl;
  final bool isFmhy;
  final String? diffSnippet;
}
