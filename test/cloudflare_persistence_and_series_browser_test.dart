import 'package:anymex/controllers/network/cookie_manager.dart';
import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/database/kv_helper.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/utils/series_browser_url.dart';
import 'package:anymex/widgets/common/unified_source_section.dart';
import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:webview_all/webview_all.dart' as webview;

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

class _FakeExtension extends Extension {
  _FakeExtension({required this.id, required this.name});

  @override
  final String id;

  @override
  final String name;

  @override
  String get icon => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('resolveSeriesBrowserUrl & isSeriesSpecificBrowserUrl', () {
    test('prefers explicit webUrl over seriesUrl and baseUrl', () {
      final url = resolveSeriesBrowserUrl(
        webUrl: 'https://mangafire.to/manga/the-beginning-after-the-end.3q8v',
        seriesUrl: '/api/v2/manga/12345',
        baseUrl: 'https://mangafire.to',
      );
      expect(
        url,
        equals('https://mangafire.to/manga/the-beginning-after-the-end.3q8v'),
      );
      expect(isSeriesSpecificBrowserUrl(url, 'https://mangafire.to'), isTrue);
    });

    test('resolves relative seriesUrl against extension baseUrl', () {
      final url = resolveSeriesBrowserUrl(
        seriesUrl: '/manga/the-beginning-after-the-end.3q8v',
        baseUrl: 'https://mangafire.to',
      );
      expect(
        url,
        equals('https://mangafire.to/manga/the-beginning-after-the-end.3q8v'),
      );
      expect(isSeriesSpecificBrowserUrl(url, 'https://mangafire.to'), isTrue);
    });

    test('resolves relative path without leading slash preserving base path', () {
      final url = resolveSeriesBrowserUrl(
        seriesUrl: 'series/tbate',
        baseUrl: 'https://example.com/reader',
      );
      expect(url, equals('https://example.com/reader/series/tbate'));
      expect(isSeriesSpecificBrowserUrl(url, 'https://example.com/reader'), isTrue);
    });

    test('handles absolute and protocol-relative seriesUrl directly', () {
      expect(
        resolveSeriesBrowserUrl(
          seriesUrl: 'https://mirror.dragontea.ink/novel/tbate/',
          baseUrl: 'https://dragontea.ink',
        ),
        equals('https://mirror.dragontea.ink/novel/tbate/'),
      );
      expect(
        resolveSeriesBrowserUrl(
          seriesUrl: '//dragontea.ink/manga/tbate',
          baseUrl: 'https://dragontea.ink',
        ),
        equals('https://dragontea.ink/manga/tbate'),
      );
    });

    test('falls back to baseUrl for empty or non-browsable series IDs', () {
      for (final raw in const [
        null,
        '',
        '0',
        '?',
        '{"slug":"tbate"}',
        '[1,2,3]',
        'local:tbate',
        'javascript:void(0)',
      ]) {
        final resolved = resolveSeriesBrowserUrl(
          seriesUrl: raw,
          baseUrl: 'https://mangafire.to',
        );
        expect(resolved, equals('https://mangafire.to'));
        expect(
          isSeriesSpecificBrowserUrl(resolved, 'https://mangafire.to/'),
          isFalse,
        );
      }
    });

    test('normalizes bare-domain baseUrl (e.g. Kotatsu domain)', () {
      final resolved = resolveSeriesBrowserUrl(
        seriesUrl: '/manga/tbate',
        baseUrl: 'mangafire.to',
      );
      expect(resolved, equals('https://mangafire.to/manga/tbate'));
    });
  });

  group('DMedia webUrl serialization', () {
    test('parses webUrl and publicUrl in DMedia.fromJson and DMedia.fromCs', () {
      final fromJson = DMedia.fromJson({
        'title': 'The Beginning After the End',
        'url': '/manga/tbate',
        'webUrl': 'https://mangafire.to/manga/tbate',
      });
      expect(fromJson.webUrl, equals('https://mangafire.to/manga/tbate'));
      expect(fromJson.toJson()['webUrl'], equals('https://mangafire.to/manga/tbate'));

      final fromKotatsu = DMedia.fromJson({
        'title': 'TBATE',
        'url': '/tbate',
        'publicUrl': 'https://kotatsu.example/tbate',
      });
      expect(fromKotatsu.webUrl, equals('https://kotatsu.example/tbate'));
    });
  });

