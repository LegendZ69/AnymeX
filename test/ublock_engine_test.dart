import 'dart:convert';

import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/privacy_shield_scripts.dart';
import 'package:anymex/services/browser/ublock_engine.dart';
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

    test('JSON round-trip preserves toggles, custom rules, bookmarks, and paused hosts', () {
      const original = BrowserPrivacySettings(
        ublockEnabled: true,
        antiFingerprinting: false,
        privateTabsByDefault: true,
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
    test('builds document-start shield script with Cloudflare bypass safety', () {
      const settings = BrowserPrivacySettings();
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
      expect(js, contains('no-referrer'));
    });
  });
}
