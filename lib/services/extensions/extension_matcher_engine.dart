import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:anymex/utils/extension_browser_url.dart';
import 'package:anymex/utils/extension_matching.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';

const Set<String> _twoPartTlds = {
  'co.jp',
  'ne.jp',
  'or.jp',
  'co.kr',
  'or.kr',
  'co.uk',
  'org.uk',
  'com.br',
  'com.cn',
  'com.tw',
  'com.hk',
  'com.au',
  'com.sg',
  'com.mx',
  'co.id',
  'com.tr',
  'com.vn',
  'com.ua',
};

const Set<String> _trivialSubdomains = {
  'www',
  'm',
  'mobile',
  'old',
  'prod',
  'web',
  'cn',
  'en',
  'jp',
  'ja',
  'ko',
  'kr',
  'app',
  'ww',
  'ww1',
  'ww2',
  'ww3',
  'ww4',
  'ww5',
  'ww6',
  'ww7',
  'ww8',
  'ww9',
  'mg',
  'my',
};

const Set<String> _genericStems = {
  'raw',
  'raws',
  'manga',
  'manhwa',
  'manhua',
  'comic',
  'comics',
  'toon',
  'toons',
  'read',
  'reader',
  'book',
  'books',
  'site',
  'web',
  'app',
  'home',
  'link',
  'news',
  'blog',
  'free',
  'best',
  'plus',
  'live',
  'info',
  'page',
  'wiki',
  'cloud',
  'index',
  'mirror',
  'mirrors',
  'rawmanga',
  'domain',
  'nyaa',
};

const Set<String> _knownLocalOnlyPkgSuffixes = {
  'local',
  'localsource',
  'nyoralocal',
  'nyoralocal18',
};

/// Compares two version strings (`1.6.14` vs `1.6.10`), returning:
/// `< 0` if `a < b`, `0` if equal, `> 0` if `a > b`.
int compareExtensionVersions(String? a, String? b) {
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

class ParsedHostInfo {
  const ParsedHostInfo({
    required this.fullHost,
    required this.normalizedHost,
    required this.registrableDomain,
    required this.sld,
    required this.meaningfulSubdomain,
    this.rotatingStem,
  });

  final String fullHost;
  final String normalizedHost;
  final String registrableDomain;
  final String sld;
  final String? meaningfulSubdomain;
  final String? rotatingStem;
}

ParsedHostInfo? parseHostInfo(String? rawUrl) {
  final normalizedUrl = normalizeExtensionBrowserUrl(rawUrl);
  if (normalizedUrl == null) return null;
  final uri = Uri.tryParse(normalizedUrl);
  if (uri == null) return null;
  final fullHost = uri.host.trim().toLowerCase();
  if (fullHost.isEmpty || !fullHost.contains('.')) return null;

  final labels = fullHost.split('.').where((l) => l.isNotEmpty).toList();
  if (labels.length < 2) return null;

  final lastTwo = '${labels[labels.length - 2]}.${labels.last}';
  final tldLabelCount =
      labels.length >= 3 && _twoPartTlds.contains(lastTwo) ? 2 : 1;
  final sldIndex = labels.length - tldLabelCount - 1;
  if (sldIndex < 0) return null;

  final sld = labels[sldIndex];
  final registrableDomain = labels.sublist(sldIndex).join('.');
  final subLabels = labels.sublist(0, sldIndex);

  final keptSubLabels = subLabels.where((label) {
    if (_trivialSubdomains.contains(label)) return false;
    if (RegExp(r'^[a-z]?\d+$').hasMatch(label)) return false; // e.g. 018, n5, b5
    return true;
  }).toList();

  final meaningfulSubdomain =
      keptSubLabels.isEmpty ? null : keptSubLabels.join('.');
  final normalizedHost = meaningfulSubdomain == null
      ? registrableDomain
      : '$meaningfulSubdomain.$registrableDomain';

  String? rotatingStem;
  if (!sld.startsWith('xn--')) {
    final stripped = sld.replaceAll(RegExp(r'^\d+|\d+$'), '');
    if (stripped.length >= 4 &&
        stripped != sld &&
        !_genericStems.contains(stripped)) {
      rotatingStem = stripped;
    }
  }

  return ParsedHostInfo(
    fullHost: fullHost,
    normalizedHost: normalizedHost,
    registrableDomain: registrableDomain,
    sld: sld,
    meaningfulSubdomain: meaningfulSubdomain,
    rotatingStem: rotatingStem,
  );
}

String normalizeIdentifier(String? raw) {
  if (raw == null) return '';
  return raw
      .replaceAll('\u2060', '')
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]'), '');
}

