import 'package:anymex/screens/search/widgets/search_view_kit.dart';
import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:anymex/services/extensions/extension_checker_service.dart';
import 'package:anymex/utils/extension_matching.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubExtension extends Extension {
  @override
  String get id => 'stub-ext';

  @override
  String get name => 'Stub';

  @override
  String get icon => '';

  @override
  void saveCachedInstalled(ItemType type, List<Source> sources) {}

  @override
  SourceMethods createSourceMethods(Source source) =>
      throw UnimplementedError();

  @override
  Future<void> addRepo(String repoUrl, ItemType type) async {}

  @override
  Future<void> fetchAnimeExtensions() async {}

  @override
  Future<void> fetchInstalledAnimeExtensions() async {}

  @override
  Future<void> fetchInstalledMangaExtensions() async {}

  @override
  Future<void> fetchInstalledNovelExtensions() async {}

  @override
  Future<void> fetchMangaExtensions() async {}

  @override
  Future<void> fetchNovelExtensions() async {}

  @override
  Future<void> installSource(Source source) async {}

  @override
  Future<void> removeRepo(String repoUrl, ItemType type) async {}

  @override
  Future<void> uninstallSource(Source source) async {}

  @override
  Future<void> updateSource(Source source) async {}
}

void main() {
  group('Multi-repo merge & highest-version resolution', () {
    test(
      'mergeRawAvailableSources preserves newer repo when older mirror repo is added',
      () {
        const keiyoushiRepo =
            'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb';
        const olderMirrorRepo =
            'https://raw.githubusercontent.com/FelipeGFA/extensoes/refs/heads/repo/index.pb';

        final keiyoushiBlacktoon = ASource(
          id: '7080800841003944426',
          name: 'BlackToon',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          version: '1.6.4',
          baseUrl: 'https://001.blacktoon573.com',
          apkName:
              'https://github.com/keiyoushi/extensions/releases/download/tag/tachiyomi-ko.blacktoon-v1.6.4.apk',
          repo: keiyoushiRepo,
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        final olderMirrorBlacktoon = ASource(
          id: '7080800841003944426',
          name: 'BlackToon',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          version: '1.4.1',
          baseUrl: 'https://blacktoon.me',
          apkName:
              'https://github.com/FelipeGFA/extensoes/releases/download/tag/tachiyomi-ko.blacktoon-v1.4.1.apk',
          repo: olderMirrorRepo,
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        final merged = DesktopAniyomiExtensions.mergeRawAvailableSources(
          [keiyoushiBlacktoon],
          [olderMirrorBlacktoon],
        );

        expect(merged.length, 2);
        final best = DesktopAniyomiExtensions.pickHighestVersionRepoMatch(
          merged.whereType<ASource>(),
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          requireApkUrl: true,
        );
        expect(best, isNotNull);
        expect(best!.version, '1.6.4');
        expect(best.repo, keiyoushiRepo);
        expect(best.baseUrl, 'https://001.blacktoon573.com');
      },
    );

    test(
      'ExtensionRepoLookup and buildAvailableExtensionEntries prefer highest-version repo & baseUrl regardless of order',
      () {
        const olderRepo =
            'https://raw.githubusercontent.com/FelipeGFA/extensoes/refs/heads/repo/index.pb';
        const newerRepo =
            'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb';

        final olderAvail = ASource(
          id: '7080800841003944426',
          name: 'BlackToon',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          lang: 'ko',
          version: '1.4.1',
          baseUrl: 'https://blacktoon.me',
          repo: olderRepo,
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        final newerAvail = ASource(
          id: '7080800841003944426',
          name: 'BlackToon',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          lang: 'ko',
          version: '1.6.4',
          baseUrl: 'https://001.blacktoon573.com',
          repo: newerRepo,
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        final installedNoRepo = ASource(
          id: '7080800841003944426',
          name: '블랙툰',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          lang: 'ko',
          version: '1.6.3',
          baseUrl: '',
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        // Older mirror intentionally listed BEFORE newer upstream repo.
        final lookup = ExtensionRepoLookup([olderAvail, newerAvail]);
        expect(lookup.resolveRepoUrl(installedNoRepo), newerRepo);
        expect(lookup.resolveBaseUrl(installedNoRepo), 'https://001.blacktoon573.com');

        final entries = buildAvailableExtensionEntries(
          installedSources: [installedNoRepo],
          filteredAvailable: [olderAvail, newerAvail],
          filteredInstalled: [installedNoRepo],
          resolveRepoUrl: lookup.resolveRepoUrl,
          resolveBaseUrl: lookup.resolveBaseUrl,
        );

        expect(entries.length, 1);
        expect(entries.first.isInstalled, isTrue);
        expect(entries.first.resolvedRepoUrl, newerRepo);
        expect(entries.first.resolvedBaseUrl, 'https://001.blacktoon573.com');
      },
    );

    test('Extension repo refresh cooldown is short and no-cache headers are set', () {
      expect(
        Extension.defaultRepoRefreshCooldown.inMinutes,
        lessThanOrEqualTo(30),
      );
      expect(
        Extension.repoNoCacheHeaders['Cache-Control'],
        contains('no-cache'),
      );
    });
  });

  group('Live baseUrl sync on installed extensions', () {
    test('Extension.updateInstalledSourceBaseUrl mutates and notifies Rx', () {
      final ext = _StubExtension();
      final source = ASource(
        id: '7080800841003944426',
        name: '블랙툰',
        baseUrl: 'https://blacktoon426.com',
        itemType: ItemType.manga,
      );
      ext.getInstalledRx(ItemType.manga).value = [source];

      var notifications = 0;
      final sub = ext.getInstalledRx(ItemType.manga).listen((_) {
        notifications++;
      });
      addTearDown(sub.cancel);

      final changed = ext.updateInstalledSourceBaseUrl(
        '7080800841003944426',
        ItemType.manga,
        'https://001.blacktoon573.com',
      );

      expect(changed, isTrue);
      expect(
        ext.getInstalledRx(ItemType.manga).value.first.baseUrl,
        'https://001.blacktoon573.com',
      );
      expect(notifications, greaterThanOrEqualTo(1));
    });
  });

  group('Extension Checker URL ranking & preference resolution', () {
    test(
      'rankCandidateSiteUrlsForExtension prioritizes matching rotating domain over hub domain',
      () {
        const entry = CuratedSiteEntry(
          id: 'everythingmoe_manhwa_raws:blacktoon',
          sourceId: CuratedSourceId.everythingMoeManhwaRaws,
          slug: 'blacktoon',
          name: 'Blacktoon',
          primaryUrl: 'https://blackurls.com/',
          mirrors: [
            CuratedMirrorLink(label: 'club', url: 'https://blacktoonclub.com/'),
            CuratedMirrorLink(
              label: '573',
              url: 'https://001.blacktoon573.com/',
            ),
            CuratedMirrorLink(
              label: '426',
              url: 'https://blacktoon426.com/',
              retired: true,
            ),
          ],
        );

        final ranked = rankCandidateSiteUrlsForExtension(
          currentBaseUrl: 'https://blacktoon426.com',
          entry: entry,
        );

        expect(ranked.map((e) => e.url).toList(), [
          'https://001.blacktoon573.com',
          'https://blacktoonclub.com',
          'https://blackurls.com',
        ]);
      },
    );

    test('resolveUrlPreferenceUpdate finds overrideBaseUrl EditTextPreference', () {
      final prefs = [
        SourcePreference.fromAniyomiDesktopJson({
          'key': 'overrideBaseUrl',
          'title': 'Custom Base URL',
          'summary': 'https://blacktoon426.com',
          'type': 'text',
          'value': 'https://blacktoon426.com',
        }),
      ];

      final resolved = resolveUrlPreferenceUpdate(
        prefs,
        'https://001.blacktoon573.com/webtoon',
      );
      expect(resolved, isNotNull);
      expect(resolved!.pref.key, 'overrideBaseUrl');
      expect(resolved.valueToSave, 'https://001.blacktoon573.com');
    });

    test('resolveUrlPreferenceUpdate falls back to mirror ListPreference', () {
      final prefs = [
        SourcePreference.fromAniyomiDesktopJson({
          'key': 'preferred_mirror',
          'title': 'Mirror',
          'type': 'list',
          'value': '0',
          'entries': ['https://009.toonkor.net', 'https://020.toonkor.net'],
          'entryValues': ['0', '1'],
        }),
      ];

      final resolved = resolveUrlPreferenceUpdate(
        prefs,
        'https://020.toonkor.net/',
      );
      expect(resolved, isNotNull);
      expect(resolved!.pref.key, 'preferred_mirror');
      expect(resolved.valueToSave, '1');
    });
  });

  group('Search error classification for dead/rotated extension domains', () {
    test('classifies bare hostname UnknownHostException as offline', () {
      final info = classifySourceSearchError(Exception('blacktoon426.com'));
      expect(info.kind, SourceSearchErrorKind.offline);
      expect(info.message, contains('blacktoon426.com'));
    });

    test('classifies TLS hostname verification mismatch as offline', () {
      final info = classifySourceSearchError(
        Exception(
          'Hostname sbxh9.com not verified: certificate: sha256/abc DN: CN=*.azureedge.net',
        ),
      );
      expect(info.kind, SourceSearchErrorKind.offline);
      expect(info.badgeLabel, 'Unavailable');
    });
  });
}
