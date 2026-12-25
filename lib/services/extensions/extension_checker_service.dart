import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/services/extensions/curated_lists_parser.dart';
import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:anymex/services/extensions/extension_matcher_engine.dart';
import 'package:anymex/services/koharu/koharu_settings_store.dart';
import 'package:anymex/utils/extension_browser_url.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Normalizes a candidate site URL to a clean origin (`scheme://host[:port]`)
/// matching Keiyoushi `CustomUrlPreferences` expectations.
String? normalizeBaseUrlOrigin(String? rawUrl) {
  final normalized = normalizeExtensionBrowserUrl(rawUrl);
  if (normalized == null) return null;
  final uri = Uri.tryParse(normalized);
  if (uri == null || uri.host.isEmpty) return null;
  final scheme = uri.scheme.toLowerCase();
  final defaultPort = scheme == 'https' ? 443 : 80;
  final portStr =
      (uri.hasPort && uri.port != defaultPort) ? ':${uri.port}' : '';
  return '$scheme://${uri.host}$portStr';
}

/// Returns unique active candidate origins for [entry], ranked so domains
/// sharing the extension's rotating stem (e.g. `001.blacktoon573.com` for
/// `blacktoon426.com`) appear before generic link hubs (e.g. `blackurls.com`).
List<({String label, String url})> rankCandidateSiteUrlsForExtension({
  required String? currentBaseUrl,
  required CuratedSiteEntry entry,
}) {
  final currentInfo = parseHostInfo(currentBaseUrl);
  final seen = <String>{};
  final rawCandidates = <({String label, String url, bool isPrimary})>[];

  void addCandidate(String label, String rawUrl, {required bool isPrimary}) {
    final origin = normalizeBaseUrlOrigin(rawUrl);
    if (origin == null) return;
    final key = origin.toLowerCase();
    if (!seen.add(key)) return;
    rawCandidates.add((label: label, url: origin, isPrimary: isPrimary));
  }

  addCandidate('Primary', entry.primaryUrl, isPrimary: true);
  for (final mirror in entry.activeMirrors) {
    addCandidate(
      mirror.label.trim().isNotEmpty ? mirror.label.trim() : 'Mirror',
      mirror.url,
      isPrimary: false,
    );
  }

  int score(({String label, String url, bool isPrimary}) item) {
    final info = parseHostInfo(item.url);
    if (currentInfo != null && info != null) {
      if (currentInfo.rotatingStem != null &&
          info.rotatingStem != null &&
          currentInfo.rotatingStem == info.rotatingStem) {
        return 0;
      }
      if (currentInfo.rotatingStem != null &&
          info.sld.contains(currentInfo.rotatingStem!)) {
        return 1;
      }
      if (currentInfo.sld == info.sld) {
        return 2;
      }
    }
    return item.isPrimary ? 3 : 4;
  }

  final indexed = rawCandidates.asMap().entries.toList(growable: false);
  indexed.sort((a, b) {
    final s = score(a.value).compareTo(score(b.value));
    return s != 0 ? s : a.key.compareTo(b.key);
  });

  return indexed
      .map((e) => (label: e.value.label, url: e.value.url))
      .toList(growable: false);
}

/// Locates an extension's editable base-URL preference (such as Keiyoushi's
/// `overrideBaseUrl` "Custom Base URL") or a matching mirror list preference.
({SourcePreference pref, dynamic valueToSave})? resolveUrlPreferenceUpdate(
  List<SourcePreference> prefs,
  String targetUrl,
) {
  final normalizedTarget = normalizeBaseUrlOrigin(targetUrl);
  if (normalizedTarget == null) return null;
  final targetHost = Uri.tryParse(normalizedTarget)?.host.toLowerCase() ?? '';

  // 1. Prefer exact Keiyoushi / standard overrideBaseUrl text preference.
  for (final pref in prefs) {
    if ((pref.type ?? '').toLowerCase() != 'text') continue;
    final key = (pref.key ?? '').trim().toLowerCase();
    if (key == 'overridebaseurl' ||
        key == 'override_base_url' ||
        key == 'base_url' ||
        key == 'baseurl' ||
        key == 'custom_base_url' ||
        key == 'pref_base_url') {
      return (pref: pref, valueToSave: normalizedTarget);
    }
  }

  // 2. Fallback to any EditTextPreference whose key or title mentions base URL / domain.
  for (final pref in prefs) {
    if ((pref.type ?? '').toLowerCase() != 'text') continue;
    final key = (pref.key ?? '').trim().toLowerCase();
    final title =
        (pref.editTextPreference?.title ?? pref.title ?? '').toLowerCase();
    if (key.contains('baseurl') ||
        key.contains('base_url') ||
        key.contains('domain') ||
        title.contains('base url') ||
        title.contains('custom url') ||
        title.contains('domain') ||
        title.contains('mirror url')) {
      return (pref: pref, valueToSave: normalizedTarget);
    }
  }

  // 3. Fallback to a ListPreference (e.g. preferred_mirror) that contains targetHost.
  if (targetHost.isNotEmpty) {
    for (final pref in prefs) {
      if ((pref.type ?? '').toLowerCase() != 'list') continue;
      final lp = pref.listPreference;
      if (lp == null) continue;
      final entries = lp.entries ?? const <String>[];
      final entryValues = lp.entryValues ?? const <String>[];
      for (var i = 0; i < entries.length; i++) {
        final entryText = entries[i].toLowerCase();
        final entryVal =
            i < entryValues.length ? entryValues[i] : entries[i];
        if (entryText.contains(targetHost) ||
            entryVal.toLowerCase().contains(targetHost)) {
          return (pref: pref, valueToSave: entryVal);
        }
      }
    }
  }

  return null;
}