String? extractPkgSuffix(String? pkgName) {
  if (pkgName == null || pkgName.trim().isEmpty) return null;
  final parts = pkgName.trim().toLowerCase().split('.');
  if (parts.isEmpty) return null;
  final suffix = parts.last.replaceAll(RegExp(r'[^a-z0-9]'), '');
  return suffix.isEmpty ? null : suffix;
}

List<String> extractCuratedNameTokens(String name) {
  final tokens = <String>{};
  final cleaned = name.replaceAll('\u2060', '').trim();
  final parenMatches = RegExp(r'\(([^)]+)\)').allMatches(cleaned);
  for (final m in parenMatches) {
    final inner = normalizeIdentifier(m.group(1));
    if (inner.length >= 4 && !_genericStems.contains(inner)) {
      tokens.add(inner);
    }
  }
  final withoutParens = cleaned.replaceAll(RegExp(r'\([^)]*\)'), ' ').trim();
  final base = normalizeIdentifier(withoutParens);
  if (base.length >= 4 && !_genericStems.contains(base)) {
    tokens.add(base);
    // Singularize trailing 's' (e.g. "Pixiv Comics" -> "pixivcomic").
    if (base.endsWith('s') && base.length >= 6) {
      final singular = base.substring(0, base.length - 1);
      if (!_genericStems.contains(singular)) {
        tokens.add(singular);
      }
    }
  }
  return tokens.toList(growable: false);
}

String stableSourceKey(Source source) {
  final pkg = sourcePackageName(source)?.toLowerCase();
  if (pkg != null && pkg.isNotEmpty) return 'pkg:$pkg';
  final id = source.id?.trim().toLowerCase() ?? '';
  final bucket = sourceManagerBucket(source);
  if (id.isNotEmpty) return 'id:$bucket:$id';
  final name = normalizeIdentifier(source.name);
  final lang = (source.lang ?? '').trim().toLowerCase();
  return 'name:$bucket:$name:$lang';
}

List<String> collectSourceUrls(Source source) {
  final urls = <String>[];
  final seen = <String>{};
  void addRaw(String? raw) {
    if (raw == null || raw.trim().isEmpty) return;
    for (final part in raw.split(RegExp(r'[,;\n]+'))) {
      final normalized = normalizeExtensionBrowserUrl(part);
      if (normalized != null && seen.add(normalized.toLowerCase())) {
        urls.add(normalized);
      }
    }
  }

  addRaw(source.baseUrl);
  if (source is ASource && source.langs != null) {
    for (final sub in source.langs!) {
      addRaw(sub.baseUrl);
    }
  }
  return urls;
}

class _ExtensionPoolEntry {
  _ExtensionPoolEntry({
    required this.key,
    required this.name,
    required this.lang,
    this.pkgName,
    this.sourceId,
    this.iconUrl,
    this.repoUrl,
    this.installedSource,
    this.availableSource,
  });

  final String key;
  String? pkgName;
  String? sourceId;
  String name;
  String lang;
  String? iconUrl;
  String? repoUrl;
  Source? installedSource;
  Source? availableSource;
  final Set<String> urls = <String>{};
  final List<ParsedHostInfo> hosts = <ParsedHostInfo>[];
  String? _normalizedName;
  String? _pkgSuffix;

  String get normalizedName => _normalizedName ??= normalizeIdentifier(name);
  String? get pkgSuffix => _pkgSuffix ??= extractPkgSuffix(pkgName);

  String? get primaryBaseUrl => urls.isEmpty ? null : urls.first;

  String? get installedVersion => installedSource?.version?.trim();
  String? get latestVersion => availableSource?.version?.trim();

  bool get isInstalled => installedSource != null;

  bool get hasUpdate {
    if (!isInstalled) return false;
    if (installedSource?.hasUpdate == true) return true;
    final instVer = installedVersion;
    final availVer = latestVersion;
    if (instVer == null || availVer == null) return false;
    return compareExtensionVersions(instVer, availVer) < 0;
  }

  void addUrlsFrom(Source source) {
    for (final u in collectSourceUrls(source)) {
      if (urls.add(u)) {
        final info = parseHostInfo(u);
        if (info != null) hosts.add(info);
      }
    }
  }
}