  group('Cloudflare cookie & User-Agent persistence across restarts', () {
    setUp(() {
      KvHelper.setMemoryOnlyForTesting(true);
      AnymeXRuntimeBridge.cookiesMap.clear();
      AnymeXRuntimeBridge.structuredCookiesMap.clear();
      AnymeXRuntimeBridge.userAgentMap.clear();
    });

    tearDown(() {
      KvHelper.setMemoryOnlyForTesting(false);
      AnymeXRuntimeBridge.cookiesMap.clear();
      AnymeXRuntimeBridge.structuredCookiesMap.clear();
      AnymeXRuntimeBridge.userAgentMap.clear();
    });

    test('persists session cf_clearance across CookieManager restart', () {
      final cm1 = CookieManager();
      cm1.saveWebViewCookies(
        Uri.parse('https://dragontea.ink'),
        const [
          webview.WebViewCookie(
            name: 'cf_clearance',
            value: 'tok_v1',
            domain: '.dragontea.ink',
            path: '/',
            isSecure: true,
            isHttpOnly: true,
            isSession: true,
          ),
        ],
        flushImmediately: true,
      );

      // Simulate app quit & relaunch with a brand new CookieManager instance
      // backed by the persisted KvHelper store.
      final cm2 = CookieManager();
      final header = cm2.getCookieHeaderForUri(
        Uri.parse('https://dragontea.ink/manga/test'),
      );
      expect(header, contains('cf_clearance=tok_v1'));

      final subHeader = cm2.getCookieHeaderForUri(
        Uri.parse('https://www.dragontea.ink/manga/test'),
      );
      expect(subHeader, contains('cf_clearance=tok_v1'));
    });

    test('AnymeXRuntimeBridge.setCookies merges instead of clobbering cf_clearance', () async {
      await AnymeXRuntimeBridge.setCookies(
        'https://dragontea.ink',
        'cf_clearance=valid_token',
        cookies: [
          {
            'name': 'cf_clearance',
            'value': 'valid_token',
            'domain': '.dragontea.ink',
            'path': '/',
            'isSecure': true,
            'isHttpOnly': true,
          },
        ],
      );

      // Partial WebView sync after quit that lacks session cf_clearance.
      await AnymeXRuntimeBridge.setCookies(
        'https://dragontea.ink',
        '_ga=GA1.2.12345',
        cookies: [
          {
            'name': '_ga',
            'value': 'GA1.2.12345',
            'domain': '.dragontea.ink',
            'path': '/',
          },
        ],
      );

      final mergedStr = AnymeXRuntimeBridge.cookiesMap['dragontea.ink'] ?? '';
      expect(mergedStr, contains('cf_clearance=valid_token'));
      expect(mergedStr, contains('_ga=GA1.2.12345'));

      final structured =
          AnymeXRuntimeBridge.structuredCookiesMap['dragontea.ink'] ?? const [];
      expect(structured.map((c) => c['name']), containsAll(['cf_clearance', '_ga']));
    });

    test('mergeBridgeCookies adopts newer OkHttp-rotated cookie and keeps fresher Dart cookie', () {
      final cm = CookieManager();
      final now = DateTime.now().toUtc();
      cm.setCookies([
        StoredCookie(
          name: 'cf_clearance',
          value: 'older_token',
          domain: 'dragontea.ink',
          hostOnly: false,
          path: '/',
          secure: true,
          httpOnly: true,
          session: false,
          created: now.subtract(const Duration(minutes: 10)),
          lastAccessed: now.subtract(const Duration(minutes: 10)),
        ),
        StoredCookie(
          name: 'fresh_login',
          value: 'dart_newest',
          domain: 'dragontea.ink',
          hostOnly: true,
          path: '/',
          secure: true,
          httpOnly: true,
          session: false,
          created: now,
          lastAccessed: now,
        ),
      ]);

      final merged = cm.mergeBridgeCookies([
        {
          'name': 'cf_clearance',
          'value': 'rotated_by_okhttp',
          'domain': '.dragontea.ink',
          'path': '/',
          'isSecure': true,
          'isHttpOnly': true,
          'updatedAtMs': now.millisecondsSinceEpoch,
        },
        {
          'name': 'fresh_login',
          'value': 'stale_bridge_copy',
          'domain': 'dragontea.ink',
          'path': '/',
          'isSecure': true,
          'isHttpOnly': true,
          'updatedAtMs': now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch,
        },
      ]);

      expect(merged, equals(1));
      expect(
        cm.getCookie('dragontea.ink', 'cf_clearance')?.value,
        equals('rotated_by_okhttp'),
      );
      expect(
        cm.getCookie('dragontea.ink', 'fresh_login')?.value,
        equals('dart_newest'),
      );
    });

    test('AnymeXRuntimeBridge.setUserAgent mirrors www host to bare apex domain', () async {
      await AnymeXRuntimeBridge.setUserAgent(
        'https://www.dragontea.ink',
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15',
      );
      expect(
        AnymeXRuntimeBridge.userAgentMap['www.dragontea.ink'],
        contains('AppleWebKit/605.1.15'),
      );
      expect(
        AnymeXRuntimeBridge.userAgentMap['dragontea.ink'],
        contains('AppleWebKit/605.1.15'),
      );

      // onlyIfMissing should not overwrite an existing host UA.
      await AnymeXRuntimeBridge.setUserAgent(
        'https://dragontea.ink',
        'Fallback/1.0',
        onlyIfMissing: true,
      );
      expect(
        AnymeXRuntimeBridge.userAgentMap['dragontea.ink'],
        contains('AppleWebKit/605.1.15'),
      );
    });
  });

