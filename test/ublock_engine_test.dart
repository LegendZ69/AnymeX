import 'dart:convert';

import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/privacy_shield_scripts.dart';
import 'package:anymex/services/browser/ublock_engine.dart';
import 'package:anymex/services/browser/web_translator_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UblockEngine.stripTrackingParameters', () {
    test('strips known ad & analytics tracking parameters while keeping real query params', () {
      final input = Uri.parse(
        'https://mangadex.org/title/abc?page=3&utm_source=twitter&utm_medium=social&fbclid=IwAR123&gclid=xyz&lang=en#ch-42',
      );
      final cleaned = UblockEngine.stripTrackingParameters(input);
      expect(cleaned, isNotNull);
      expect(cleaned!.queryParameters, equals({'page': '3', 'lang': 'en'}));
      expect(cleaned.fragment, equals('ch-42'));
    });

    test('returns null when URL has no tracking parameters', () {
      final input = Uri.parse('https://example.com/search?q=one+piece&page=2');
      expect(UblockEngine.stripTrackingParameters(input), isNull);
    });

    test('cleans query completely when only tracking params exist while keeping fragment', () {
      final input = Uri.parse('https://example.com/chapter/1?utm_campaign=launch&ttclid=99#top');
      final cleaned = UblockEngine.stripTrackingParameters(input);
      expect(cleaned, isNotNull);
      expect(cleaned!.queryParameters, isEmpty);
      expect(cleaned.fragment, equals('top'));
      expect(cleaned.path, equals('/chapter/1'));
    });

    test('never alters Cloudflare or CAPTCHA challenge URLs', () {
      final cf = Uri.parse(
        'https://challenges.cloudflare.com/turnstile/v0/api.js?utm_source=test&fbclid=123',
      );
      final cdnCgi = Uri.parse(
        'https://example.com/cdn-cgi/challenge-platform/h/b/orchestrate?si=123&utm_source=cf',
      );
      expect(UblockEngine.stripTrackingParameters(cf), isNull);
      expect(UblockEngine.stripTrackingParameters(cdnCgi), isNull);
    });
  });

  group('UblockEngine.isChallengeSafeUrl', () {
    test('recognizes Cloudflare, hCaptcha, and reCAPTCHA endpoints', () {
      expect(
        UblockEngine.isChallengeSafeUrl(
          Uri.parse('https://challenges.cloudflare.com/cdn-cgi/challenge-platform/foo'),
        ),
        isTrue,
      );
      expect(
        UblockEngine.isChallengeSafeUrl(
          Uri.parse('https://manga.example.com/cdn-cgi/l/chk_jschl'),
        ),
        isTrue,
      );
      expect(
        UblockEngine.isChallengeSafeUrl(Uri.parse('https://js.hcaptcha.com/1/api.js')),
        isTrue,
      );
      expect(
        UblockEngine.isChallengeSafeUrl(
          Uri.parse('https://www.google.com/recaptcha/api.js'),
        ),
        isTrue,
      );
      expect(
        UblockEngine.isChallengeSafeUrl(
          Uri.parse('https://doubleclick.net/pagead/ads'),
        ),
        isFalse,
      );
    });
  });

  group('UblockEngine.compileSources', () {
    test('compiles bundled core list + custom rules into valid WebKit and fallback payloads', () {
      const customRules = '''
! Comment line
||custom-popunder.example^
0.0.0.0 hosts-tracker.example
@@||whitelisted-metrics.example^
||whitelisted-metrics.example^
manga.example.org##.annoying-banner
##.global-ad-box
manga.example.org##.unsupported:has-text(Sponsored)
||thirdparty.example/track.js\$script,third-party
''';

      final snapshot = UblockEngine.compileSources(
        rawSources: {
          'ublock_core': UblockEngine.bundledCoreFilterList,
          'custom': customRules,
        },
        cosmeticFiltering: true,
        httpsOnlyUpgrade: true,
        pausedHosts: const ['trusted-manga.org'],
      );

      expect(snapshot.totalNetworkRules, greaterThan(150));
      expect(snapshot.totalCosmeticRules, greaterThan(25));
      expect(snapshot.nativePayloads.map((p) => p.id), containsAll(['ublock_core', 'custom', 'https_upgrade']));

      // Domain & subdomain blocking
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://pubads.g.doubleclick.net/gampad/ads')),
        isTrue,
      );
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://popads.net/pop.js')),
        isTrue,
      );
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://sub.custom-popunder.example/ad')),
        isTrue,
      );
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://hosts-tracker.example/pixel')),
        isTrue,
      );

      // Exceptions & paused hosts
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://whitelisted-metrics.example/ping')),
        isFalse,
      );
      expect(
        snapshot.shouldBlockUrl(
          Uri.parse('https://doubleclick.net/ad.js'),
          pageHost: 'trusted-manga.org',
          pausedHosts: const {'trusted-manga.org'},
        ),
        isFalse,
      );

      // Cloudflare safety exemption
      expect(
        snapshot.shouldBlockUrl(
          Uri.parse('https://challenges.cloudflare.com/turnstile/v0/api.js'),
        ),
        isFalse,
      );

      // Cosmetic CSS skips procedural :has-text() and keeps safe selectors
      final css = snapshot.cosmeticCssForHost('www.manga.example.org');
      expect(css, contains('.global-ad-box'));
      expect(css, contains('.annoying-banner'));
      expect(css, isNot(contains(':has-text')));

      // Every fallback WebViewContentRule must be valid and within webview_all's 256 limit.
      expect(snapshot.fallbackContentRules.length, lessThanOrEqualTo(256));
      for (final rule in snapshot.fallbackContentRules) {
        expect(rule.isValid, isTrue, reason: 'Invalid fallback rule: ${rule.urlPattern}');
      }

      // Every native WKContentRuleList JSON payload must be valid JSON with ASCII url-filters
      // and end with ignore-previous-rules safety entries.
      final asciiOnly = RegExp(r'^[\x20-\x7e]+$');
      for (final payload in snapshot.nativePayloads) {
        final decoded = jsonDecode(payload.rulesJson) as List<dynamic>;
        expect(decoded, isNotEmpty);
        final lastAction = (decoded.last as Map<String, dynamic>)['action']
            as Map<String, dynamic>;
        expect(lastAction['type'], equals('ignore-previous-rules'));

        for (final item in decoded) {
          final map = item as Map<String, dynamic>;
          final trigger = map['trigger'] as Map<String, dynamic>;
          final filter = trigger['url-filter'] as String;
          expect(asciiOnly.hasMatch(filter), isTrue);
          // No unescaped alternation `|` in WebKit content blocker regexes.
          expect(RegExp(r'(?<!\\)\|').hasMatch(filter), isFalse, reason: filter);
        }
      }
    });

    test('never widens wildcard domain= rules or miscompiles unsupported uBlock modifiers into global blocks', () {
      const trickyRules = '''
||i.imgur.com^\$image,domain=vinaurl.*
||i.imgur.com^\$domain=megalink.*
||r2.dev^\$image,domain=hubcloud.*
||www.youtube.com/watch?\$xhr,1p,replace=/"adPlacements"/"no_ads"/
||clips-manifests-aka.warnermediacdn.com^\$xhr,removeparam=caid,domain=nba.com
||cdn.example.net/img.png\$image,redirect=1x1.gif
||bad.example^\$all,to=~good.example
||ads.example.org^\$third-party
||scoped-tracker.example^\$image,from=news.example.com
@@||cosmetic-only.example^\$ghide
@@||cosmetic-only2.example^\$generichide
''';

      final snapshot = UblockEngine.compileSources(
        rawSources: {
          'ublock_filters': trickyRules,
          'ublock_quick_fixes': '@@||scoped-tracker.example^\$image,domain=news.example.com',
          'custom_user': '@@||custom-allowed.example^',
        },
        cosmeticFiltering: false,
        httpsOnlyUpgrade: false,
      );

      // Wildcard domain= rules must never become global domain blocks.
      expect(snapshot.blockedDomains, isNot(contains('i.imgur.com')));
      expect(snapshot.blockedDomains, isNot(contains('r2.dev')));
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://i.imgur.com/page1.jpg')),
        isFalse,
      );
      expect(
        snapshot.shouldBlockUrl(Uri.parse('https://pub-abc.r2.dev/chapter/1.webp')),
        isFalse,
      );

      // Third-party-only domain rules must not be placed in unconditional blockedDomains.
      expect(snapshot.blockedDomains, isNot(contains('ads.example.org')));

      // Cosmetic-only ghide/generichide exceptions must not whitelist entire domains.
      expect(snapshot.exceptionDomains, isNot(contains('cosmetic-only.example')));
      expect(snapshot.exceptionDomains, isNot(contains('cosmetic-only2.example')));

      final filtersPayload = snapshot.nativePayloads
          .firstWhere((p) => p.id == 'ublock_filters');
      final decoded = jsonDecode(filtersPayload.rulesJson) as List<dynamic>;
      final blockFilters = decoded
          .where((r) => (r['action'] as Map)['type'] == 'block')
          .map((r) => (r['trigger'] as Map)['url-filter'] as String)
          .toList();

      // None of the wildcard-domain or unsupported-modifier rules should produce block triggers.
      expect(blockFilters.any((f) => f.contains('imgur')), isFalse);
      expect(blockFilters.any((f) => f.contains('r2\\.dev')), isFalse);
      expect(blockFilters.any((f) => f.contains('youtube')), isFalse);
      expect(blockFilters.any((f) => f.contains('warnermediacdn')), isFalse);
      expect(blockFilters.any((f) => f.contains('cdn\\.example\\.net')), isFalse);
      expect(blockFilters.any((f) => f.contains('bad\\.example')), isFalse);

      // Valid third-party and from=-scoped rules are preserved accurately.
      expect(
        decoded.any((r) {
          final t = r['trigger'] as Map;
          return (r['action'] as Map)['type'] == 'block' &&
              (t['url-filter'] as String).contains('ads\\.example\\.org') &&
              (t['load-type'] as List?)?.contains('third-party') == true;
        }),
        isTrue,
      );
      expect(
        decoded.any((r) {
          final t = r['trigger'] as Map;
          return (r['action'] as Map)['type'] == 'block' &&
              (t['url-filter'] as String).contains('scoped-tracker\\.example') &&
              (t['if-domain'] as List?)?.contains('*news.example.com') == true;
        }),
        isTrue,
      );

      // Cross-list quick-fixes and custom_user @@ exceptions are appended to other lists.
      final allowFilters = decoded
          .where((r) => (r['action'] as Map)['type'] == 'ignore-previous-rules')
          .map((r) => (r['trigger'] as Map)['url-filter'] as String)
          .toList();
      expect(
        allowFilters.any((f) => f.contains('scoped-tracker\\.example')),
        isTrue,
      );
      expect(
        allowFilters.any((f) => f.contains('custom-allowed\\.example')),
        isTrue,
      );
    });
  });

  group('BrowserPrivacySettings', () {
    test('defaults enable Max Privacy shields and DuckDuckGo search', () {
      const settings = BrowserPrivacySettings();
      expect(settings.ublockEnabled, isTrue);
      expect(settings.cosmeticFiltering, isTrue);
      expect(settings.antiFingerprinting, isTrue);
      expect(settings.blockWebRtcLeak, isTrue);
      expect(settings.stripTrackingParams, isTrue);
      expect(settings.httpsOnlyUpgrade, isTrue);
      expect(settings.blockPopups, isTrue);
      expect(settings.strictReferrer, isTrue);
      expect(settings.searchEngine, equals(BrowserSearchEngine.duckDuckGo));
      expect(
        settings.searchEngine.buildSearchUrl('one piece'),
        contains('duckduckgo.com/?q=one+piece'),
      );
    });

    test('JSON round-trip preserves toggles, OLED, translation, custom rules, bookmarks, and paused hosts', () {
      const original = BrowserPrivacySettings(
        ublockEnabled: true,
        antiFingerprinting: false,
        privateTabsByDefault: true,
        pureOledBlack: true,
        oledDarkenWebPages: true,
        oledExcludedHosts: {'photos.example.org'},
        translateEnabled: true,
        translateTargetLang: 'ja',
        translateBilingual: true,
        autoTranslateHosts: {'raw.manga.jp'},
        searchEngine: BrowserSearchEngine.brave,
        userAgentPreset: BrowserUserAgentPreset.desktopFirefox,
        pausedHosts: {'example.org'},
        enabledFilterLists: {'ublock_core', 'easylist'},
        customFilters: '||ads.example^',
        bookmarks: [
          BrowserBookmark(
            title: 'MangaDex',
            url: 'https://mangadex.org',
            addedAtMs: 1700000000000,
          ),
        ],
      );

      final restored = BrowserPrivacySettings.fromJson(original.toJson());
      expect(restored.ublockEnabled, isTrue);
      expect(restored.antiFingerprinting, isFalse);
      expect(restored.privateTabsByDefault, isTrue);
      expect(restored.pureOledBlack, isTrue);
      expect(restored.oledDarkenWebPages, isTrue);
      expect(restored.oledExcludedHosts, equals({'photos.example.org'}));
      expect(restored.isWebPageOledActiveForHost('www.photos.example.org'), isFalse);
      expect(restored.isWebPageOledActiveForHost('mangadex.org'), isTrue);
      expect(restored.translateEnabled, isTrue);
      expect(restored.translateTargetLang, equals('ja'));
      expect(restored.copyWith(translateEnabled: false).translateEnabled, isFalse);
      expect(restored.translateBilingual, isTrue);
      expect(restored.isHostAutoTranslate('www.raw.manga.jp'), isTrue);
      expect(restored.searchEngine, equals(BrowserSearchEngine.brave));
      expect(restored.userAgentPreset, equals(BrowserUserAgentPreset.desktopFirefox));
      expect(restored.pausedHosts, equals({'example.org'}));
      expect(restored.enabledFilterLists, equals({'ublock_core', 'easylist'}));
      expect(restored.customFilters, equals('||ads.example^'));
      expect(restored.bookmarks.single.url, equals('https://mangadex.org'));
    });

    test('normalizeHost strips www prefix and lowercases', () {
      expect(BrowserPrivacySettings.normalizeHost('WWW.MangaDex.ORG'), equals('mangadex.org'));
    });
  });

  group('PrivacyShieldScripts', () {
    test('builds document-start shield script with Cloudflare bypass safety and OLED support', () {
      const settings = BrowserPrivacySettings(pureOledBlack: true);
      final js = PrivacyShieldScripts.buildDocumentStartScript(
        settings: settings,
        blockedDomains: const ['doubleclick.net', 'popads.net'],
        pausedHosts: const ['trusted.example'],
        globalCosmeticCss: '.adsbygoogle { display: none !important; }',
        sessionSeed: 424242,
      );
      expect(js, contains('challenges.cloudflare.com'));
      expect(js, contains('RTCPeerConnection'));
      expect(js, contains('globalPrivacyControl'));
      expect(js, contains('doubleclick.net'));
      expect(js, contains('AnymeXShield'));
      expect(js, contains('strict-origin-when-cross-origin'));
      expect(js, isNot(contains("'no-referrer'")));
      expect(js, contains('CFG.strictReferrer && !isPaused && !isChallengeFrame'));
      expect(js, contains('__anymexOledEngine'));
      expect(js, contains('#000000'));
    });

    test('builds live OLED toggle script for enable and disable with Cloudflare exemption', () {
      final enableJs = PrivacyShieldScripts.buildOledBlackToggleScript(true);
      final disableJs = PrivacyShieldScripts.buildOledBlackToggleScript(false);
      expect(enableJs, contains('__anymexOledEngine.enable()'));
      expect(enableJs, contains('challenges.cloudflare.com'));
      expect(disableJs, contains('__anymexOledEngine.disable()'));
    });
  });

  group('WebTranslatorService & Scripts', () {
    test('resolves language codes and display names cleanly', () {
      expect(WebTranslateLanguage.fromCode('ja').name, equals('Japanese'));
      expect(WebTranslateLanguage.fromCode('zh-Hant').code, equals('zh-TW'));
      expect(WebTranslateLanguage.fromCode('zh').code, equals('zh-CN'));
      expect(WebTranslateLanguage.displayNameForCode('ko'), equals('Korean'));
      expect(WebTranslateLanguage.displayNameForCode('auto'), equals('Auto'));
    });

    test('parses dict-chrome-ex auto-detect array and explicit source array accurately', () {
      final autoParsed = WebTranslatorService.parseArrayResponse(
        [
          ['Hello World', 'ja'],
          ['Next Chapter', 'ja'],
        ],
        2,
      );
      expect(autoParsed.texts, equals(['Hello World', 'Next Chapter']));
      expect(autoParsed.detectedLangs, equals(['ja', 'ja']));

      final explicitParsed = WebTranslatorService.parseArrayResponse(
        ['Hello World', 'Next Chapter'],
        2,
      );
      expect(explicitParsed.texts, equals(['Hello World', 'Next Chapter']));
      expect(explicitParsed.detectedLangs, equals([null, null]));

      expect(
        () => WebTranslatorService.parseArrayResponse(['Only one'], 2),
        throwsFormatException,
      );
    });

    test('generates start, apply, and restore DOM translation scripts', () {
      final startJs = WebTranslatorScripts.buildStartTranslateScript(
        sessionId: 7,
        bilingual: true,
      );
      expect(startJs, contains('__anymexTranslator'));
      expect(startJs, contains('AnymeXTranslate'));
      expect(startJs, contains('SESSION_ID = 7'));
      expect(startJs, contains('BILINGUAL = true'));
      expect(startJs, contains('characterData: true'));
      expect(startJs, contains('pruneDisconnected'));
      expect(startJs, contains('titleObserver'));

      final applyJs = WebTranslatorScripts.buildApplyTranslationsScript(
        sessionId: 7,
        translations: const {0: 'Title', 1: 'Hello'},
        bilingual: false,
      );
      expect(applyJs, contains('__anymexTranslator.apply(7,'));
      expect(applyJs, contains('"1":"Hello"'));

      expect(
        WebTranslatorScripts.restoreOriginalScript,
        contains('__anymexTranslator.restore()'),
      );
    });
  });
}
