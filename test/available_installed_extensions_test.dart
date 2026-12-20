import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/extensions/ExtensionList.dart';
import 'package:anymex/utils/extension_matching.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:iconsax/iconsax.dart';

class _FakeSettings extends Settings {
  _FakeSettings() {
    uiSettings = UISettings().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {
    // Skip Hive/platform initialization in unit tests.
  }
}

class _FakeExtensionManager extends ExtensionManager {
  @override
  // ignore: must_call_super
  void onInit() {
    // Skip KvStore and platform bridge initialization in tests.
  }
}

class _FakeSourceController extends SourceController {
  @override
  // ignore: must_call_super
  void onInit() {
    // Skip Hive/Isar/timer initialization in tests.
  }
}

class _DummySourceMethods implements SourceMethods {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeExtension extends Extension {
  _FakeExtension({
    required this.id,
    required this.name,
    this.icon = '',
  });

  @override
  final String id;

  @override
  final String name;

  @override
  final String icon;

  @override
  SourceMethods createSourceMethods(Source source) => _DummySourceMethods();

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
  group('ExtensionManager.collectAvailableForManager', () {
    test('retains installed sources from rawAvailable alongside available', () {
      final manager = _FakeExtension(id: 'aniyomi-desktop', name: 'Aniyomi');
      final nihon = ASource(
        id: '100',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';
      final mangadex = ASource(
        id: '200',
        name: 'MangaDex',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.mangadex',
        version: '1.4.0',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';
      final newlyAdded = ASource(
        id: '300',
        name: 'Comick',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.comick',
        version: '1.2.0',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/suwayomi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';

      // Raw contains both installed (nihon) and not-installed (mangadex).
      // Filtered available only has not-installed + a newly added repo entry.
      manager.getRawAvailableRx(ItemType.manga).value = [nihon, mangadex];
      manager.getAvailableRx(ItemType.manga).value = [mangadex, newlyAdded];

      final collected =
          ExtensionManager.collectAvailableForManager(manager, ItemType.manga);
      expect(collected.map((e) => e.name).toList(), [
        'NihonKuni',
        'MangaDex',
        'Comick',
      ]);
    });

    test('falls back to available when rawAvailable is empty', () {
      final manager = _FakeExtension(id: 'aidoku', name: 'Aidoku');
      final src = AidokuSource(
        id: 'en.mangadex',
        name: 'MangaDex',
        lang: 'en',
        version: '1',
        itemType: ItemType.manga,
        managerId: 'aidoku',
      );
      manager.getAvailableRx(ItemType.manga).value = [src];

      final collected =
          ExtensionManager.collectAvailableForManager(manager, ItemType.manga);
      expect(collected, [src]);
    });
  });

  group('Extension matching and available entries builder', () {
    test('matches Aniyomi ASource across differing repo/installed IDs via pkgName',
        () {
      final installed = ASource(
        id: '987654321',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final repoEntry = ASource(
        id: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      );

      expect(isSameExtensionSource(installed, repoEntry), isTrue);
      expect(
        findMatchingInstalledSource(repoEntry, [installed]),
        same(installed),
      );
    });

    test('isolates managers so installed Aniyomi does not mark Mangayomi installed',
        () {
      final aniyomiInstalled = ASource(
        id: '123',
        name: 'MangaDex',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.mangadex',
        version: '1.4.0',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final mangayomiAvailable = MSource(
        id: '123',
        name: 'MangaDex',
        lang: 'en',
        version: '0.1.0',
        itemType: ItemType.manga,
      )..managerId = 'mangayomi';

      expect(
        isSameExtensionSource(aniyomiInstalled, mangayomiAvailable),
        isFalse,
      );
      expect(
        findMatchingInstalledSource(mangayomiAvailable, [aniyomiInstalled]),
        isNull,
      );
    });

    test('matches CloudStream sources across desktop/mobile managerIds', () {
      final installed = CloudStreamSource(
        id: 'cs_animepahe',
        name: 'AnimePahe',
        internalName: 'AnimePahe',
        lang: 'en',
        version: '1.0.0',
        managerId: 'cloudstream-desktop',
      );
      final repoEntry = CloudStreamSource(
        id: 'animepahe',
        name: 'Anime Pahe',
        internalName: 'AnimePahe',
        lang: 'en',
        version: '1.1.0',
        managerId: 'cloudstream',
      );

      expect(isSameExtensionSource(installed, repoEntry), isTrue);
      expect(
        findMatchingInstalledSource(repoEntry, [installed]),
        same(installed),
      );
    });

    test(
        'buildAvailableExtensionEntries keeps installed extensions, deduplicates across repos, and preserves repo metadata',
        () {
      const repoA = 'https://raw.githubusercontent.com/repoA/ext/repo/index.pb';
      const repoB = 'https://raw.githubusercontent.com/repoB/ext/repo/index.pb';

      final installedNihon = ASource(
        id: '987654321',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final repoANihon = ASource(
        id: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
        repo: repoA,
      );

      final repoBNihon = ASource(
        id: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        itemType: ItemType.manga,
        repo: repoB,
      );

      final sideloadedInstalled = ASource(
        id: '555',
        name: 'NihonCustom',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihoncustom',
        version: '1.0.0',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final notInstalled = ASource(
        id: '777',
        name: 'NihonReader',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonreader',
        version: '1.2.0',
        itemType: ItemType.manga,
        repo: repoA,
      );

      final repoLookup =
          ExtensionRepoLookup([repoANihon, repoBNihon, notInstalled]);

      // Repo lookup resolves both repos for installedNihon even though its repo field is null.
      expect(repoLookup.resolveRepoUrl(installedNihon), repoA);
      expect(
        repoLookup.matchesNormalizedRepo(
          installedNihon,
          normalizeExtensionRepoUrl(repoB),
        ),
        isTrue,
      );

      final entries = buildAvailableExtensionEntries(
        installedSources: [installedNihon, sideloadedInstalled],
        filteredAvailable: [repoANihon, repoBNihon, notInstalled],
        filteredInstalled: [installedNihon, sideloadedInstalled],
        resolveRepoUrl: repoLookup.resolveRepoUrl,
      );

      expect(entries.length, 3);
      expect(entries[0].source, same(installedNihon));
      expect(entries[0].isInstalled, isTrue);
      expect(entries[0].resolvedRepoUrl, repoA);

      expect(entries[1].source, same(notInstalled));
      expect(entries[1].isInstalled, isFalse);
      expect(entries[1].resolvedRepoUrl, repoA);

      expect(entries[2].source, same(sideloadedInstalled));
      expect(entries[2].isInstalled, isTrue);
      expect(entries[2].resolvedRepoUrl, isNull);
    });
  });

  group('ExtensionList Available tab widget', () {
    late _FakeExtensionManager extensionManager;
    late _FakeSourceController testSourceController;

    setUp(() {
      Get.reset();
      Get.put<Settings>(_FakeSettings());
      extensionManager = Get.put<ExtensionManager>(_FakeExtensionManager())
          as _FakeExtensionManager;
      extensionManager.managers.assignAll([
        _FakeExtension(id: 'aniyomi-desktop', name: 'Aniyomi', icon: ''),
      ]);
      testSourceController = Get.put<SourceController>(_FakeSourceController())
          as _FakeSourceController;
    });

    tearDown(() {
      Get.reset();
    });

    Widget wrapWithApp(Widget child) {
      return MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark(),
        home: Scaffold(body: child),
      );
    }

    testWidgets(
        'Available tab shows installed extensions when searching and displays Installed badge & actions',
        (tester) async {
      final installedNihon = ASource(
        id: '101',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        iconUrl: '',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final availableNihon = ASource(
        id: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        iconUrl: '',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';

      final availableMangaDex = ASource(
        id: '202',
        name: 'MangaDex',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.mangadex',
        version: '1.4.0',
        iconUrl: '',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';

      extensionManager.installedMangaExtensions.assignAll([installedNihon]);
      extensionManager.availableMangaExtensions
          .assignAll([availableNihon, availableMangaDex]);

      // Search 'nihon' in Available tab: NihonKuni MUST appear instead of "No extensions found".
      await tester.pumpWidget(
        wrapWithApp(
          const ExtensionList(
            installed: false,
            query: 'nihon',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('No extensions found'), findsNothing);
      expect(find.text('NihonKuni'), findsOneWidget);
      expect(find.text('INSTALLED'), findsOneWidget);
      expect(find.byIcon(Iconsax.trash), findsOneWidget);
      expect(find.byIcon(Iconsax.setting), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsNothing);
      expect(find.text('MangaDex'), findsNothing);

      // Clear search: both installed NihonKuni and not-installed MangaDex appear.
      await tester.pumpWidget(
        wrapWithApp(
          const ExtensionList(
            installed: false,
            query: '',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('NihonKuni'), findsOneWidget);
      expect(find.text('MangaDex'), findsOneWidget);
      expect(find.text('INSTALLED'), findsOneWidget);
      expect(find.byIcon(Iconsax.trash), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    });

    testWidgets(
        'Available tab shows update button when installed extension has a newer repo version',
        (tester) async {
      final installedNihon = ASource(
        id: '101',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        iconUrl: '',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final newerAvailableNihon = ASource(
        id: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.7.0',
        iconUrl: '',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.pb',
      )..managerId = 'aniyomi-desktop';

      extensionManager.installedMangaExtensions.assignAll([installedNihon]);
      extensionManager.availableMangaExtensions
          .assignAll([newerAvailableNihon]);

      expect(testSourceController.extensionHasUpdate(installedNihon), isTrue);

      await tester.pumpWidget(
        wrapWithApp(
          const ExtensionList(
            installed: false,
            query: 'nihon',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('NihonKuni'), findsOneWidget);
      expect(find.text('V1.6.4'), findsOneWidget);
      expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
      expect(find.byIcon(Iconsax.trash), findsOneWidget);
      expect(find.byIcon(Iconsax.setting), findsOneWidget);
    });

    testWidgets(
        'Installed tab does not show redundant Installed badge on installed items',
        (tester) async {
      final installedNihon = ASource(
        id: '101',
        name: 'NihonKuni',
        lang: 'ja',
        pkgName: 'eu.kanade.tachiyomi.extension.ja.nihonkuni',
        version: '1.6.4',
        iconUrl: '',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      extensionManager.installedMangaExtensions.assignAll([installedNihon]);

      await tester.pumpWidget(
        wrapWithApp(
          const ExtensionList(
            installed: true,
            query: '',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
          ),
        ),
      );
      await tester.pump();

      expect(find.text('NihonKuni'), findsOneWidget);
      expect(find.text('INSTALLED'), findsNothing);
      expect(find.byIcon(Iconsax.trash), findsOneWidget);
      expect(find.byIcon(Iconsax.setting), findsOneWidget);
    });
  });
}