class ExtensionMatcherEngine {
  static ExtensionCheckerReport buildReport({
    required List<CuratedSiteEntry> curatedEntries,
    required Map<CuratedSourceId, String> sourceErrors,
    required List<Source> installedMangaSources,
    required List<Source> availableMangaSources,
    CheckerHistorySnapshot? previousSnapshot,
    DateTime? now,
  }) {
    final checkedAt = now ?? DateTime.now();
    final reposLoaded = availableMangaSources.isNotEmpty;

    // 1. Build unified extension pool (deduplicated across repos; highest version wins).
    final poolByKey = <String, _ExtensionPoolEntry>{};
    final installedMatcher = InstalledSourceMatcher(installedMangaSources);

    for (final inst in installedMangaSources) {
      final key = stableSourceKey(inst);
      final entry = poolByKey.putIfAbsent(
        key,
        () => _ExtensionPoolEntry(
          key: key,
          pkgName: sourcePackageName(inst),
          sourceId: inst.id,
          name: (inst.name?.trim().isNotEmpty ?? false)
              ? inst.name!.trim()
              : (sourcePackageName(inst) ?? inst.id ?? 'Unknown'),
          lang: (inst.lang ?? 'all').trim(),
          iconUrl: inst.iconUrl,
          repoUrl: inst.repo,
          installedSource: inst,
        ),
      );
      entry.installedSource ??= inst;
      entry.addUrlsFrom(inst);
    }

    for (final avail in availableMangaSources) {
      final matchedInstalled = installedMatcher.findMatch(avail);
      final key = matchedInstalled != null
          ? stableSourceKey(matchedInstalled)
          : stableSourceKey(avail);

      final existing = poolByKey[key];
      if (existing == null) {
        final entry = _ExtensionPoolEntry(
          key: key,
          pkgName: sourcePackageName(avail),
          sourceId: avail.id,
          name: (avail.name?.trim().isNotEmpty ?? false)
              ? avail.name!.trim()
              : (sourcePackageName(avail) ?? avail.id ?? 'Unknown'),
          lang: (avail.lang ?? 'all').trim(),
          iconUrl: avail.iconUrl,
          repoUrl: avail.repo,
          availableSource: avail,
        );
        entry.addUrlsFrom(avail);
        poolByKey[key] = entry;
      } else {
        final prevAvail = existing.availableSource;
        if (prevAvail == null ||
            compareExtensionVersions(prevAvail.version, avail.version) < 0) {
          existing.availableSource = avail;
          if ((avail.repo?.trim().isNotEmpty ?? false)) {
            existing.repoUrl = avail.repo;
          }
          if ((existing.iconUrl?.trim().isEmpty ?? true) &&
              (avail.iconUrl?.trim().isNotEmpty ?? false)) {
            existing.iconUrl = avail.iconUrl;
          }
        }
        existing.addUrlsFrom(avail);
      }
    }

    final pool = poolByKey.values.toList(growable: false);

    // Previous snapshot lookup for diffs (added sites, mirror changes, removed sites).
    final prevSitesById = <String, SnapshotSiteRecord>{
      if (previousSnapshot != null)
        for (final s in previousSnapshot.sites) s.id: s,
    };

    // 2. Match every curated site + its mirrors against the extension pool.
    final curatedResults = <CuratedSiteCheckResult>[];
    final matchedInstalledKeys = <String>{};
    final matchedCuratedSiteByKey = <String, CuratedSiteEntry>{};
    int totalMirrors = 0;
    int installedCuratedCount = 0;
    int newSinceLastSnapshotCount = 0;

    for (final site in curatedEntries) {
      totalMirrors += site.activeMirrors.length + site.retiredMirrors.length;

      final siteMatchesByKey = <String, MatchedExtensionRecord>{};
      final activeHosts = <String>{};

      final primaryHostInfo = parseHostInfo(site.primaryUrl);
      if (primaryHostInfo != null) {
        activeHosts.add(primaryHostInfo.normalizedHost);
        activeHosts.add(primaryHostInfo.fullHost);
      }
      for (final mirror in site.activeMirrors) {
        final info = parseHostInfo(mirror.url);
        if (info != null) {
          activeHosts.add(info.normalizedHost);
          activeHosts.add(info.fullHost);
        }
      }

      void considerCandidate(
        _ExtensionPoolEntry candidate,
        String matchedVia,
        String? matchedUrl,
      ) {
        final existing = siteMatchesByKey[candidate.key];
        // Prefer primary over active mirror over retired mirror over name match.
        if (existing != null &&
            _matchPriority(existing.matchedVia) <= _matchPriority(matchedVia)) {
          return;
        }

        final isRemovedFromRepo = candidate.isInstalled &&
            reposLoaded &&
            candidate.availableSource == null &&
            !_isLocalOnlyExtension(candidate);

        bool domainDrifted = false;
        if (candidate.hosts.isNotEmpty && activeHosts.isNotEmpty) {
          final sharesActiveHost = candidate.hosts.any(
            (h) =>
                activeHosts.contains(h.fullHost) ||
                activeHosts.contains(h.normalizedHost),
          );
          domainDrifted = !sharesActiveHost;
        }

        siteMatchesByKey[candidate.key] = MatchedExtensionRecord(
          stableKey: candidate.key,
          pkgName: candidate.pkgName,
          sourceId: candidate.sourceId,
          name: candidate.name,
          lang: candidate.lang,
          baseUrl: candidate.primaryBaseUrl,
          iconUrl: candidate.iconUrl,
          repoUrl: candidate.repoUrl,
          installedVersion: candidate.installedVersion,
          latestVersion: candidate.latestVersion,
          isInstalled: candidate.isInstalled,
          hasUpdate: candidate.hasUpdate,
          isRemovedFromRepo: isRemovedFromRepo,
          matchedVia: matchedVia,
          matchedUrl: matchedUrl,
          domainDrifted: domainDrifted,
          curatedSiteName: site.name,
          curatedSourceId: site.sourceId,
          installedSource: candidate.installedSource,
          availableSource: candidate.availableSource,
        );
      }

      // 2a. Match by primary URL.
      if (primaryHostInfo != null) {
        for (final candidate in pool) {
          if (_candidateMatchesHost(candidate, primaryHostInfo)) {
            considerCandidate(candidate, 'primary', site.primaryUrl);
          }
        }
      }

      // 2b. Match by active mirrors.
      for (final mirror in site.activeMirrors) {
        final info = parseHostInfo(mirror.url);
        if (info == null) continue;
        for (final candidate in pool) {
          if (_candidateMatchesHost(candidate, info)) {
            considerCandidate(candidate, 'mirror:${mirror.label}', mirror.url);
          }
        }
      }

      // 2c. Match by retired mirrors (ex-altlink).
      for (final mirror in site.retiredMirrors) {
        final info = parseHostInfo(mirror.url);
        if (info == null) continue;
        for (final candidate in pool) {
          if (_candidateMatchesHost(candidate, info)) {
            considerCandidate(
              candidate,
              'retired-mirror:${mirror.label}',
              mirror.url,
            );
          }
        }
      }

      // 2d. Match by exact normalized site name / parenthetical aliases.
      final nameTokens = extractCuratedNameTokens(site.name);
      if (nameTokens.isNotEmpty) {
        for (final candidate in pool) {
          if (_candidateMatchesNameTokens(candidate, nameTokens)) {
            considerCandidate(candidate, 'name', site.primaryUrl);
          }
        }
      }

      final matches = siteMatchesByKey.values.toList()
        ..sort((a, b) {
          final pri =
              _matchPriority(a.matchedVia).compareTo(_matchPriority(b.matchedVia));
          if (pri != 0) return pri;
          if (a.isInstalled != b.isInstalled) return a.isInstalled ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });

      for (final m in matches) {
        if (m.isInstalled) {
          matchedInstalledKeys.add(m.stableKey);
        }
        matchedCuratedSiteByKey.putIfAbsent(m.stableKey, () => site);
      }

      final prevSite = prevSitesById[site.id];
      final hasPrevBaselineForSource = previousSnapshot != null &&
          previousSnapshot.sites.any((s) => s.sourceId == site.sourceId);
      final isNewlyAdded = hasPrevBaselineForSource && prevSite == null;
      if (isNewlyAdded) newSinceLastSnapshotCount++;

      final addedMirrors = <String>[];
      final removedMirrors = <String>[];
      String? primaryChangedFrom;
      if (prevSite != null) {
        if (_normUrl(prevSite.primaryUrl) != _normUrl(site.primaryUrl)) {
          primaryChangedFrom = prevSite.primaryUrl;
        }
        final prevMirrorNorms =
            prevSite.activeMirrors.map(_normUrl).toSet();
        final currMirrorNorms =
            site.activeMirrors.map((m) => _normUrl(m.url)).toSet();
        for (final m in site.activeMirrors) {
          if (!prevMirrorNorms.contains(_normUrl(m.url))) {
            addedMirrors.add(m.url);
          }
        }
        for (final oldUrl in prevSite.activeMirrors) {
          if (!currMirrorNorms.contains(_normUrl(oldUrl))) {
            removedMirrors.add(oldUrl);
          }
        }
      }

      final result = CuratedSiteCheckResult(
        entry: site,
        matches: matches,
        isNewlyAddedToList: isNewlyAdded,
        addedMirrors: addedMirrors,
        removedMirrors: removedMirrors,
        primaryUrlChangedFrom: primaryChangedFrom,
      );
      if (result.hasInstalled) installedCuratedCount++;
      curatedResults.add(result);
    }

    // 3. Collect Updates (deduplicated across curated + unlisted installed extensions).
    final updatesByKey = <String, MatchedExtensionRecord>{};
    for (final siteResult in curatedResults) {
      for (final m in siteResult.matches) {
        if (m.isInstalled && m.hasUpdate) {
          updatesByKey.putIfAbsent(m.stableKey, () => m);
        }
      }
    }

    // 4. Collect Unlisted installed extensions (and include any unlisted updates in updates!).
    final unlisted = <UnlistedExtensionRecord>[];
    for (final entry in pool) {
      if (!entry.isInstalled) continue;
      if (matchedInstalledKeys.contains(entry.key)) continue;

      final isRemovedFromRepo = reposLoaded &&
          entry.availableSource == null &&
          !_isLocalOnlyExtension(entry);

      final record = MatchedExtensionRecord(
        stableKey: entry.key,
        pkgName: entry.pkgName,
        sourceId: entry.sourceId,
        name: entry.name,
        lang: entry.lang,
        baseUrl: entry.primaryBaseUrl,
        iconUrl: entry.iconUrl,
        repoUrl: entry.repoUrl,
        installedVersion: entry.installedVersion,
        latestVersion: entry.latestVersion,
        isInstalled: true,
        hasUpdate: entry.hasUpdate,
        isRemovedFromRepo: isRemovedFromRepo,
        matchedVia: 'unlisted',
        installedSource: entry.installedSource,
        availableSource: entry.availableSource,
      );

      unlisted.add(UnlistedExtensionRecord(extension: record));
      if (record.hasUpdate) {
        updatesByKey.putIfAbsent(record.stableKey, () => record);
      }
    }
    unlisted.sort(
      (a, b) => a.extension.name
          .toLowerCase()
          .compareTo(b.extension.name.toLowerCase()),
    );

    // 5. Collect Removed items:
    //    (a) Sites dropped from any curated source that succeeded this run.
    //    (b) Installed extensions no longer present in any fetched repo index.
    final removed = <RemovedExtensionRecord>[];
    final removedExtKeys = <String>{};
    final currentSiteIds = curatedEntries.map((e) => e.id).toSet();

    if (previousSnapshot != null) {
      for (final oldSite in previousSnapshot.sites) {
        if (sourceErrors.containsKey(oldSite.sourceId)) continue;
        if (currentSiteIds.contains(oldSite.id)) continue;

        MatchedExtensionRecord? stillInstalledExt;
        for (final key in oldSite.matchedExtKeys) {
          final poolEntry = poolByKey[key];
          if (poolEntry != null && poolEntry.isInstalled) {
            final alsoRemovedFromRepo = reposLoaded &&
                poolEntry.availableSource == null &&
                !_isLocalOnlyExtension(poolEntry);
            stillInstalledExt = MatchedExtensionRecord(
              stableKey: poolEntry.key,
              pkgName: poolEntry.pkgName,
              sourceId: poolEntry.sourceId,
              name: poolEntry.name,
              lang: poolEntry.lang,
              baseUrl: poolEntry.primaryBaseUrl,
              iconUrl: poolEntry.iconUrl,
              repoUrl: poolEntry.repoUrl,
              installedVersion: poolEntry.installedVersion,
              latestVersion: poolEntry.latestVersion,
              isInstalled: true,
              hasUpdate: poolEntry.hasUpdate,
              isRemovedFromRepo: alsoRemovedFromRepo,
              matchedVia: 'removed-site',
              curatedSiteName: oldSite.name,
              curatedSourceId: oldSite.sourceId,
              installedSource: poolEntry.installedSource,
              availableSource: poolEntry.availableSource,
            );
            removedExtKeys.add(poolEntry.key);
            break;
          }
        }

        final reason = stillInstalledExt?.isRemovedFromRepo == true
            ? RemovedReason.droppedAndRemovedFromRepo
            : RemovedReason.droppedFromCuratedList;

        removed.add(
          RemovedExtensionRecord(
            reason: reason,
            title: oldSite.name,
            siteId: oldSite.id,
            sourceId: oldSite.sourceId,
            primaryUrl: oldSite.primaryUrl,
            lastSeenAt: previousSnapshot.timestamp,
            mirrors: [
              for (final u in oldSite.activeMirrors)
                CuratedMirrorLink(
                  label: Uri.tryParse(u)?.host ?? u,
                  url: u,
                ),
            ],
            extension: stillInstalledExt,
          ),
        );
      }
    }

    if (reposLoaded) {
      for (final entry in pool) {
        if (!entry.isInstalled) continue;
        if (entry.availableSource != null) continue;
        if (_isLocalOnlyExtension(entry)) continue;
        if (removedExtKeys.contains(entry.key)) continue;

        final curatedSite = matchedCuratedSiteByKey[entry.key];
        removed.add(
          RemovedExtensionRecord(
            reason: RemovedReason.removedFromRepo,
            title: entry.name,
            siteId: curatedSite?.id,
            sourceId: curatedSite?.sourceId,
            primaryUrl: entry.primaryBaseUrl ?? curatedSite?.primaryUrl,
            extension: MatchedExtensionRecord(
              stableKey: entry.key,
              pkgName: entry.pkgName,
              sourceId: entry.sourceId,
              name: entry.name,
              lang: entry.lang,
              baseUrl: entry.primaryBaseUrl,
              iconUrl: entry.iconUrl,
              repoUrl: entry.repoUrl,
              installedVersion: entry.installedVersion,
              latestVersion: null,
              isInstalled: true,
              hasUpdate: false,
              isRemovedFromRepo: true,
              matchedVia: curatedSite != null ? 'curated-obsolete' : 'unlisted-obsolete',
              curatedSiteName: curatedSite?.name,
              curatedSourceId: curatedSite?.sourceId,
              installedSource: entry.installedSource,
            ),
          ),
        );
      }
    }

    // 6. Missing / Latest & Mirrors slices.
    final missingInstallable = curatedResults
        .where((r) => r.hasInstallableMissing || r.isNewlyAddedToList || !r.hasAnyExtension)
        .toList()
      ..sort((a, b) {
        if (a.isNewlyAddedToList != b.isNewlyAddedToList) {
          return a.isNewlyAddedToList ? -1 : 1;
        }
        if (a.hasInstallableMissing != b.hasInstallableMissing) {
          return a.hasInstallableMissing ? -1 : 1;
        }
        return a.entry.name.toLowerCase().compareTo(b.entry.name.toLowerCase());
      });

    final mirrorResults = curatedResults
        .where(
          (r) =>
              r.entry.activeMirrors.isNotEmpty ||
              r.entry.retiredMirrors.isNotEmpty ||
              r.matches.length > 1 ||
              r.matches.any((m) => m.domainDrifted),
        )
        .toList(growable: false);

    final updates = updatesByKey.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    return ExtensionCheckerReport(
      checkedAt: checkedAt,
      sourceErrors: sourceErrors,
      curatedResults: curatedResults,
      updates: updates,
      missingInstallable: missingInstallable,
      removed: removed,
      mirrorResults: mirrorResults,
      unlisted: unlisted,
      totalCuratedSites: curatedEntries.length,
      totalMirrors: totalMirrors,
      installedCuratedCount: installedCuratedCount,
      newSinceLastSnapshotCount: newSinceLastSnapshotCount,
    );
  }

