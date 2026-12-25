import 'dart:convert';
import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/extensions/ExtensionList.dart';
import 'package:anymex/utils/extension_browser_url.dart';
import 'package:anymex/utils/extension_matching.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:iconsax/iconsax.dart';
import 'package:path/path.dart' as p;

class _FakeSettings extends Settings {
  _FakeSettings() {
    uiSettings = UISettings().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {}
}

class _FakeExtensionManager extends ExtensionManager {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _FakeSourceController extends SourceController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _DummySourceMethods implements SourceMethods {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeExtension extends Extension {
  _FakeExtension({
    required this.id,
    required this.name,
  });

  @override
  final String id;

  @override
  final String name;

  int savedInstalledCount = 0;

  @override
  void saveCachedInstalled(ItemType type, List<Source> sources) {
    savedInstalledCount++;
  }

  @override
  String get icon => '';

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

void _writeTestJar(
  String jarPath, {
  Map<String, dynamic>? metadata,
  String metaPath = 'META-INF/anymex-extension.json',
}) {
  final archive = Archive();
  if (metadata != null) {
    final bytes = utf8.encode(jsonEncode(metadata));
    archive.addFile(ArchiveFile(metaPath, bytes.length, bytes));
  } else {
    final bytes = utf8.encode('dummy');
    archive.addFile(ArchiveFile('dummy.txt', bytes.length, bytes));
  }
  final encoded = ZipEncoder().encode(archive);
  File(jarPath).writeAsBytesSync(encoded);
}

void main() {
  group('normalizeExtensionBrowserUrl & resolveExtensionBrowserUrl', () {
    test('normalizes standard URLs, bare domains, protocol-relative, and mirror lists', () {
      expect(
        normalizeExtensionBrowserUrl('https://mangarama.fun'),
        'https://mangarama.fun',
      );
      expect(
        normalizeExtensionBrowserUrl('http://example.org/manga'),
        'http://example.org/manga',
      );
      expect(
        normalizeExtensionBrowserUrl('mangadex.org'),
        'https://mangadex.org',
      );
      expect(
        normalizeExtensionBrowserUrl('//sub.example.com/path'),
        'https://sub.example.com/path',
      );
      expect(
        normalizeExtensionBrowserUrl('https://mirror1.org, https://mirror2.org'),
        'https://mirror1.org',
      );
    });

    test('rejects invalid, non-HTTP(S), and binary package download URLs', () {
      expect(normalizeExtensionBrowserUrl(null), isNull);
      expect(normalizeExtensionBrowserUrl('   '), isNull);
      expect(normalizeExtensionBrowserUrl('javascript:alert(1)'), isNull);
      expect(normalizeExtensionBrowserUrl('file:///etc/passwd'), isNull);
      expect(normalizeExtensionBrowserUrl('https://repo.example/plugin.cs3'), isNull);
      expect(normalizeExtensionBrowserUrl('https://repo.example/ext.apk'), isNull);
      expect(normalizeExtensionBrowserUrl('https://repo.example/ext.jar'), isNull);
      expect(normalizeExtensionBrowserUrl('https://repo.example/source.aix'), isNull);
    });

    test('falls back to ASource.langs and fallbackBaseUrl', () {
      final sub = ASource(
        id: '10',
        name: 'Multi',
        lang: 'en',
        baseUrl: 'https://multi.example',
      );
      final source = ASource(
        id: '10',
        name: 'Multi',
        lang: 'all',
        baseUrl: '',
      )..langs = [sub];

      expect(resolveExtensionBrowserUrl(source), 'https://multi.example');

      final bare = ASource(id: '11', name: 'Bare', baseUrl: '');
      expect(
        resolveExtensionBrowserUrl(bare, fallbackBaseUrl: 'example.net'),
        'https://example.net',
      );
    });
  });

  group('ExtensionRepoLookup.resolveBaseUrl', () {
    test('resolves baseUrl from available catalog for installed source missing baseUrl', () {
      final avail = ASource(
        id: '500',
        name: 'Mangarama',
        lang: 'uk',
        pkgName: 'eu.kanade.tachiyomi.extension.uk.mangarama',
        baseUrl: 'https://mangarama.example',
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final installed = ASource(
        id: '500',
        name: 'Mangarama',
        lang: 'uk',
        pkgName: 'eu.kanade.tachiyomi.extension.uk.mangarama',
        baseUrl: '',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final lookup = ExtensionRepoLookup([avail]);
      expect(lookup.resolveBaseUrl(installed), 'https://mangarama.example');
    });
  });

  group('DesktopAniyomiExtensions JAR matching for uninstall & cleanup', () {
    late Directory tempRoot;
    late Directory extDir;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('anymex_ext_uninstall_');
      extDir = Directory(p.join(tempRoot.path, 'Aniyomi'))..createSync();
    });

    tearDown(() {
      if (tempRoot.existsSync()) {
        tempRoot.deleteSync(recursive: true);
      }
    });

    test('finds mismatched-filename JAR via embedded metadata even without jarPath', () {
      final mismatched = p.join(
        extDir.path,
        'eu.kanade.tachiyomi.extension.all.nyoralocal18.jar',
      );
      final unrelated = p.join(
        extDir.path,
        'eu.kanade.tachiyomi.extension.en.other.jar',
      );
      _writeTestJar(
        mismatched,
        metadata: {
          'pkgName': 'eu.kanade.tachiyomi.extension.en.manhwaden',
          'versionName': '1.6.55',
        },
      );
      _writeTestJar(
        unrelated,
        metadata: {
          'pkgName': 'eu.kanade.tachiyomi.extension.en.other',
          'versionName': '1.4.0',
        },
      );

      final matches = DesktopAniyomiExtensions.findMatchingExtensionJars(
        extDir.path,
        pkgName: 'eu.kanade.tachiyomi.extension.en.manhwaden',
      );

      expect(matches.map((f) => p.basename(f.path)).toList(), [
        'eu.kanade.tachiyomi.extension.all.nyoralocal18.jar',
      ]);
    });

    test('finds both canonical and mismatched duplicate JARs and ignores paths outside extDir', () {
      final canonical = p.join(
        extDir.path,
        'eu.kanade.tachiyomi.extension.en.dragontea.jar',
      );
      final mismatched = p.join(
        extDir.path,
        'eu.kanade.tachiyomi.extension.all.nyoralocal.jar',
      );
      final outside = p.join(
        tempRoot.path,
        'eu.kanade.tachiyomi.extension.en.dragontea.jar',
      );
      _writeTestJar(
        canonical,
        metadata: {
          'pkgName': 'eu.kanade.tachiyomi.extension.en.dragontea',
          'versionName': '1.6.70',
        },
      );
      _writeTestJar(
        mismatched,
        metadata: {
          'pkgName': 'eu.kanade.tachiyomi.extension.en.dragontea',
          'versionName': '1.6.60',
        },
      );
      _writeTestJar(
        outside,
        metadata: {
          'pkgName': 'eu.kanade.tachiyomi.extension.en.dragontea',
          'versionName': '1.6.70',
        },
      );

      final matches = DesktopAniyomiExtensions.findMatchingExtensionJars(
        extDir.path,
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        jarPath: outside,
      );

      expect(
        matches.map((f) => p.basename(f.path)).toSet(),
        {
          'eu.kanade.tachiyomi.extension.en.dragontea.jar',
          'eu.kanade.tachiyomi.extension.all.nyoralocal.jar',
        },
      );
      expect(matches.any((f) => p.equals(f.path, outside)), isFalse);
    });

    test('finds legacy JAR without META-INF via explicit jarPath', () {
      final legacy = p.join(extDir.path, 'legacy_custom_name.jar');
      _writeTestJar(legacy);

      final matches = DesktopAniyomiExtensions.findMatchingExtensionJars(
        extDir.path,
        pkgName: 'eu.kanade.tachiyomi.extension.en.legacy',
        jarPath: legacy,
      );

      expect(matches.map((f) => p.basename(f.path)).toList(), [
        'legacy_custom_name.jar',
      ]);
    });

    test('triggers one-time cache refresh when cached sources lack baseUrl', () {
      final legacyCached = [
        ASource(id: '1', name: 'A', baseUrl: ''),
        ASource(id: '2', name: 'B', baseUrl: null),
      ];
      final updatedCached = [
        ASource(id: '1', name: 'A', baseUrl: 'https://a.example'),
        ASource(id: '2', name: 'B', baseUrl: ''),
      ];

      expect(Extension.cachedNeedsBaseUrlRefresh(legacyCached), isTrue);
      expect(Extension.cachedNeedsBaseUrlRefresh(updatedCached), isFalse);
      expect(Extension.cachedNeedsBaseUrlRefresh(const []), isFalse);
    });

    test('extracts baseUrl from Keiyoushi/Aniyomi repo sources entry', () {
      final keiyoushiEntry = {
        'name': 'Tachiyomi: Mangarama',
        'pkg': 'eu.kanade.tachiyomi.extension.uk.mangarama',
        'sources': [
          {
            'name': 'Mangarama',
            'lang': 'uk',
            'id': '12345',
            'baseUrl': 'https://mangarama.example',
          },
        ],
      };

      expect(
        DesktopAniyomiExtensions.extractSourceBaseUrl(
          keiyoushiEntry,
          'Mangarama',
        ),
        'https://mangarama.example',
      );
    });
  });

  group('ExtensionList Open in Browser UI', () {
    late ExtensionManager extManager;
    late SourceController srcController;
    late _FakeExtension aniyomiManager;
    late _FakeExtension cloudStreamManager;

    setUp(() {
      Get.testMode = true;
      Get.reset();
      Get.put<Settings>(_FakeSettings());
      extManager = Get.put<ExtensionManager>(_FakeExtensionManager());
      aniyomiManager = _FakeExtension(id: 'aniyomi-desktop', name: 'Aniyomi');
      cloudStreamManager =
          _FakeExtension(id: 'cloudstream-desktop', name: 'CloudStream');
      extManager.managers.assignAll([aniyomiManager, cloudStreamManager]);
      srcController = Get.put<SourceController>(_FakeSourceController());
    });

    tearDown(() {
      Get.reset();
    });

    Widget wrap(Widget child) {
      return MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      );
    }

    testWidgets('shows Open in Browser button for available extension with baseUrl', (tester) async {
      final mangarama = ASource(
        id: '9001',
        name: 'Mangarama',
        lang: 'uk',
        pkgName: 'eu.kanade.tachiyomi.extension.uk.mangarama',
        version: '1.6.69',
        baseUrl: 'https://mangarama.fun',
        itemType: ItemType.manga,
        repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json',
      )..managerId = 'aniyomi-desktop';

      srcController.availableMangaExtensions.assignAll([mangarama]);

      await tester.pumpWidget(
        wrap(
          const ExtensionList(
            installed: false,
            query: 'mangara',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
            showRecommended: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mangarama'), findsOneWidget);
      expect(find.byIcon(Icons.public_rounded), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    });

    testWidgets('hides Open in Browser for non-browsable .cs3 package URL', (tester) async {
      final csPlugin = CloudStreamSource(
        id: 'cs1',
        name: 'ExamplePlugin',
        internalName: 'ExamplePlugin',
        lang: 'en',
        version: '1.0',
        baseUrl: 'https://repo.example/ExamplePlugin.cs3',
        itemType: ItemType.anime,
      )..managerId = 'cloudstream-desktop';

      srcController.availableExtensions.assignAll([csPlugin]);

      await tester.pumpWidget(
        wrap(
          const ExtensionList(
            installed: false,
            query: 'ExamplePlugin',
            itemType: ItemType.anime,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
            showRecommended: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ExamplePlugin'), findsOneWidget);
      expect(find.byIcon(Icons.download_rounded), findsOneWidget);
      expect(find.byIcon(Icons.public_rounded), findsNothing);
    });

    testWidgets('shows Open in Browser on installed and update-available extensions', (tester) async {
      final installedUpToDate = ASource(
        id: '9002',
        name: 'MangaDex',
        lang: 'all',
        pkgName: 'eu.kanade.tachiyomi.extension.all.mangadex',
        version: '1.6.70',
        baseUrl: 'https://mangadex.org',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final installedOutdated = ASource(
        id: '9003',
        name: 'DragonTea',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        version: '1.6.60',
        baseUrl: '',
        hasUpdate: true,
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      final availDragonTea = ASource(
        id: '9003',
        name: 'DragonTea',
        lang: 'en',
        pkgName: 'eu.kanade.tachiyomi.extension.en.dragontea',
        version: '1.6.70',
        baseUrl: 'https://dragontea.ink',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';

      srcController.installedMangaExtensions
          .assignAll([installedUpToDate, installedOutdated]);
      srcController.availableMangaExtensions.assignAll([availDragonTea]);

      await tester.pumpWidget(
        wrap(
          const ExtensionList(
            installed: true,
            query: '',
            itemType: ItemType.manga,
            selectedLanguage: 'all',
            selectedSourceType: 'all',
            showRecommended: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // DragonTea appears in Updates Pending AND in Installed, MangaDex in Installed:
      // all 3 tiles should render the Open in Browser button (including DragonTea via fallback).
      expect(find.byIcon(Icons.public_rounded), findsNWidgets(3));
      expect(find.byIcon(Icons.refresh_rounded), findsNWidgets(2));
      expect(find.byIcon(Iconsax.trash), findsNWidgets(3));
      expect(find.byIcon(Iconsax.setting), findsNWidgets(3));
    });

    testWidgets(
      'updates Open in Browser tooltip immediately on Available and Installed tabs when custom baseUrl changes on a shared Source instance',
      (tester) async {
        final installedBlacktoon = ASource(
          id: '7080800841003944426',
          name: '블랙툰',
          lang: 'ko',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          version: '1.6.3',
          baseUrl: 'https://blacktoon426.com',
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        final availableBlacktoon = ASource(
          id: '7080800841003944426',
          name: 'BlackToon',
          lang: 'ko',
          pkgName: 'eu.kanade.tachiyomi.extension.ko.blacktoon',
          version: '1.6.3',
          baseUrl: 'https://blacktoon426.com',
          repo: 'https://raw.githubusercontent.com/keiyoushi/extensions/repo/index.min.json',
          itemType: ItemType.manga,
        )..managerId = 'aniyomi-desktop';

        // Same `installedBlacktoon` instance shared across manager Rx and aggregated Rx,
        // matching real runtime state when SourcePreferenceScreen is opened from ExtensionItem.
        aniyomiManager.getInstalledRx(ItemType.manga).value = [installedBlacktoon];
        srcController.installedMangaExtensions.assignAll([installedBlacktoon]);
        srcController.availableMangaExtensions.assignAll([availableBlacktoon]);

        await tester.pumpWidget(
          wrap(
            const ExtensionList(
              installed: false,
              query: 'blacktoo',
              itemType: ItemType.manga,
              selectedLanguage: 'all',
              selectedSourceType: 'all',
              showRecommended: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byTooltip('Open in Browser (blacktoon426.com)'),
          findsOneWidget,
        );

        final savedBefore = aniyomiManager.savedInstalledCount;
        final updated = extManager.updateInstalledSourceBaseUrl(
          installedBlacktoon,
          'https://001.blacktoon573.com',
        );
        expect(updated, isTrue);
        expect(aniyomiManager.savedInstalledCount, greaterThan(savedBefore));

        await tester.pumpAndSettle();

        expect(
          find.byTooltip('Open in Browser (001.blacktoon573.com)'),
          findsOneWidget,
        );
        expect(
          find.byTooltip('Open in Browser (blacktoon426.com)'),
          findsNothing,
        );

        // Also verify pre-mutated shared instance + forceNotify still persists and rebuilds UI.
        installedBlacktoon.baseUrl = 'https://002.blacktoon574.com';
        final savedBeforeForced = aniyomiManager.savedInstalledCount;
        final forcedUpdated = extManager.updateInstalledSourceBaseUrl(
          installedBlacktoon,
          'https://002.blacktoon574.com',
          forceNotify: true,
        );
        expect(forcedUpdated, isTrue);
        expect(
          aniyomiManager.savedInstalledCount,
          greaterThan(savedBeforeForced),
        );

        await tester.pumpAndSettle();
        expect(
          find.byTooltip('Open in Browser (002.blacktoon574.com)'),
          findsOneWidget,
        );
      },
    );
  });
}