class ExtensionCheckerController extends GetxController {
  static ExtensionCheckerController get to {
    if (!Get.isRegistered<ExtensionCheckerController>()) {
      return Get.put(ExtensionCheckerController(), permanent: true);
    }
    return Get.find<ExtensionCheckerController>();
  }

  static const _historyFileName = 'extension_checker_history.json';
  static const _maxSnapshots = 60;
  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  final report = Rxn<ExtensionCheckerReport>();
  final isChecking = false.obs;
  final statusMessage = ''.obs;
  final lastError = RxnString();
  final history = <CheckerHistorySnapshot>[].obs;
  final upstreamCommits = <UpstreamCommitRecord>[].obs;
  final isLoadingUpstream = false.obs;
  final upstreamError = RxnString();
  final busyExtensionKeys = <String>{}.obs;
  final isBulkUpdating = false.obs;
  final bulkProgress = ''.obs;
  final fmhyDiffCache = <String, String>{}.obs;
  final loadingDiffShas = <String>{}.obs;

  List<CuratedSiteEntry> _lastCuratedEntries = const [];
  Map<CuratedSourceId, String> _lastSourceErrors = const {};
  bool _historyLoaded = false;

  @override
  void onInit() {
    super.onInit();
    unawaited(loadHistory());
  }

  Future<File?> _historyFile() async {
    try {
      final root = await KoharuSettingsStore.resolveAnymexRootDir();
      return File(p.join(root.path, _historyFileName));
    } catch (e) {
      Logger.w('ExtensionChecker: unable to resolve history dir: $e');
      return null;
    }
  }