  static List<SnapshotSiteRecord> snapshotSitesFromReport(
    ExtensionCheckerReport report, {
    CheckerHistorySnapshot? previousSnapshot,
  }) {
    final result = <SnapshotSiteRecord>[];
    final succeededSources = CuratedSourceId.values
        .where((id) => !report.sourceErrors.containsKey(id))
        .toSet();

    for (final siteResult in report.curatedResults) {
      result.add(
        SnapshotSiteRecord(
          id: siteResult.entry.id,
          sourceId: siteResult.entry.sourceId,
          name: siteResult.entry.name,
          primaryUrl: siteResult.entry.primaryUrl,
          activeMirrors:
              siteResult.entry.activeMirrors.map((m) => m.url).toList(growable: false),
          retiredMirrors:
              siteResult.entry.retiredMirrors.map((m) => m.url).toList(growable: false),
          matchedExtKeys:
              siteResult.matches.map((m) => m.stableKey).toList(growable: false),
        ),
      );
    }

    // Preserve prior records for any source that failed to fetch this run so we
    // never lose baseline data on transient network errors.
    if (previousSnapshot != null) {
      for (final oldSite in previousSnapshot.sites) {
        if (!succeededSources.contains(oldSite.sourceId)) {
          result.add(oldSite);
        }
      }
    }
    return result;
  }

