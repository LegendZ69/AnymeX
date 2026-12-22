import 'dart:convert';
import 'dart:io';

import 'package:anymex/services/extensions/curated_lists_parser.dart';
import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:anymex/services/extensions/extension_matcher_engine.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('CuratedListsParser', () {
    test('parses EverythingMoe Raws only with active and retired mirrors', () {
      const html = '''
      <div data-rank="28" data-filter="Licensed, Official Rips" class="section-item">
        28. <a href="/s/manta" data-link="https://manta.net/">Manta</a>
      </div>
      <div data-rank="33" data-filter="Raws" class="section-item">
        33. <a href="/s/nicelink22" data-link="https://a15c.com/"><img src="https://static.everythingmoe.com/icons/nicelink22.png"> nicelink (wolftoon)</a>
        <span class="addtag">RAW</span>
      </div>
      <div data-rank="36" data-filter="Raws" class="section-item">
        36. <a href="/s/pandatoons" data-link="https://pandatoons.com/">PandaToons</a>
        <span class="addtag newtag">NEW</span>
      </div>
      ''';

      final mainJson = <String, dynamic>{
        'nicelink22': {
          'positive': 'Provides raw Manhwa#Large library',
          'info': 'note: also provides JP manga translated into korean',
          'altlink':
              '999<<https://wfwf999.com#Telegram<<https://t.me/s/wfwf_999#acloud15<<https://acloud15.com/',
          'ex-altlink': 'wfwf<<https://wfwf353.com/ing',
        },
        'pandatoons': {
          'positive': 'Provides raw Manhwa',
          'negative': 'Small library',
        },
      };

      final entries = parseEverythingMoeSection(
        html: html,
        mainJson: mainJson,
        sourceId: CuratedSourceId.everythingMoeManhwaRaws,
      );

      expect(entries.length, 2);
      expect(entries[0].slug, 'nicelink22');
      expect(entries[0].name, 'nicelink (wolftoon)');
      expect(entries[0].primaryUrl, 'https://a15c.com/');
      expect(entries[0].activeMirrors.map((m) => m.url), [
        'https://wfwf999.com',
        'https://acloud15.com/',
      ]);
      expect(entries[0].retiredMirrors.map((m) => m.url), [
        'https://wfwf353.com/ing',
      ]);
      expect(entries[0].communityLinks.map((m) => m.label), ['Telegram']);
      expect(entries[1].isNew, isTrue);
    });

    test('parses FMHY # Manga markdown keeping only starred entries and mirrors',
        () {
      const md = '''
## ▷ Books
* ⭐ **[Anna's Archive](https://annas-archive.org/)**

## ▷ Manga

* 🌐 **[Wotaku](https://wotaku.wiki/websites#manga)** - Manga Site Index
* ⭐ **[Kagane](https://kagane.org/)**
* ⭐ **[MangaDot](https://mangadot.net/)**, [2](https://mangadot.to/) / [Matrix](https://fuckdm.ca/)
* ⭐ **[\u2060Comix](https://comix.li/)**, [2](https://comix.st/), [3](https://comix.ws/) / [Mirrors](https://mycomix.info/) / [Discord](https://discord.com/invite/abc)
* ⭐ **[Nyaa Manga / LNs](https://nyaa.si/?f=0&c=3_0&q=)** - Torrents
* [MangaFire](https://mangafire.to/)

## ▷ Comics
* ⭐ **[GetComics](https://getcomics.org/)**
''';

      final entries = parseFmhyMangaMarkdown(md);
      expect(entries.map((e) => e.name).toList(), [
        'Kagane',
        'MangaDot',
        'Comix',
        'Nyaa Manga / LNs',
      ]);
      final comix = entries.firstWhere((e) => e.name == 'Comix');
      expect(comix.primaryUrl, 'https://comix.li/');
      expect(comix.activeMirrors.map((m) => m.url), [
        'https://comix.st/',
        'https://comix.ws/',
        'https://mycomix.info/',
      ]);
      expect(comix.communityLinks.map((m) => m.label), ['Discord']);

      final mangaDot = entries.firstWhere((e) => e.name == 'MangaDot');
      expect(mangaDot.activeMirrors.map((m) => m.url), ['https://mangadot.to/']);
      expect(mangaDot.communityLinks.map((m) => m.label), ['Matrix']);
    });

    test('parses FMHY HTML fallback keeping only li.starred under #manga', () {
      const html = '''
      <h3 id="manga">Manga</h3>
      <ul>
        <li class="index"><a href="https://wotaku.wiki/">Wotaku</a></li>
        <li class="starred"><strong><a href="https://kagane.org/">Kagane</a></strong></li>
        <li class="starred"><strong><a href="https://comix.li/">Comix</a></strong>, <a href="https://comix.st/">2</a></li>
        <li><a href="https://mangafire.to/">MangaFire</a></li>
      </ul>
      <h3 id="comics">Comics</h3>
      <ul><li class="starred"><a href="https://getcomics.org/">GetComics</a></li></ul>
      ''';

      final entries = parseFmhyMangaHtml(html);
      expect(entries.map((e) => e.name).toList(), ['Kagane', 'Comix']);
      expect(entries[1].activeMirrors.map((m) => m.url), ['https://comix.st/']);
    });
  });

  group('ExtensionMatcherEngine', () {
    ASource ext({
      required String pkg,
      required String name,
      required String lang,
      required String version,
      required String baseUrl,
      String repo =
          'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
    }) {
      return ASource(
        id: pkg,
        pkgName: pkg,
        name: name,
        lang: lang,
        version: version,
        baseUrl: baseUrl,
        repo: repo,
        itemType: ItemType.manga,
      );
    }

    test(
      'matches rotating domains, mirrors, guards false positives, and tracks updates/removed/unlisted',
      () {
        final curated = <CuratedSiteEntry>[
          const CuratedSiteEntry(
            id: 'everythingmoe_manhwa_raws:nicelink22',
            sourceId: CuratedSourceId.everythingMoeManhwaRaws,
            slug: 'nicelink22',
            name: 'nicelink (wolftoon)',
            primaryUrl: 'https://a15c.com/',
            mirrors: [
              CuratedMirrorLink(label: '999', url: 'https://wfwf999.com'),
            ],
          ),
          const CuratedSiteEntry(
            id: 'everythingmoe_manga_raws:pixivcomic',
            sourceId: CuratedSourceId.everythingMoeMangaRaws,
            slug: 'pixivcomic',
            name: 'Pixiv Comics',
            primaryUrl: 'https://comic.pixiv.net/',
          ),
          const CuratedSiteEntry(
            id: 'fmhy_manga_stars:comix',
            sourceId: CuratedSourceId.fmhyMangaStars,
            slug: 'comix',
            name: 'Comix',
            primaryUrl: 'https://comix.li/',
            isStarred: true,
            mirrors: [
              CuratedMirrorLink(label: '2', url: 'https://comix.st/'),
            ],
          ),
          const CuratedSiteEntry(
            id: 'fmhy_manga_stars:kagane',
            sourceId: CuratedSourceId.fmhyMangaStars,
            slug: 'kagane',
            name: 'Kagane',
            primaryUrl: 'https://kagane.org/',
            isStarred: true,
          ),
        ];

        final installed = <Source>[
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.ko.wolfdotcom',
            name: 'Wolf.com',
            lang: 'ko',
            version: '1.6.1',
            baseUrl: 'https://wfwf541.com',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.kagane',
            name: 'Kagane',
            lang: 'all',
            version: '1.6.40',
            baseUrl: 'https://kagane.moe',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.pixiv',
            name: 'Pixiv',
            lang: 'all',
            version: '1.6.1',
            baseUrl: 'https://www.pixiv.net',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.ja.deadsite',
            name: 'DeadSite',
            lang: 'ja',
            version: '1.4.0',
            baseUrl: 'https://deadsite.example',
          ),
        ];

        final available = <Source>[
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.ko.wolfdotcom',
            name: 'Wolf.com',
            lang: 'ko',
            version: '1.6.2',
            baseUrl: 'https://wfwf541.com',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.kagane',
            name: 'Kagane',
            lang: 'all',
            version: '1.6.43',
            baseUrl: 'https://kagane.moe',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.kagane',
            name: 'Kagane',
            lang: 'all',
            version: '1.6.31',
            baseUrl: 'https://kagane.to',
            repo:
                'https://raw.githubusercontent.com/FelipeGFA/extensoes/refs/heads/repo/index.pb',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.en.comix',
            name: 'Comix',
            lang: 'en',
            version: '1.6.9',
            baseUrl: 'https://comix.ws',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.freeadultcomix',
            name: 'Free Adult Comix',
            lang: 'all',
            version: '1.6.2',
            baseUrl: 'https://freeadultcomix.com',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.ja.pixivcomic',
            name: 'Pixiv Comic',
            lang: 'ja',
            version: '1.6.9',
            baseUrl: 'https://comic.pixiv.net',
          ),
          ext(
            pkg: 'eu.kanade.tachiyomi.extension.all.pixiv',
            name: 'Pixiv',
            lang: 'all',
            version: '1.6.1',
            baseUrl: 'https://www.pixiv.net',
          ),
        ];

        final previous = CheckerHistorySnapshot(
          id: 'prev',
          timestamp: DateTime(2026, 12, 19),
          trigger: 'baseline',
          summary: 'prev',
          changes: const [],
          sites: const [
            SnapshotSiteRecord(
              id: 'fmhy_manga_stars:oldsite',
              sourceId: CuratedSourceId.fmhyMangaStars,
              name: 'OldStarSite',
              primaryUrl: 'https://oldstarsite.example/',
              activeMirrors: ['https://m2.oldstarsite.example/'],
              retiredMirrors: [],
              matchedExtKeys: ['pkg:eu.kanade.tachiyomi.extension.ja.deadsite'],
            ),
            SnapshotSiteRecord(
              id: 'fmhy_manga_stars:kagane',
              sourceId: CuratedSourceId.fmhyMangaStars,
              name: 'Kagane',
              primaryUrl: 'https://kagane.org/',
              activeMirrors: [],
              retiredMirrors: [],
              matchedExtKeys: ['pkg:eu.kanade.tachiyomi.extension.all.kagane'],
            ),
          ],
          extensions: const [],
        );

        final report = ExtensionMatcherEngine.buildReport(
          curatedEntries: curated,
          sourceErrors: const {},
          installedMangaSources: installed,
          availableMangaSources: available,
          previousSnapshot: previous,
        );

        // Rotating domain mirror match: nicelink (wolftoon) -> Wolf.com
        final wolfSite = report.curatedResults
            .firstWhere((r) => r.entry.slug == 'nicelink22');
        expect(wolfSite.matches.length, 1);
        expect(
          wolfSite.matches.first.pkgName,
          'eu.kanade.tachiyomi.extension.ko.wolfdotcom',
        );
        expect(wolfSite.matches.first.hasUpdate, isTrue);
        expect(wolfSite.matches.first.domainDrifted, isTrue);

        // Strict subdomain guard: Pixiv Comics matches Pixiv Comic, NOT generic Pixiv
        final pixivSite = report.curatedResults
            .firstWhere((r) => r.entry.slug == 'pixivcomic');
        expect(
          pixivSite.matches.map((m) => m.pkgName).toList(),
          ['eu.kanade.tachiyomi.extension.ja.pixivcomic'],
        );

        // Strict SLD guard: Comix matches Comix, NOT Free Adult Comix
        final comixSite =
            report.curatedResults.firstWhere((r) => r.entry.slug == 'comix');
        expect(
          comixSite.matches.map((m) => m.pkgName).toList(),
          ['eu.kanade.tachiyomi.extension.en.comix'],
        );
        expect(comixSite.isNewlyAddedToList, isTrue);

        // Multi-repo dedupe: Kagane picks highest version (1.6.43, not 1.6.31)
        final kaganeUpdate = report.updates.firstWhere(
          (u) => u.pkgName == 'eu.kanade.tachiyomi.extension.all.kagane',
        );
        expect(kaganeUpdate.latestVersion, '1.6.43');

        // Removed detection: OldStarSite dropped from FMHY & DeadSite removed from repo
        expect(
          report.removed.any(
            (r) =>
                r.title == 'OldStarSite' &&
                r.reason == RemovedReason.droppedAndRemovedFromRepo,
          ),
          isTrue,
        );

        // Unlisted detection: generic Pixiv and DeadSite are unlisted
        expect(
          report.unlisted.map((u) => u.extension.pkgName).toSet(),
          containsAll([
            'eu.kanade.tachiyomi.extension.all.pixiv',
            'eu.kanade.tachiyomi.extension.ja.deadsite',
          ]),
        );
      },
    );
  });

  group('DesktopAniyomiExtensions version & multi-repo resolution', () {
    test('embedded JAR version overrides stale higher KV cached version', () {
      expect(
        DesktopAniyomiExtensions.resolveInstalledVersion(
          rawVersion: '1.6.60',
          embeddedJarVersion: '1.6.60',
          savedVersion: '1.6.70',
        ),
        '1.6.60',
      );
      // Legacy JAR with default 1.0.0 and no embedded JSON still falls back to KV.
      expect(
        DesktopAniyomiExtensions.resolveInstalledVersion(
          rawVersion: '1.0.0',
          embeddedJarVersion: null,
          savedVersion: '1.6.70',
        ),
        '1.6.70',
      );
      // Real BuildConfig version overrides stale KV when embedded JSON is absent.
      expect(
        DesktopAniyomiExtensions.resolveInstalledVersion(
          rawVersion: '1.6.60',
          embeddedJarVersion: null,
          savedVersion: '1.6.70',
        ),
        '1.6.60',
      );
    });

    test('pickHighestVersionRepoMatch selects highest version across repos regardless of order', () {
      final olderRepoEntry = ASource(
        id: '6573506892686767219',
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        name: 'DragonTea',
        lang: 'en',
        version: '1.6.60',
        apkName: 'tachiyomi-en.dragontea-v1.6.60.apk',
        repo: 'https://raw.githubusercontent.com/FelipeGFA/extensoes/refs/heads/repo/index.pb',
        itemType: ItemType.manga,
      );
      final newerRepoEntry = ASource(
        id: '6573506892686767219',
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        name: 'DragonTea',
        lang: 'en',
        version: '1.6.70',
        apkName: 'tachiyomi-en.dragontea-v1.6.70.apk',
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
        itemType: ItemType.manga,
      );

      final pickedOlderFirst = DesktopAniyomiExtensions.pickHighestVersionRepoMatch(
        [olderRepoEntry, newerRepoEntry],
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        requireApkUrl: true,
      );
      expect(pickedOlderFirst?.version, '1.6.70');
      expect(pickedOlderFirst?.repo, contains('keiyoushi'));

      final pickedNewerFirst = DesktopAniyomiExtensions.pickHighestVersionRepoMatch(
        [newerRepoEntry, olderRepoEntry],
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        requireApkUrl: true,
      );
      expect(pickedNewerFirst?.version, '1.6.70');
      expect(pickedNewerFirst?.repo, contains('keiyoushi'));
    });

    test('readEmbeddedJarMeta reads pkgName and versionName from JAR archive', () async {
      final tmp = await Directory.systemTemp.createTemp('anymex_jar_meta_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final jarFile = File(p.join(tmp.path, 'dragontea.jar'));
      final archive = Archive();
      final metaBytes = utf8.encode(
        jsonEncode({
          'pkgName': 'eu.kanade.tachiyomi.extension.en.dragontea',
          'versionName': '1.6.60',
        }),
      );
      archive.addFile(
        ArchiveFile('META-INF/anymex-extension.json', metaBytes.length, metaBytes),
      );
      await jarFile.writeAsBytes(ZipEncoder().encode(archive));

      final meta = DesktopAniyomiExtensions.readEmbeddedJarMeta(jarFile);
      expect(meta?.pkgName, 'eu.kanade.tachiyomi.extension.en.dragontea');
      expect(meta?.versionName, '1.6.60');
    });
  });
}