  group('UnifiedSourceSection Open in Browser series navigation', () {
    setUp(() {
      Get.testMode = true;
      Get.reset();
      Get.put<Settings>(_FakeSettings());
      final extManager = Get.put<ExtensionManager>(_FakeExtensionManager());
      extManager.managers.assignAll([
        _FakeExtension(id: 'aniyomi-desktop', name: 'Aniyomi'),
      ]);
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

    testWidgets('opens resolved series URL instead of extension homepage', (tester) async {
      final source = ASource(
        id: 'mangafire_pt',
        name: 'MangaFire',
        lang: 'pt',
        baseUrl: 'https://mangafire.to',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';
      String? openedUrl;

      await tester.pumpWidget(
        wrap(
          UnifiedSourceSection(
            media: Media(
              id: '123',
              title: 'The Beginning After the End',
              mediaType: ItemType.manga,
              serviceType: ServicesType.anilist,
            ),
            searchedTitle: 'Found: The Beginning After the End',
            activeSource: source,
            installedSources: [source],
            seriesUrl: '/manga/the-beginning-after-the-end.3q8v',
            onSourceSelected: (_) {},
            onWrongTitleMapped: (_) {},
            onOpenInBrowser: (url) => openedUrl = url,
          ),
        ),
      );
      await tester.pump();

      final shieldBtn = find.byIcon(Icons.shield_outlined);
      expect(shieldBtn, findsOneWidget);
      expect(
        find.byTooltip('Open Series in Built-in Privacy Browser (uBlock Origin)'),
        findsOneWidget,
      );

      await tester.tap(shieldBtn);
      await tester.pump();

      expect(
        openedUrl,
        equals('https://mangafire.to/manga/the-beginning-after-the-end.3q8v'),
      );
    });

    testWidgets('prefers canonical webUrl over raw seriesUrl', (tester) async {
      final source = ASource(
        id: 'mangafire_pt',
        name: 'MangaFire',
        lang: 'pt',
        baseUrl: 'https://mangafire.to',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';
      String? openedUrl;

      await tester.pumpWidget(
        wrap(
          UnifiedSourceSection(
            media: Media(
              id: '123',
              title: 'The Beginning After the End',
              mediaType: ItemType.manga,
              serviceType: ServicesType.anilist,
            ),
            searchedTitle: 'Found: The Beginning After the End',
            activeSource: source,
            installedSources: [source],
            seriesUrl: '/api/manga/999',
            webUrl: 'https://mangafire.to/manga/the-beginning-after-the-end.3q8v',
            onSourceSelected: (_) {},
            onWrongTitleMapped: (_) {},
            onOpenInBrowser: (url) => openedUrl = url,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byIcon(Icons.shield_outlined));
      await tester.pump();

      expect(
        openedUrl,
        equals('https://mangafire.to/manga/the-beginning-after-the-end.3q8v'),
      );
    });

    testWidgets('falls back to extension baseUrl when series is not matched yet', (tester) async {
      final source = ASource(
        id: 'dragontea_en',
        name: 'DragonTea',
        lang: 'en',
        baseUrl: 'https://dragontea.ink',
        itemType: ItemType.manga,
      )..managerId = 'aniyomi-desktop';
      String? openedUrl;

      await tester.pumpWidget(
        wrap(
          UnifiedSourceSection(
            media: Media(
              id: '456',
              title: 'Unmatched Manga',
              mediaType: ItemType.manga,
              serviceType: ServicesType.anilist,
            ),
            searchedTitle: 'Searching: Unmatched Manga',
            activeSource: source,
            installedSources: [source],
            seriesUrl: null,
            onSourceSelected: (_) {},
            onWrongTitleMapped: (_) {},
            onOpenInBrowser: (url) => openedUrl = url,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byIcon(Icons.shield_outlined));
      await tester.pump();

      expect(openedUrl, equals('https://dragontea.ink'));
    });
  });
}