  static List<SnapshotExtensionRecord> snapshotExtensionsFromReport(
    ExtensionCheckerReport report,
  ) {
    final byKey = <String, SnapshotExtensionRecord>{};
    for (final siteResult in report.curatedResults) {
      for (final m in siteResult.matches) {
        if (!m.isInstalled) continue;
        byKey[m.stableKey] = SnapshotExtensionRecord(
          key: m.stableKey,
          pkgName: m.pkgName,
          name: m.name,
          lang: m.lang,
          version: m.installedVersion ?? '',
          latestVersion: m.latestVersion,
          baseUrl: m.baseUrl,
          repoUrl: m.repoUrl,
          inCuratedList: true,
        );
      }
    }
    for (final u in report.unlisted) {
      final m = u.extension;
      byKey.putIfAbsent(
        m.stableKey,
        () => SnapshotExtensionRecord(
          key: m.stableKey,
          pkgName: m.pkgName,
          name: m.name,
          lang: m.lang,
          version: m.installedVersion ?? '',
          latestVersion: m.latestVersion,
          baseUrl: m.baseUrl,
          repoUrl: m.repoUrl,
          inCuratedList: false,
        ),
      );
    }
    return byKey.values.toList(growable: false);
  }

  static List<HistoryChangeItem> computeSnapshotChanges({
    required CheckerHistorySnapshot? previous,
    required List<SnapshotSiteRecord> currentSites,
    required List<SnapshotExtensionRecord> currentExtensions,
    required Map<CuratedSourceId, String> sourceErrors,
  }) {
    if (previous == null) {
      return [
        HistoryChangeItem(
          kind: 'baseline',
          title: 'Initial baseline captured',
          detail:
              '${currentSites.length} curated sites tracked · ${currentExtensions.length} installed manga extensions',
        ),
      ];
    }

    final changes = <HistoryChangeItem>[];
    final prevSites = {for (final s in previous.sites) s.id: s};
    final currSites = {for (final s in currentSites) s.id: s};

    for (final site in currentSites) {
      if (sourceErrors.containsKey(site.sourceId)) continue;
      final old = prevSites[site.id];
      if (old == null) {
        changes.add(
          HistoryChangeItem(
            kind: 'site_added',
            title: 'Added: ${site.name}',
            detail: '${site.sourceId.shortLabel} · ${site.primaryUrl}',
            url: site.primaryUrl,
            sourceId: site.sourceId.id,
          ),
        );
        continue;
      }

      if (_normUrl(old.primaryUrl) != _normUrl(site.primaryUrl)) {
        changes.add(
          HistoryChangeItem(
            kind: 'site_domain_changed',
            title: 'Domain changed: ${site.name}',
            detail: '${old.primaryUrl} → ${site.primaryUrl}',
            url: site.primaryUrl,
            sourceId: site.sourceId.id,
          ),
        );
      }

      final oldMirrors = old.activeMirrors.map(_normUrl).toSet();
      final newMirrors = site.activeMirrors.map(_normUrl).toSet();
      for (final m in site.activeMirrors) {
        if (!oldMirrors.contains(_normUrl(m))) {
          changes.add(
            HistoryChangeItem(
              kind: 'mirror_added',
              title: 'Mirror added for ${site.name}',
              detail: m,
              url: m,
              sourceId: site.sourceId.id,
            ),
          );
        }
      }
      for (final m in old.activeMirrors) {
        if (!newMirrors.contains(_normUrl(m))) {
          changes.add(
            HistoryChangeItem(
              kind: 'mirror_removed',
              title: 'Mirror removed for ${site.name}',
              detail: m,
              url: m,
              sourceId: site.sourceId.id,
            ),
          );
        }
      }
    }

    for (final oldSite in previous.sites) {
      if (sourceErrors.containsKey(oldSite.sourceId)) continue;
      if (!currSites.containsKey(oldSite.id)) {
        changes.add(
          HistoryChangeItem(
            kind: 'site_removed',
            title: 'Removed from list: ${oldSite.name}',
            detail: '${oldSite.sourceId.shortLabel} · ${oldSite.primaryUrl}',
            url: oldSite.primaryUrl,
            sourceId: oldSite.sourceId.id,
          ),
        );
      }
    }

    final prevExts = {for (final e in previous.extensions) e.key: e};
    final currExts = {for (final e in currentExtensions) e.key: e};

    for (final ext in currentExtensions) {
      final old = prevExts[ext.key];
      if (old == null) {
        changes.add(
          HistoryChangeItem(
            kind: 'ext_installed',
            title: 'Installed: ${ext.name}',
            detail: ext.version.isNotEmpty ? 'v${ext.version}' : ext.key,
            url: ext.baseUrl,
          ),
        );
      } else if (ext.version.isNotEmpty &&
          old.version.isNotEmpty &&
          old.version != ext.version) {
        changes.add(
          HistoryChangeItem(
            kind: 'ext_updated',
            title: 'Updated: ${ext.name}',
            detail: 'v${old.version} → v${ext.version}',
            url: ext.baseUrl,
          ),
        );
      } else if (ext.latestVersion != null &&
          ext.latestVersion!.isNotEmpty &&
          ext.latestVersion != old.latestVersion &&
          compareExtensionVersions(ext.version, ext.latestVersion) < 0) {
        changes.add(
          HistoryChangeItem(
            kind: 'ext_update_detected',
            title: 'New repo version: ${ext.name}',
            detail: 'v${ext.version} → v${ext.latestVersion} available',
            url: ext.baseUrl,
          ),
        );
      }
    }

    for (final oldExt in previous.extensions) {
      if (!currExts.containsKey(oldExt.key)) {
        changes.add(
          HistoryChangeItem(
            kind: 'ext_uninstalled',
            title: 'Removed extension: ${oldExt.name}',
            detail: oldExt.version.isNotEmpty ? 'was v${oldExt.version}' : oldExt.key,
            url: oldExt.baseUrl,
          ),
        );
      }
    }

    return changes;
  }