  Future<void> loadHistory() async {
    if (_historyLoaded) return;
    _historyLoaded = true;
    try {
      final file = await _historyFile();
      if (file == null || !await file.exists()) return;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final rawSnapshots = decoded['snapshots'];
        if (rawSnapshots is List) {
          final loaded = rawSnapshots
              .whereType<Map>()
              .map(
                (m) => CheckerHistorySnapshot.fromJson(
                  Map<String, dynamic>.from(m),
                ),
              )
              .toList();
          history.assignAll(loaded);
        }
      }
    } catch (e) {
      Logger.w('ExtensionChecker: failed loading history: $e');
    }
  }

  Future<void> _saveHistory() async {
    try {
      final file = await _historyFile();
      if (file == null) return;
      await file.parent.create(recursive: true);
      final trimmed = history.take(_maxSnapshots).toList(growable: false);
      final payload = <String, dynamic>{
        'version': 1,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
        'snapshots': [
          for (var i = 0; i < trimmed.length; i++)
            trimmed[i].toJson(includeState: i == 0),
        ],
      };
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      await tmp.rename(file.path);
    } catch (e) {
      Logger.w('ExtensionChecker: failed saving history: $e');
    }
  }

  CheckerHistorySnapshot? get _latestStatefulSnapshot {
    for (final snap in history) {
      if (snap.sites.isNotEmpty || snap.extensions.isNotEmpty) return snap;
    }
    return history.isNotEmpty ? history.first : null;
  }

  Future<ExtensionCheckerReport?> runCheck({bool refreshRepos = true}) async {
    if (isChecking.value) return report.value;
    await loadHistory();
    isChecking.value = true;
    lastError.value = null;

    try {
      statusMessage.value = refreshRepos
          ? 'Fetching curated lists & extension repositories…'
          : 'Fetching curated lists…';

      final repoFuture = refreshRepos
          ? () async {
              await _refreshInstalledMangaFromDisk();
              await sourceController.fetchRepos().catchError((Object e) {
                Logger.w('ExtensionChecker: repo refresh warning: $e');
              });
            }()
          : Future<void>.value();

      final curatedFuture = _fetchAllCuratedLists();

      final results = await Future.wait([repoFuture, curatedFuture]);
      final fetched = results[1]
          as ({
            List<CuratedSiteEntry> entries,
            Map<CuratedSourceId, String> errors,
          });

      _lastCuratedEntries = fetched.entries;
      _lastSourceErrors = fetched.errors;

      final previous = _latestStatefulSnapshot;
      final built = _buildReportFromCurrentSources(previousSnapshot: previous);
      report.value = built;

      final currentSites = ExtensionMatcherEngine.snapshotSitesFromReport(
        built,
        previousSnapshot: previous,
      );
      final currentExts =
          ExtensionMatcherEngine.snapshotExtensionsFromReport(built);
      final changes = ExtensionMatcherEngine.computeSnapshotChanges(
        previous: previous,
        currentSites: currentSites,
        currentExtensions: currentExts,
        sourceErrors: fetched.errors,
      );

      if (previous == null || changes.isNotEmpty) {
        final snap = CheckerHistorySnapshot(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          timestamp: built.checkedAt,
          trigger: previous == null ? 'baseline' : 'check',
          summary: _summarizeChanges(changes, built),
          changes: changes,
          sites: currentSites,
          extensions: currentExts,
        );
        history.insert(0, snap);
        if (history.length > _maxSnapshots) {
          history.removeRange(_maxSnapshots, history.length);
        }
        await _saveHistory();
      }

      statusMessage.value = '';
      return built;
    } catch (e) {
      Logger.e('ExtensionChecker: check failed: $e');
      lastError.value = e.toString();
      statusMessage.value = '';
      return report.value;
    } finally {
      isChecking.value = false;
    }
  }

  Future<void> _refreshInstalledMangaFromDisk() async {
    if (!Get.isRegistered<ExtensionManager>()) return;
    final em = Get.find<ExtensionManager>();
    final futures = <Future<void>>[];
    for (final manager in em.managers) {
      if (!em.isManagerEnabled(manager.id) || !manager.supportsManga) continue;
      futures.add(
        manager.fetchInstalledMangaExtensions().catchError((Object e) {
          Logger.w(
            'ExtensionChecker: installed refresh warning (${manager.id}): $e',
          );
        }),
      );
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
      await em.refreshExtensions(refreshAvailableSource: false);
    }
  }

  List<Source> _collectAllAvailableMangaSources() {
    final results = <Source>[];
    if (Get.isRegistered<ExtensionManager>()) {
      final em = Get.find<ExtensionManager>();
      for (final manager in em.managers) {
        if (!em.isManagerEnabled(manager.id) || !manager.supportsManga) {
          continue;
        }
        results.addAll(
          ExtensionManager.collectAvailableForManager(manager, ItemType.manga),
        );
      }
    }
    if (results.isEmpty) {
      results.addAll(sourceController.availableMangaExtensions);
    }
    return results;
  }

  ExtensionCheckerReport _buildReportFromCurrentSources({
    CheckerHistorySnapshot? previousSnapshot,
  }) {
    final installed = sourceController.installedMangaExtensions.toList();
    final available = _collectAllAvailableMangaSources();
    return ExtensionMatcherEngine.buildReport(
      curatedEntries: _lastCuratedEntries,
      sourceErrors: _lastSourceErrors,
      installedMangaSources: installed,
      availableMangaSources: available,
      previousSnapshot: previousSnapshot,
    );
  }

  /// Rebuilds the in-memory report from current installed sources (e.g. after a
  /// Custom Base URL change in Extension Settings) without refetching network lists.
  void refreshReportFromInstalledSources() {
    if (_lastCuratedEntries.isEmpty || report.value == null) return;
    report.value = _buildReportFromCurrentSources(
      previousSnapshot: _latestStatefulSnapshot,
    );
  }

  void _rebuildReportAfterAction({
    required String trigger,
    required List<HistoryChangeItem> actionChanges,
  }) {
    final prev = _latestStatefulSnapshot;
    if (_lastCuratedEntries.isEmpty) return;
    final built = _buildReportFromCurrentSources(previousSnapshot: prev);
    report.value = built;

    if (actionChanges.isNotEmpty) {
      final currentSites = ExtensionMatcherEngine.snapshotSitesFromReport(
        built,
        previousSnapshot: prev,
      );
      final currentExts =
          ExtensionMatcherEngine.snapshotExtensionsFromReport(built);
      final snap = CheckerHistorySnapshot(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        timestamp: DateTime.now(),
        trigger: trigger,
        summary: _summarizeChanges(actionChanges, built),
        changes: actionChanges,
        sites: currentSites,
        extensions: currentExts,
      );
      history.insert(0, snap);
      if (history.length > _maxSnapshots) {
        history.removeRange(_maxSnapshots, history.length);
      }
      unawaited(_saveHistory());
    }
  }

  Future<bool> installExtension(MatchedExtensionRecord record) async {
    final target = record.availableSource;
    if (target == null) {
      errorSnackBar('No downloadable source found for ${record.name}');
      return false;
    }
    if (busyExtensionKeys.contains(record.stableKey)) return false;
    busyExtensionKeys.add(record.stableKey);
    try {
      await target.install();
      await sourceController.refreshSourceState(
        target,
        fallbackType: ItemType.manga,
      );
      await sourceController.checkForUpdates();
      _rebuildReportAfterAction(
        trigger: 'install',
        actionChanges: [
          HistoryChangeItem(
            kind: 'ext_installed',
            title: 'Installed: ${record.name}',
            detail: record.latestVersion != null
                ? 'v${record.latestVersion}'
                : (record.pkgName ?? record.stableKey),
            url: record.baseUrl,
            sourceId: record.curatedSourceId?.id,
          ),
        ],
      );
      snackBar('Installed ${record.name}');
      return true;
    } catch (e) {
      Logger.e('ExtensionChecker: install failed for ${record.name}: $e');
      errorSnackBar('Failed to install ${record.name}: $e');
      return false;
    } finally {
      busyExtensionKeys.remove(record.stableKey);
    }
  }

  Future<bool> updateExtension(MatchedExtensionRecord record) async {
    final target = record.availableSource ?? record.installedSource;
    if (target == null) return false;
    if (busyExtensionKeys.contains(record.stableKey)) return false;
    busyExtensionKeys.add(record.stableKey);
    final oldVer = record.installedVersion ?? '?';
    final newVer = record.latestVersion ?? 'latest';
    try {
      final manager = getSourceManager(record.installedSource ?? target);
      await manager.updateSource(target);
      await sourceController.refreshSourceState(
        record.installedSource ?? target,
        fallbackType: ItemType.manga,
      );
      await sourceController.checkForUpdates();
      _rebuildReportAfterAction(
        trigger: 'update',
        actionChanges: [
          HistoryChangeItem(
            kind: 'ext_updated',
            title: 'Updated: ${record.name}',
            detail: 'v$oldVer → v$newVer',
            url: record.baseUrl,
            sourceId: record.curatedSourceId?.id,
          ),
        ],
      );
      snackBar('Updated ${record.name} (v$oldVer → v$newVer)');
      return true;
    } catch (e) {
      Logger.e('ExtensionChecker: update failed for ${record.name}: $e');
      errorSnackBar('Failed to update ${record.name}: $e');
      return false;
    } finally {
      busyExtensionKeys.remove(record.stableKey);
    }
  }

  Future<bool> syncExtensionUrl(
    MatchedExtensionRecord record,
    String targetUrl,
  ) async {
    final target = record.installedSource;
    if (target == null) return false;
    final normalizedTarget = normalizeBaseUrlOrigin(targetUrl);
    if (normalizedTarget == null) {
      errorSnackBar('Invalid URL: $targetUrl');
      return false;
    }
    if (busyExtensionKeys.contains(record.stableKey)) return false;
    busyExtensionKeys.add(record.stableKey);
    final oldHost =
        Uri.tryParse(record.baseUrl ?? '')?.host ?? (record.baseUrl ?? '?');
    final newHost = Uri.tryParse(normalizedTarget)?.host ?? normalizedTarget;
    try {
      final prefs = await target.methods.getPreference();
      final resolved = resolveUrlPreferenceUpdate(prefs, normalizedTarget);
      if (resolved == null) {
        errorSnackBar(
          '${record.name} does not expose a Custom Base URL setting — check for a repo update instead.',
        );
        return false;
      }

      final saved =
          await target.methods.setPreference(resolved.pref, resolved.valueToSave);
      if (!saved) {
        errorSnackBar('Failed to save URL for ${record.name}');
        return false;
      }

      await sourceController.syncSourceBaseUrl(target, reloadJar: true);
      _rebuildReportAfterAction(
        trigger: 'url_sync',
        actionChanges: [
          HistoryChangeItem(
            kind: 'ext_url_updated',
            title: 'Updated URL: ${record.name}',
            detail: '$oldHost → $newHost',
            url: normalizedTarget,
            sourceId: record.curatedSourceId?.id,
          ),
        ],
      );
      snackBar('Updated ${record.name} URL to $newHost');
      return true;
    } catch (e) {
      Logger.e('ExtensionChecker: URL sync failed for ${record.name}: $e');
      errorSnackBar('Failed to update URL for ${record.name}: $e');
      return false;
    } finally {
      busyExtensionKeys.remove(record.stableKey);
    }
  }

  Future<bool> uninstallExtension(MatchedExtensionRecord record) async {
    final target = record.installedSource;
    if (target == null) return false;
    if (busyExtensionKeys.contains(record.stableKey)) return false;
    busyExtensionKeys.add(record.stableKey);
    try {
      await target.uninstall();
      await sourceController.refreshSourceState(
        target,
        fallbackType: ItemType.manga,
      );
      await sourceController.checkForUpdates();
      _rebuildReportAfterAction(
        trigger: 'uninstall',
        actionChanges: [
          HistoryChangeItem(
            kind: 'ext_uninstalled',
            title: 'Uninstalled: ${record.name}',
            detail: record.installedVersion != null
                ? 'was v${record.installedVersion}'
                : (record.pkgName ?? record.stableKey),
            url: record.baseUrl,
            sourceId: record.curatedSourceId?.id,
          ),
        ],
      );
      snackBar('Uninstalled ${record.name}');
      return true;
    } catch (e) {
      Logger.e('ExtensionChecker: uninstall failed for ${record.name}: $e');
      errorSnackBar('Failed to uninstall ${record.name}: $e');
      return false;
    } finally {
      busyExtensionKeys.remove(record.stableKey);
    }
  }

  Future<void> updateAll() async {
    final current = report.value;
    if (current == null || current.updates.isEmpty || isBulkUpdating.value) {
      return;
    }
    final queue = List<MatchedExtensionRecord>.from(current.updates);
    isBulkUpdating.value = true;
    final changes = <HistoryChangeItem>[];
    int succeeded = 0;

    try {
      for (var i = 0; i < queue.length; i++) {
        final item = queue[i];
        bulkProgress.value =
            'Updating ${i + 1}/${queue.length}: ${item.name}…';
        final target = item.availableSource ?? item.installedSource;
        if (target == null) continue;
        busyExtensionKeys.add(item.stableKey);
        try {
          final manager = getSourceManager(item.installedSource ?? target);
          await manager.updateSource(target);
          succeeded++;
          changes.add(
            HistoryChangeItem(
              kind: 'ext_updated',
              title: 'Updated: ${item.name}',
              detail:
                  'v${item.installedVersion ?? '?'} → v${item.latestVersion ?? 'latest'}',
              url: item.baseUrl,
              sourceId: item.curatedSourceId?.id,
            ),
          );
        } catch (e) {
          Logger.e('ExtensionChecker: bulk update error for ${item.name}: $e');
        } finally {
          busyExtensionKeys.remove(item.stableKey);
        }
      }

      if (queue.isNotEmpty) {
        final sample = queue.first.installedSource ?? queue.first.availableSource;
        if (sample != null) {
          await sourceController.refreshSourceState(
            sample,
            fallbackType: ItemType.manga,
          );
        }
      }
      await sourceController.checkForUpdates();
      _rebuildReportAfterAction(trigger: 'update_all', actionChanges: changes);
      snackBar('Updated $succeeded of ${queue.length} extensions');
    } finally {
      isBulkUpdating.value = false;
      bulkProgress.value = '';
    }
  }

  Future<void> installMissingExtensions(
    List<MatchedExtensionRecord> targets,
  ) async {
    if (targets.isEmpty || isBulkUpdating.value) return;
    isBulkUpdating.value = true;
    final changes = <HistoryChangeItem>[];
    int succeeded = 0;

    try {
      for (var i = 0; i < targets.length; i++) {
        final item = targets[i];
        final source = item.availableSource;
        if (source == null || item.isInstalled) continue;
        bulkProgress.value =
            'Installing ${i + 1}/${targets.length}: ${item.name}…';
        busyExtensionKeys.add(item.stableKey);
        try {
          await source.install();
          succeeded++;
          changes.add(
            HistoryChangeItem(
              kind: 'ext_installed',
              title: 'Installed: ${item.name}',
              detail: item.latestVersion != null
                  ? 'v${item.latestVersion}'
                  : (item.pkgName ?? item.stableKey),
              url: item.baseUrl,
              sourceId: item.curatedSourceId?.id,
            ),
          );
        } catch (e) {
          Logger.e('ExtensionChecker: bulk install error for ${item.name}: $e');
        } finally {
          busyExtensionKeys.remove(item.stableKey);
        }
      }

      final sample = targets.firstWhereOrNull((t) => t.availableSource != null)
          ?.availableSource;
      if (sample != null) {
        await sourceController.refreshSourceState(
          sample,
          fallbackType: ItemType.manga,
        );
      }
      await sourceController.checkForUpdates();
      _rebuildReportAfterAction(trigger: 'install_all', actionChanges: changes);
      snackBar('Installed $succeeded of ${targets.length} extensions');
    } finally {
      isBulkUpdating.value = false;
      bulkProgress.value = '';
    }
  }

  Future<void> loadUpstreamCommitHistory({bool force = false}) async {
    if (isLoadingUpstream.value) return;
    if (!force && upstreamCommits.isNotEmpty) return;

    isLoadingUpstream.value = true;
    upstreamError.value = null;

    try {
      final targets = <({String slug, String label, String? path, bool isFmhy})>[
        (
          slug: 'fmhy/edit',
          label: 'FMHY Reading (Manga)',
          path: 'docs/reading.md',
          isFmhy: true,
        ),
        (
          slug: 'fmhy/edit',
          label: 'FMHY Non-English (Manga & 読書)',
          path: 'docs/non-english.md',
          isFmhy: true,
        ),
        (
          slug: 'wotakumoe/Wotaku',
          label: 'Wotaku Wiki (Websites)',
          path: 'src/content/websites.md',
          isFmhy: false,
        ),
      ];

      final seenSlugs = <String>{'fmhy/edit', 'wotakumoe/wotaku'};
      for (final slug in _extractConfiguredGitHubRepoSlugs()) {
        if (seenSlugs.add(slug.toLowerCase())) {
          targets.add((slug: slug, label: slug, path: null, isFmhy: false));
        }
      }

      final fetched = await Future.wait(
        targets.take(8).map((t) => _fetchRepoCommits(t)),
      );
      final combined = fetched.expand((list) => list).toList()
        ..sort((a, b) => b.date.compareTo(a.date));
      upstreamCommits.assignAll(combined);
    } catch (e) {
      upstreamError.value = e.toString();
    } finally {
      isLoadingUpstream.value = false;
    }
  }

  Future<String?> fetchFmhyCommitMangaDiff(String sha) async {
    if (fmhyDiffCache.containsKey(sha)) return fmhyDiffCache[sha];
    if (loadingDiffShas.contains(sha)) return null;
    loadingDiffShas.add(sha);

    try {
      final uri = Uri.https('api.github.com', '/repos/fmhy/edit/commits/$sha');
      final res = await http
          .get(uri, headers: _githubHeaders())
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        final msg = 'GitHub returned HTTP ${res.statusCode}';
        fmhyDiffCache[sha] = msg;
        return msg;
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) return null;
      final files = decoded['files'];
      if (files is! List) return null;
      for (final file in files.whereType<Map>()) {
        final filename = file['filename']?.toString() ?? '';
        if (filename == 'docs/reading.md' || filename == 'docs/non-english.md') {
          final patch = file['patch']?.toString() ?? '';
          final extracted = _extractMangaLinesFromPatch(patch);
          fmhyDiffCache[sha] = extracted;
          return extracted;
        }
      }
      const fallback = 'No diff lines found for FMHY reading/non-english docs in this commit.';
      fmhyDiffCache[sha] = fallback;
      return fallback;
    } catch (e) {
      final msg = 'Failed to fetch diff: $e';
      fmhyDiffCache[sha] = msg;
      return msg;
    } finally {
      loadingDiffShas.remove(sha);
    }
  }

  String _extractMangaLinesFromPatch(String patch) {
    if (patch.trim().isEmpty) return 'Empty diff patch.';
    final lines = patch.split('\n');
    final interesting = <String>[];
    bool inMangaHunk = false;
    for (final line in lines) {
      if (line.startsWith('@@')) {
        inMangaHunk = line.toLowerCase().contains('manga');
        if (inMangaHunk) interesting.add(line);
        continue;
      }
      if (line.contains('## ▷ Manga') || line.contains('## Manga')) {
        inMangaHunk = true;
      } else if (inMangaHunk &&
          RegExp(r'^[ +-]?#{2,3}\s+').hasMatch(line) &&
          !line.toLowerCase().contains('manga')) {
        inMangaHunk = false;
      }

      if (inMangaHunk && (line.startsWith('+') || line.startsWith('-'))) {
        interesting.add(line);
      }
    }

    if (interesting.isEmpty) {
      // Fallback: show any starred or manga-related additions/deletions in the reading.md patch.
      for (final line in lines) {
        if ((line.startsWith('+') || line.startsWith('-')) &&
            (line.contains('⭐') || line.toLowerCase().contains('manga'))) {
          interesting.add(line);
        }
      }
    }

    if (interesting.isEmpty) {
      return 'This commit updated other sections of docs/reading.md (no # Manga changes).';
    }
    return interesting.take(60).join('\n');
  }

  /// Handles `anymex://extensions/{checker,install,update,uninstall,update-all}`
  /// deep links (e.g. triggered from Better Koharu).
  Future<void> handleDeepLinkAction(
    Uri uri, {
    required void Function() openCheckerScreen,
  }) async {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    String action = 'checker';
    if (uri.host.toLowerCase() == 'extensions') {
      action = segments.isNotEmpty ? segments.first.toLowerCase() : 'checker';
    } else if (segments.length >= 2 && segments.first.toLowerCase() == 'extensions') {
      action = segments[1].toLowerCase();
    }

    final pkg = (uri.queryParameters['pkg'] ?? '').trim();

    openCheckerScreen();
    final checked = await runCheck(refreshRepos: true);
    if (checked == null) return;

    if (action == 'update-all') {
      await updateAll();
      return;
    }

    if (pkg.isEmpty) return;

    MatchedExtensionRecord? findByPkg(String targetPkg) {
      final lower = targetPkg.toLowerCase();
      for (final u in checked.updates) {
        if ((u.pkgName ?? '').toLowerCase() == lower ||
            u.stableKey.toLowerCase() == lower) {
          return u;
        }
      }
      for (final s in checked.curatedResults) {
        for (final m in s.matches) {
          if ((m.pkgName ?? '').toLowerCase() == lower ||
              m.stableKey.toLowerCase() == lower) {
            return m;
          }
        }
      }
      for (final u in checked.unlisted) {
        if ((u.extension.pkgName ?? '').toLowerCase() == lower ||
            u.extension.stableKey.toLowerCase() == lower) {
          return u.extension;
        }
      }
      for (final r in checked.removed) {
        final ext = r.extension;
        if (ext != null &&
            ((ext.pkgName ?? '').toLowerCase() == lower ||
                ext.stableKey.toLowerCase() == lower)) {
          return ext;
        }
      }
      return null;
    }

    final match = findByPkg(pkg);
    if (match == null) {
      errorSnackBar('Extension "$pkg" was not found in configured repos.');
      return;
    }

    switch (action) {
      case 'install':
        if (!match.isInstalled) {
          await installExtension(match);
        } else if (match.hasUpdate) {
          await updateExtension(match);
        }
        return;
      case 'update':
        if (match.isInstalled && !match.hasUpdate) {
          snackBar(
            '${match.name} is already up to date'
            '${match.installedVersion != null ? ' (v${match.installedVersion})' : ''}',
          );
          return;
        }
        await updateExtension(match);
        return;
      case 'uninstall':
        if (match.isInstalled) {
          await uninstallExtension(match);
        }
        return;
    }
  }

  Future<
      ({
        List<CuratedSiteEntry> entries,
        Map<CuratedSourceId, String> errors,
      })> _fetchAllCuratedLists() async {
    final errors = <CuratedSourceId, String>{};

    Future<String> getText(String url) async {
      final res = await http
          .get(Uri.parse(url), headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        throw HttpException('HTTP ${res.statusCode} fetching $url');
      }
      return utf8.decode(res.bodyBytes, allowMalformed: true);
    }

    // Fetch all curated indexes in parallel.
    Map<String, dynamic> mainJson = const {};
    String? emMangaHtml;
    String? emManhwaHtml;
    List<CuratedSiteEntry> fmhyEntries = const [];
    List<CuratedSiteEntry> fmhyNonEnglishMangaEntries = const [];
    List<CuratedSiteEntry> fmhyNonEnglishJpEntries = const [];
    List<CuratedSiteEntry> clarasGuideEntries = const [];
    List<CuratedSiteEntry> wotakuEntries = const [];
    List<CuratedSiteEntry> justIndexEntries = const [];

    await Future.wait([
      () async {
        try {
          final body =
              await getText('https://everythingmoe.com/data/cache/main.json');
          final decoded = jsonDecode(body);
          if (decoded is Map) {
            mainJson = Map<String, dynamic>.from(decoded);
          }
        } catch (e) {
          Logger.w('ExtensionChecker: EverythingMoe main.json failed: $e');
        }
      }(),
      () async {
        try {
          emMangaHtml =
              await getText('https://everythingmoe.com/section/manga?filter=Raws');
        } catch (e) {
          errors[CuratedSourceId.everythingMoeMangaRaws] = e.toString();
        }
      }(),
      () async {
        try {
          emManhwaHtml = await getText(
            'https://everythingmoe.com/section/manhwa?filter=Raws',
          );
        } catch (e) {
          errors[CuratedSourceId.everythingMoeManhwaRaws] = e.toString();
        }
      }(),
      () async {
        try {
          final md = await getText(
            'https://raw.githubusercontent.com/fmhy/edit/main/docs/reading.md',
          );
          fmhyEntries = parseFmhyMangaMarkdown(md);
          if (fmhyEntries.isEmpty) {
            throw const FormatException('No starred entries parsed from FMHY markdown');
          }
        } catch (mdError) {
          try {
            final html = await getText('https://fmhy.pages.dev/reading');
            fmhyEntries = parseFmhyMangaHtml(html);
            if (fmhyEntries.isEmpty) {
              errors[CuratedSourceId.fmhyMangaStars] = mdError.toString();
            }
          } catch (htmlError) {
            errors[CuratedSourceId.fmhyMangaStars] =
                'Markdown: $mdError | HTML: $htmlError';
          }
        }
      }(),
      () async {
        try {
          final md = await getText(
            'https://raw.githubusercontent.com/fmhy/edit/main/docs/non-english.md',
          );
          fmhyNonEnglishMangaEntries = parseFmhySectionMarkdown(
            markdown: md,
            targetHeading: 'Manga',
            sourceId: CuratedSourceId.fmhyNonEnglishManga,
          );
          fmhyNonEnglishJpEntries = parseFmhySectionMarkdown(
            markdown: md,
            targetHeading: 'Reading / 読書',
            sourceId: CuratedSourceId.fmhyNonEnglishJapaneseReading,
          );
          if (fmhyNonEnglishMangaEntries.isEmpty ||
              fmhyNonEnglishJpEntries.isEmpty) {
            final html = await getText('https://fmhy.pages.dev/non-english');
            if (fmhyNonEnglishMangaEntries.isEmpty) {
              fmhyNonEnglishMangaEntries = parseFmhySectionHtml(
                html: html,
                headingIds: const ['manga'],
                sourceId: CuratedSourceId.fmhyNonEnglishManga,
              );
            }
            if (fmhyNonEnglishJpEntries.isEmpty) {
              fmhyNonEnglishJpEntries = parseFmhySectionHtml(
                html: html,
                headingIds: const ['reading-読書', 'reading-%E8%AA%AD%E6%9B%B8'],
                sourceId: CuratedSourceId.fmhyNonEnglishJapaneseReading,
              );
            }
          }
        } catch (mdError) {
          try {
            final html = await getText('https://fmhy.pages.dev/non-english');
            fmhyNonEnglishMangaEntries = parseFmhySectionHtml(
              html: html,
              headingIds: const ['manga'],
              sourceId: CuratedSourceId.fmhyNonEnglishManga,
            );
            fmhyNonEnglishJpEntries = parseFmhySectionHtml(
              html: html,
              headingIds: const ['reading-読書', 'reading-%E8%AA%AD%E6%9B%B8'],
              sourceId: CuratedSourceId.fmhyNonEnglishJapaneseReading,
            );
          } catch (htmlError) {
            final msg = 'Markdown: $mdError | HTML: $htmlError';
            errors[CuratedSourceId.fmhyNonEnglishManga] = msg;
            errors[CuratedSourceId.fmhyNonEnglishJapaneseReading] = msg;
          }
        }
        if (fmhyNonEnglishMangaEntries.isEmpty &&
            !errors.containsKey(CuratedSourceId.fmhyNonEnglishManga)) {
          errors[CuratedSourceId.fmhyNonEnglishManga] =
              'No entries parsed from FMHY non-english #manga';
        }
        if (fmhyNonEnglishJpEntries.isEmpty &&
            !errors.containsKey(CuratedSourceId.fmhyNonEnglishJapaneseReading)) {
          errors[CuratedSourceId.fmhyNonEnglishJapaneseReading] =
              'No entries parsed from FMHY non-english #reading-読書';
        }
      }(),
      () async {
        try {
          final html = await getText(
            'https://clarasguide.valeena.workers.dev/Guides/rawmangaz/',
          );
          clarasGuideEntries = parseClarasGuideRawMangazHtml(html);
          if (clarasGuideEntries.isEmpty) {
            errors[CuratedSourceId.clarasGuideRawMangaz] =
                "No entries parsed from Clara's Guide rawmangaz";
          }
        } catch (e) {
          errors[CuratedSourceId.clarasGuideRawMangaz] = e.toString();
        }
      }(),
      () async {
        try {
          final md = await getText(
            'https://raw.githubusercontent.com/wotakumoe/Wotaku/main/src/content/websites.md',
          );
          wotakuEntries = parseWotakuMangaMarkdown(md);
          if (wotakuEntries.isEmpty) {
            throw const FormatException('No entries parsed from Wotaku markdown');
          }
        } catch (mdError) {
          try {
            final html = await getText('https://wotaku.wiki/websites');
            wotakuEntries = parseWotakuMangaHtml(html);
            if (wotakuEntries.isEmpty) {
              errors[CuratedSourceId.wotakuManga] = mdError.toString();
            }
          } catch (htmlError) {
            errors[CuratedSourceId.wotakuManga] =
                'Markdown: $mdError | HTML: $htmlError';
          }
        }
      }(),
      () async {
        try {
          final html = await getText('https://justindex.cc/section/manga');
          justIndexEntries = parseJustIndexMangaHtml(html);
          if (justIndexEntries.isEmpty) {
            errors[CuratedSourceId.justIndexManga] =
                'No entries parsed from JustIndex /section/manga';
          }
        } catch (e) {
          errors[CuratedSourceId.justIndexManga] = e.toString();
        }
      }(),
    ]);

    final entries = <CuratedSiteEntry>[];
    if (emMangaHtml != null) {
      entries.addAll(
        parseEverythingMoeSection(
          html: emMangaHtml!,
          mainJson: mainJson,
          sourceId: CuratedSourceId.everythingMoeMangaRaws,
          filterTag: 'Raws',
        ),
      );
    }
    if (emManhwaHtml != null) {
      entries.addAll(
        parseEverythingMoeSection(
          html: emManhwaHtml!,
          mainJson: mainJson,
          sourceId: CuratedSourceId.everythingMoeManhwaRaws,
          filterTag: 'Raws',
        ),
      );
    }
    entries.addAll(fmhyEntries);
    entries.addAll(fmhyNonEnglishMangaEntries);
    entries.addAll(fmhyNonEnglishJpEntries);
    entries.addAll(clarasGuideEntries);
    entries.addAll(wotakuEntries);
    entries.addAll(justIndexEntries);

    return (entries: entries, errors: errors);
  }

  List<String> _extractConfiguredGitHubRepoSlugs() {
    final slugs = <String>[];
    final seen = <String>{};

    void addUrl(String? rawUrl) {
      if (rawUrl == null || rawUrl.trim().isEmpty) return;
      final uri = Uri.tryParse(rawUrl.trim());
      if (uri == null) return;
      final host = uri.host.toLowerCase();
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      String? slug;
      if ((host == 'raw.githubusercontent.com' || host == 'github.com') &&
          segs.length >= 2) {
        slug = '${segs[0]}/${segs[1]}';
      } else if (host == 'cdn.jsdelivr.net' &&
          segs.length >= 3 &&
          segs[0] == 'gh') {
        slug = '${segs[1]}/${segs[2].split('@').first}';
      }
      if (slug != null && seen.add(slug.toLowerCase())) {
        slugs.add(slug);
      }
    }

    if (Get.isRegistered<ExtensionManager>()) {
      final em = Get.find<ExtensionManager>();
      for (final m in em.managers) {
        if (!m.supportsManga) continue;
        for (final repo in m.getReposRx(ItemType.manga).value) {
          addUrl(repo.url);
        }
      }
    }
    for (final s in sourceController.installedMangaExtensions) {
      addUrl(s.repo);
    }
    return slugs;
  }

  Map<String, String> _githubHeaders() => const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'BetterAnymeX-ExtensionChecker/1.0',
      };

  Future<List<UpstreamCommitRecord>> _fetchRepoCommits(
    ({String slug, String label, String? path, bool isFmhy}) target,
  ) async {
    try {
      final params = <String, String>{'per_page': '8'};
      if (target.path != null) {
        params['path'] = target.path!;
      }
      final uri = Uri.https(
        'api.github.com',
        '/repos/${target.slug}/commits',
        params,
      );
      final res = await http
          .get(uri, headers: _githubHeaders())
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        Logger.w(
          'ExtensionChecker: GitHub commits HTTP ${res.statusCode} for ${target.slug}',
        );
        return const [];
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! List) return const [];
      final out = <UpstreamCommitRecord>[];
      for (final item in decoded.whereType<Map>()) {
        final sha = item['sha']?.toString() ?? '';
        if (sha.isEmpty) continue;
        final commit = item['commit'] is Map
            ? Map<String, dynamic>.from(item['commit'] as Map)
            : const <String, dynamic>{};
        final authorMap = commit['author'] is Map
            ? Map<String, dynamic>.from(commit['author'] as Map)
            : const <String, dynamic>{};
        final message = (commit['message']?.toString() ?? '').split('\n').first;
        out.add(
          UpstreamCommitRecord(
            repoSlug: target.slug,
            label: target.label,
            sha: sha,
            shortSha: sha.length > 7 ? sha.substring(0, 7) : sha,
            message: message,
            author: authorMap['name']?.toString() ?? 'unknown',
            date: authorMap['date']?.toString() ?? '',
            htmlUrl: item['html_url']?.toString() ??
                'https://github.com/${target.slug}/commit/$sha',
            isFmhy: target.isFmhy,
          ),
        );
      }
      return out;
    } catch (e) {
      Logger.w('ExtensionChecker: failed fetching commits for ${target.slug}: $e');
      return const [];
    }
  }

  String _summarizeChanges(
    List<HistoryChangeItem> changes,
    ExtensionCheckerReport report,
  ) {
    if (changes.isEmpty) {
      return '${report.totalCuratedSites} sites checked · ${report.updates.length} updates';
    }
    if (changes.length == 1) {
      return '${changes.first.title} (${changes.first.detail})';
    }
    final counts = <String, int>{};
    for (final c in changes) {
      counts[c.kind] = (counts[c.kind] ?? 0) + 1;
    }
    final parts = <String>[];
    void addPart(String key, String label) {
      final n = counts[key] ?? 0;
      if (n > 0) parts.add('$n $label');
    }

    addPart('site_added', 'added');
    addPart('site_removed', 'removed');
    addPart('site_domain_changed', 'domain changed');
    addPart('mirror_added', 'mirrors added');
    addPart('mirror_removed', 'mirrors removed');
    addPart('ext_installed', 'installed');
    addPart('ext_updated', 'updated');
    addPart('ext_uninstalled', 'uninstalled');
    addPart('ext_update_detected', 'new versions');
    return parts.isEmpty ? '${changes.length} changes' : parts.join(' · ');
  }
}