  static bool _isLocalOnlyExtension(_ExtensionPoolEntry entry) {
    final suffix = entry.pkgSuffix;
    if (suffix != null && _knownLocalOnlyPkgSuffixes.contains(suffix)) {
      return true;
    }
    return false;
  }

  static int _matchPriority(String via) {
    if (via == 'primary') return 0;
    if (via.startsWith('mirror:')) return 1;
    if (via.startsWith('retired-mirror:')) return 2;
    if (via == 'name') return 3;
    return 4;
  }

  static String _normUrl(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

  static bool _candidateMatchesHost(
    _ExtensionPoolEntry candidate,
    ParsedHostInfo target,
  ) {
    // Package suffix exact match against target SLD or rotating stem (e.g., mangagun.net -> *.mangagun).
    final suffix = candidate.pkgSuffix;
    if (suffix != null && suffix.length >= 4 && !_genericStems.contains(suffix)) {
      if (target.meaningfulSubdomain != null) {
        final combined =
            normalizeIdentifier('${target.meaningfulSubdomain}${target.sld}');
        final combinedRev =
            normalizeIdentifier('${target.sld}${target.meaningfulSubdomain}');
        if (suffix == combined || suffix == combinedRev) return true;
      } else {
        if (suffix == target.sld ||
            (target.rotatingStem != null && suffix == target.rotatingStem)) {
          return true;
        }
      }
    }

    for (final extHost in candidate.hosts) {
      // 1. Exact full or normalized host match.
      if (extHost.fullHost == target.fullHost ||
          extHost.normalizedHost == target.normalizedHost) {
        return true;
      }

      // If target has a meaningful subdomain (e.g. comic.pixiv.net, raw.senmanga.com),
      // require subdomain agreement so comic.pixiv.net never matches www.pixiv.net!
      if (target.meaningfulSubdomain != null) {
        if (extHost.meaningfulSubdomain == target.meaningfulSubdomain &&
            extHost.sld == target.sld &&
            !_genericStems.contains(target.sld)) {
          return true;
        }
        continue;
      }

      // If extension has a meaningful subdomain that differs (e.g. blog.foo.com),
      // still allow registrable domain match when SLD is distinctive (e.g. cn.baozimh.com vs baozimh.com).
      if (extHost.registrableDomain == target.registrableDomain) {
        return true;
      }

      // 2. Exact SLD match across TLD rotations (e.g. kagane.org <-> kagane.moe, rawfree.me <-> rawfree.news).
      if (target.sld.length >= 4 &&
          !target.sld.startsWith('xn--') &&
          !_genericStems.contains(target.sld) &&
          extHost.sld == target.sld) {
        return true;
      }

      // 3. Rotating numeric domain stem match (e.g. goodtoon017 <-> goodtoon010, wfwf999 <-> wfwf541).
      final targetStem = target.rotatingStem ??
          (target.sld.length >= 4 && !_genericStems.contains(target.sld)
              ? target.sld
              : null);
      final extStem = extHost.rotatingStem ??
          (extHost.sld.length >= 4 && !_genericStems.contains(extHost.sld)
              ? extHost.sld
              : null);
      if (targetStem != null &&
          extStem != null &&
          targetStem == extStem &&
          (target.rotatingStem != null || extHost.rotatingStem != null)) {
        return true;
      }
    }

    return false;
  }

  static bool _candidateMatchesNameTokens(
    _ExtensionPoolEntry candidate,
    List<String> tokens,
  ) {
    final normName = candidate.normalizedName;
    final pkgSuffix = candidate.pkgSuffix;
    for (final token in tokens) {
      if (token.length < 4 || _genericStems.contains(token)) continue;
      if (normName == token) return true;
      if (pkgSuffix != null && pkgSuffix == token) return true;
    }
    return false;
  }
}
