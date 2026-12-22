import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/native_browser_privacy_bridge.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webview_all/webview_all.dart';

class UblockFilterListMeta {
  const UblockFilterListMeta({
    required this.id,
    required this.name,
    required this.description,
    required this.category,
    this.url,
    this.isBundled = false,
  });

  final String id;
  final String name;
  final String description;
  final String category;
  final String? url;
  final bool isBundled;
}

class UblockFilterListStatus {
  const UblockFilterListStatus({
    required this.id,
    required this.ruleCount,
    this.lastUpdatedMs,
    this.isDownloaded = false,
    this.lastError,
  });

  final String id;
  final int ruleCount;
  final int? lastUpdatedMs;
  final bool isDownloaded;
  final String? lastError;
}

class UblockCompiledSnapshot {
  const UblockCompiledSnapshot({
    required this.nativePayloads,
    required this.fallbackContentRules,
    required this.blockedDomains,
    required this.exceptionDomains,
    required this.blockedUrlSubstrings,
    required this.globalCosmeticSelectors,
    required this.domainCosmeticSelectors,
    required this.totalNetworkRules,
    required this.totalCosmeticRules,
    required this.listRuleCounts,
    required this.jsBlockedDomainsSample,
  });

  final List<NativeRuleListPayload> nativePayloads;
  final List<WebViewContentRule> fallbackContentRules;
  final Set<String> blockedDomains;
  final Set<String> exceptionDomains;
  final List<String> blockedUrlSubstrings;
  final List<String> globalCosmeticSelectors;
  final Map<String, List<String>> domainCosmeticSelectors;
  final int totalNetworkRules;
  final int totalCosmeticRules;
  final Map<String, int> listRuleCounts;
  final List<String> jsBlockedDomainsSample;

  int get totalRuleCount => totalNetworkRules + totalCosmeticRules;

  /// Fast host/URL check used in `onNavigationRequest` for blocking ad
  /// redirects, popunders, and tracker navigations before they load.
  bool shouldBlockUrl(
    Uri uri, {
    String? pageHost,
    Set<String> pausedHosts = const {},
  }) {
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;

    // Never block Cloudflare Turnstile / CAPTCHA challenges.
    if (UblockEngine.isChallengeSafeUrl(uri)) return false;

    final activePageHost =
        BrowserPrivacySettings.normalizeHost(pageHost ?? host);
    if (pausedHosts.contains(activePageHost) ||
        pausedHosts.contains(BrowserPrivacySettings.normalizeHost(host))) {
      return false;
    }

    if (_matchesDomainSet(host, exceptionDomains)) return false;
    if (_matchesDomainSet(host, blockedDomains)) return true;

    final full = uri.toString().toLowerCase();
    for (final sub in blockedUrlSubstrings) {
      if (full.contains(sub)) return true;
    }
    return false;
  }

  String cosmeticCssForHost(String host) {
    final normalized = BrowserPrivacySettings.normalizeHost(host);
    final selectors = <String>[
      ...globalCosmeticSelectors,
    ];
    if (normalized.isNotEmpty) {
      final parts = normalized.split('.');
      for (var i = 0; i <= parts.length - 2; i++) {
        final suffix = parts.sublist(i).join('.');
        final domainSpecific = domainCosmeticSelectors[suffix];
        if (domainSpecific != null) {
          selectors.addAll(domainSpecific);
        }
      }
    }
    if (selectors.isEmpty) return '';
    // Chunk CSS rules into groups of 80 selectors so one bad selector never
    // invalidates the whole stylesheet.
    final buf = StringBuffer();
    const chunk = 80;
    for (var i = 0; i < selectors.length; i += chunk) {
      final end = (i + chunk < selectors.length) ? i + chunk : selectors.length;
      buf.write(selectors.sublist(i, end).join(', '));
      buf.writeln(' { display: none !important; visibility: hidden !important; }');
    }
    return buf.toString();
  }

  static bool _matchesDomainSet(String host, Set<String> domains) {
    if (domains.isEmpty) return false;
    if (domains.contains(host)) return true;
    var dot = host.indexOf('.');
    while (dot != -1 && dot + 1 < host.length) {
      final parent = host.substring(dot + 1);
      if (domains.contains(parent)) return true;
      dot = host.indexOf('.', dot + 1);
    }
    return false;
  }
}

/// Real uBlock Origin filter-list manager, compiler, and URL tracker stripper.
///
/// Combines instant offline core rules with live official uBlock Origin
/// (`uAssets`), EasyList, EasyPrivacy, and Peter Lowe filter lists, compiling
/// them in a background isolate into Apple WebKit `WKContentRuleList` JSON,
/// cross-platform `WebViewContentRule`s, fast Dart domain/URL tables, and
/// cosmetic CSS hiding sheets.
class UblockEngine {
  UblockEngine._();
  static final UblockEngine instance = UblockEngine._();

  static const List<UblockFilterListMeta> builtInLists = [
    UblockFilterListMeta(
      id: 'ublock_core',
      name: 'uBlock Origin Built-in Core (Offline)',
      description:
          'Instant offline protection against ads, manga/anime popunders, trackers, cryptominers & telemetry',
      category: 'Built-in',
      isBundled: true,
    ),
    UblockFilterListMeta(
      id: 'ublock_filters',
      name: 'uBlock filters – Ads',
      description: 'Official uBlock Origin ad & anti-adblock filters (uAssets)',
      category: 'uBlock Origin',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/filters.txt',
    ),
    UblockFilterListMeta(
      id: 'ublock_privacy',
      name: 'uBlock filters – Privacy',
      description: 'Official uBlock Origin tracker & telemetry filters',
      category: 'uBlock Origin',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/privacy.txt',
    ),
    UblockFilterListMeta(
      id: 'ublock_badware',
      name: 'uBlock filters – Badware risks',
      description: 'Blocks malicious domains, scam redirects, and drive-by ads',
      category: 'uBlock Origin',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/badware.txt',
    ),
    UblockFilterListMeta(
      id: 'ublock_quick_fixes',
      name: 'uBlock filters – Quick fixes',
      description: 'Fast-moving breakage & adblock-wall fixes from uAssets',
      category: 'uBlock Origin',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/quick-fixes.txt',
    ),
    UblockFilterListMeta(
      id: 'easylist',
      name: 'EasyList',
      description: 'Primary ad-blocking filter list across the web',
      category: 'Ads',
      url: 'https://easylist.to/easylist/easylist.txt',
    ),
    UblockFilterListMeta(
      id: 'easyprivacy',
      name: 'EasyPrivacy',
      description: 'Blocks web trackers, analytics scripts, and tracking beacons',
      category: 'Privacy',
      url: 'https://easylist.to/easylist/easyprivacy.txt',
    ),
    UblockFilterListMeta(
      id: 'peter_lowe',
      name: "Peter Lowe's Ad & Tracking Server List",
      description: 'Compact, high-signal list of ad & tracking hostnames',
      category: 'Privacy',
      url:
          'https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=1&mimetype=plaintext',
    ),
    UblockFilterListMeta(
      id: 'ublock_annoyances',
      name: 'uBlock filters – Annoyances',
      description: 'Blocks cookie banners, popups, overlays, and newsletter nags',
      category: 'Annoyances',
      url:
          'https://raw.githubusercontent.com/uBlockOrigin/uAssets/master/filters/annoyances-others.txt',
    ),
  ];

  static const Set<String> _trackingQueryParams = {
    'utm_source',
    'utm_medium',
    'utm_campaign',
    'utm_term',
    'utm_content',
    'utm_id',
    'utm_cid',
    'utm_reader',
    'utm_name',
    'utm_social',
    'utm_social-type',
    'fbclid',
    'fb_action_ids',
    'fb_action_types',
    'fb_source',
    'fb_ref',
    'gclid',
    'gclsrc',
    'gbraid',
    'wbraid',
    'dclid',
    'msclkid',
    'yclid',
    'ymclid',
    'ysclid',
    'mc_cid',
    'mc_eid',
    'igshid',
    'igsh',
    'twclid',
    'ttclid',
    'li_fat_id',
    '_hsenc',
    '_hsmi',
    'hsctatracking',
    'mkt_tok',
    'vero_id',
    'vero_conv',
    'oly_anon_id',
    'oly_enc_id',
    'wickedid',
    'ref_src',
    'ref_url',
    'si',
    'spm',
    'scm',
    '_ga',
    '_gl',
    '_ke',
    's_cid',
    'icid',
    'ncid',
    'rb_clickid',
    'epik',
    'guccounter',
    'guce_referrer',
    'guce_referrer_sig',
    'pk_campaign',
    'pk_kwd',
    'pk_source',
    'pk_medium',
    'mtm_campaign',
    'mtm_source',
    'mtm_medium',
    'trk',
    'trkCampaign',
    'sc_campaign',
    'sc_channel',
    'sc_content',
    'sc_medium',
    'sc_outcome',
    'sc_geo',
    'sc_country',
  };

  /// Strips known tracking query parameters from [uri] without altering
  /// functional parameters. Returns `null` if nothing changed.
  static Uri? stripTrackingParameters(Uri uri) {
    if (!uri.hasQuery || uri.queryParametersAll.isEmpty) return null;
    if (isChallengeSafeUrl(uri)) return null;

    var removedAny = false;
    final kept = <String, List<String>>{};
    uri.queryParametersAll.forEach((key, values) {
      final lower = key.toLowerCase();
      if (_trackingQueryParams.contains(lower) || lower.startsWith('utm_')) {
        removedAny = true;
      } else {
        kept[key] = values;
      }
    });
    if (!removedAny) return null;

    if (kept.isEmpty) {
      return uri.replace(query: '').removeFragment().replace(
            fragment: uri.hasFragment ? uri.fragment : null,
          );
    }
    return uri.replace(queryParameters: kept);
  }

  static bool isChallengeSafeUrl(Uri uri) {
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    if (host == 'challenges.cloudflare.com' ||
        host.endsWith('.challenges.cloudflare.com') ||
        host == 'hcaptcha.com' ||
        host.endsWith('.hcaptcha.com') ||
        host == 'recaptcha.net' ||
        host.endsWith('.recaptcha.net') ||
        host == 'arkoselabs.com' ||
        host.endsWith('.arkoselabs.com') ||
        host == 'funcaptcha.com' ||
        host.endsWith('.funcaptcha.com')) {
      return true;
    }
    if ((host == 'www.google.com' || host == 'www.gstatic.com') &&
        path.contains('recaptcha')) {
      return true;
    }
    if (path.contains('/cdn-cgi/challenge-platform') ||
        path.contains('/cdn-cgi/l/chk_') ||
        path.contains('/cdn-cgi/bm/')) {
      return true;
    }
    return false;
  }

  UblockCompiledSnapshot? _cachedSnapshot;
  String _cachedConfigKey = '';
  final Map<String, UblockFilterListStatus> _listStatuses = {};
  bool _isUpdatingLists = false;

  bool get isUpdatingLists => _isUpdatingLists;
  UblockCompiledSnapshot? get currentSnapshot => _cachedSnapshot;
  Map<String, UblockFilterListStatus> get listStatuses =>
      Map.unmodifiable(_listStatuses);

  static String get bundledCoreFilterList => _bundledCoreFilterList;

  /// Synchronously compiles raw filter-list text into a [UblockCompiledSnapshot].
  static UblockCompiledSnapshot compileSources({
    required Map<String, String> rawSources,
    bool cosmeticFiltering = true,
    bool httpsOnlyUpgrade = true,
    List<String> pausedHosts = const [],
  }) {
    return _compileInIsolate(
      _CompileRequest(
        rawSources: rawSources,
        cosmeticFiltering: cosmeticFiltering,
        httpsOnlyUpgrade: httpsOnlyUpgrade,
        pausedHosts: pausedHosts,
      ),
    );
  }

  Future<Directory> _listsDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'browser', 'ublock_lists'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<UblockCompiledSnapshot> ensureCompiled(
    BrowserPrivacySettings settings, {
    bool forceRecompile = false,
  }) async {
    final dir = await _listsDir();
    final rawSources = <String, String>{};
    final metaFingerprint = StringBuffer()
      ..write(settings.ublockEnabled)
      ..write('|')
      ..write(settings.cosmeticFiltering)
      ..write('|')
      ..write(settings.httpsOnlyUpgrade)
      ..write('|')
      ..write((settings.pausedHosts.toList()..sort()).join(','))
      ..write('|')
      ..write((settings.enabledFilterLists.toList()..sort()).join(','))
      ..write('|')
      ..write(settings.customFilters);

    if (settings.enabledFilterLists.contains('ublock_core')) {
      rawSources['ublock_core'] = _bundledCoreFilterList;
      _listStatuses['ublock_core'] = const UblockFilterListStatus(
        id: 'ublock_core',
        ruleCount: 0,
        isDownloaded: true,
      );
    }

    var missingRemoteLists = false;
    for (final meta in builtInLists) {
      if (meta.isBundled || !settings.enabledFilterLists.contains(meta.id)) {
        continue;
      }
      final file = File(p.join(dir.path, '${meta.id}.txt'));
      if (await file.exists()) {
        final stat = await file.stat();
        final content = await file.readAsString();
        rawSources[meta.id] = content;
        metaFingerprint
          ..write('|')
          ..write(meta.id)
          ..write(':')
          ..write(stat.modified.millisecondsSinceEpoch)
          ..write(':')
          ..write(stat.size);
        _listStatuses[meta.id] = UblockFilterListStatus(
          id: meta.id,
          ruleCount: _listStatuses[meta.id]?.ruleCount ?? 0,
          lastUpdatedMs: stat.modified.millisecondsSinceEpoch,
          isDownloaded: true,
        );
      } else {
        missingRemoteLists = true;
        _listStatuses[meta.id] = UblockFilterListStatus(
          id: meta.id,
          ruleCount: 0,
          isDownloaded: false,
        );
      }
    }

    if (settings.customFilters.trim().isNotEmpty) {
      rawSources['custom_user'] = settings.customFilters;
    }

    final key = sha256.convert(utf8.encode(metaFingerprint.toString())).toString();
    if (!forceRecompile && _cachedSnapshot != null && _cachedConfigKey == key) {
      return _cachedSnapshot!;
    }

    final compiled = await Isolate.run(
      () => _compileInIsolate(
        _CompileRequest(
          rawSources: rawSources,
          cosmeticFiltering: settings.cosmeticFiltering,
          httpsOnlyUpgrade: settings.httpsOnlyUpgrade,
          pausedHosts: settings.pausedHosts.toList()..sort(),
        ),
      ),
    );

    _cachedSnapshot = compiled;
    _cachedConfigKey = key;

    for (final entry in compiled.listRuleCounts.entries) {
      final prev = _listStatuses[entry.key];
      _listStatuses[entry.key] = UblockFilterListStatus(
        id: entry.key,
        ruleCount: entry.value,
        lastUpdatedMs: prev?.lastUpdatedMs,
        isDownloaded: prev?.isDownloaded ?? true,
        lastError: prev?.lastError,
      );
    }

    // Trigger non-blocking background fetch on first launch if remote lists
    // haven't been downloaded yet.
    if (missingRemoteLists && !_isUpdatingLists) {
      unawaited(updateRemoteFilterLists(settings));
    }

    return compiled;
  }

  /// Downloads fresh copies of all enabled official uBlock Origin / EasyList /
  /// EasyPrivacy / Peter Lowe filter lists and recompiles.
  Future<({int updated, int failed})> updateRemoteFilterLists(
    BrowserPrivacySettings settings, {
    void Function(String listName, int done, int total)? onProgress,
  }) async {
    if (_isUpdatingLists) return (updated: 0, failed: 0);
    _isUpdatingLists = true;
    var updated = 0;
    var failed = 0;

    try {
      final dir = await _listsDir();
      final targets = builtInLists
          .where((m) =>
              !m.isBundled &&
              m.url != null &&
              settings.enabledFilterLists.contains(m.id))
          .toList();

      final client = http.Client();
      try {
        for (var i = 0; i < targets.length; i++) {
          final meta = targets[i];
          onProgress?.call(meta.name, i, targets.length);
          try {
            final res = await client
                .get(
                  Uri.parse(meta.url!),
                  headers: const {
                    'User-Agent': 'AnymeX-uBlock-Engine/1.0',
                    'Accept': 'text/plain,*/*',
                  },
                )
                .timeout(const Duration(seconds: 20));
            if (res.statusCode == 200 && res.body.length > 100) {
              final file = File(p.join(dir.path, '${meta.id}.txt'));
              await file.writeAsString(res.body, flush: true);
              updated++;
              _listStatuses[meta.id] = UblockFilterListStatus(
                id: meta.id,
                ruleCount: _listStatuses[meta.id]?.ruleCount ?? 0,
                lastUpdatedMs: DateTime.now().millisecondsSinceEpoch,
                isDownloaded: true,
              );
            } else {
              failed++;
              _listStatuses[meta.id] = UblockFilterListStatus(
                id: meta.id,
                ruleCount: _listStatuses[meta.id]?.ruleCount ?? 0,
                lastUpdatedMs: _listStatuses[meta.id]?.lastUpdatedMs,
                isDownloaded: _listStatuses[meta.id]?.isDownloaded ?? false,
                lastError: 'HTTP ${res.statusCode}',
              );
            }
          } catch (e) {
            failed++;
            _listStatuses[meta.id] = UblockFilterListStatus(
              id: meta.id,
              ruleCount: _listStatuses[meta.id]?.ruleCount ?? 0,
              lastUpdatedMs: _listStatuses[meta.id]?.lastUpdatedMs,
              isDownloaded: _listStatuses[meta.id]?.isDownloaded ?? false,
              lastError: e.toString(),
            );
          }
        }
      } finally {
        client.close();
      }

      if (updated > 0) {
        await ensureCompiled(settings, forceRecompile: true);
      }
    } finally {
      _isUpdatingLists = false;
    }

    return (updated: updated, failed: failed);
  }
}

class _CompileRequest {
  const _CompileRequest({
    required this.rawSources,
    required this.cosmeticFiltering,
    required this.httpsOnlyUpgrade,
    required this.pausedHosts,
  });

  final Map<String, String> rawSources;
  final bool cosmeticFiltering;
  final bool httpsOnlyUpgrade;
  final List<String> pausedHosts;
}

final RegExp _asciiOnlyRe = RegExp(r'^[\x20-\x7e]+$');
final RegExp _validDomainRe =
    RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$');
final RegExp _hostsLineRe =
    RegExp(r'^(?:0\.0\.0\.0|127\.0\.0\.1)\s+([a-z0-9.-]+)');

bool _isSafeCssSelector(String selector) {
  final s = selector.trim();
  if (s.isEmpty || s.length > 400) return false;
  if (!_asciiOnlyRe.hasMatch(s)) return false;
  // Exclude uBlock/ABP procedural or extended selectors unsupported by WebKit CSS.
  if (s.contains(':has-text') ||
      s.contains(':-abp-') ||
      s.contains(':xpath') ||
      s.contains(':upward') ||
      s.contains(':style(') ||
      s.contains(':remove(') ||
      s.contains(':matches-') ||
      s.contains(':watch-attr') ||
      s.contains(':min-text-length') ||
      s.contains(':others') ||
      s.contains('##') ||
      s.contains('#@#') ||
      s.contains('{') ||
      s.contains('}') ||
      s.contains(';')) {
    return false;
  }
  return true;
}

/// Escapes a literal string into WebKit `WKContentRuleList`-safe regex syntax
/// (ASCII-only, no alternation `|`, no `{n,m}` quantifiers, no lookarounds).
String _escapeWebKitRegex(String input) {
  final buf = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    switch (ch) {
      case r'\':
      case '.':
      case '+':
      case '?':
      case '^':
      case r'$':
      case '(':
      case ')':
      case '[':
      case ']':
      case '{':
      case '}':
      case '|':
        buf.write(r'\');
        buf.write(ch);
        break;
      case '*':
        buf.write('.*');
        break;
      default:
        buf.write(ch);
    }
  }
  return buf.toString();
}

List<Map<String, dynamic>> _buildSafetyAllowRules(List<String> pausedHosts) {
  final rules = <Map<String, dynamic>>[
    // Never block Cloudflare Managed Challenge / Turnstile / CAPTCHAs.
    {
      'trigger': {
        'url-filter': r'^https?://([^:/]+\.)?challenges\.cloudflare\.com[:/?#]',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://.*/cdn-cgi/challenge-platform/',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://.*/cdn-cgi/l/chk_',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://([^:/]+\.)?hcaptcha\.com[:/?#]',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://([^:/]+\.)?recaptcha\.net[:/?#]',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://www\.google\.com/recaptcha/',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
    {
      'trigger': {
        'url-filter': r'^https?://www\.gstatic\.com/recaptcha/',
      },
      'action': {'type': 'ignore-previous-rules'},
    },
  ];

  // Honor user's per-site paused hosts via WebKit if-domain allow rules.
  final validPaused = pausedHosts
      .map((h) => BrowserPrivacySettings.normalizeHost(h))
      .where((h) => _validDomainRe.hasMatch(h))
      .map((h) => '*$h')
      .toList();
  if (validPaused.isNotEmpty) {
    // WebKit permits large arrays in if-domain; chunk at 32 for safety.
    for (var i = 0; i < validPaused.length; i += 32) {
      final end = (i + 32 < validPaused.length) ? i + 32 : validPaused.length;
      rules.add({
        'trigger': {
          'url-filter': '.*',
          'if-domain': validPaused.sublist(i, end),
        },
        'action': {'type': 'ignore-previous-rules'},
      });
    }
  }
  return rules;
}

UblockCompiledSnapshot _compileInIsolate(_CompileRequest req) {
  final blockedDomains = <String>{};
  final exceptionDomains = <String>{};
  final blockedSubstrings = <String>{};
  final globalCosmetic = <String>[];
  final globalCosmeticSeen = <String>{};
  final domainCosmetic = <String, List<String>>{};
  final listRuleCounts = <String, int>{};
  final nativePayloads = <NativeRuleListPayload>[];
  final pendingNativeLists = <({
    String id,
    List<Map<String, dynamic>> wkRules,
    List<Map<String, dynamic>> wkAllowRules,
  })>[];
  final quickFixesAllowRules = <Map<String, dynamic>>[];
  final customUserAllowRules = <Map<String, dynamic>>[];

  // Safety cap per WKContentRuleList JSON bundle (WebKit handles up to 150k,
  // keeping chunks <= 35k keeps compile time fast and memory lean).
  const maxRulesPerWebKitList = 35000;
  var totalNetworkRules = 0;
  var totalCosmeticRules = 0;

  final safetyAllowRules = _buildSafetyAllowRules(req.pausedHosts);

  for (final entry in req.rawSources.entries) {
    final listId = entry.key;
    final rawText = entry.value;
    final wkRules = <Map<String, dynamic>>[];
    final wkAllowRules = <Map<String, dynamic>>[];
    final wkCssBucket = <String>[];
    var countForList = 0;

    final lines = const LineSplitter().convert(rawText);
    for (var rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty ||
          line.startsWith('!') ||
          line.startsWith('[') ||
          line.startsWith('# ')) {
        continue;
      }

      // Skip scriptlet / HTML / responseheader / cosmetic exception syntax
      if (line.contains('##+js(') ||
          line.contains('#@#') ||
          line.contains('#?#') ||
          line.contains('##^') ||
          line.contains(r'$redirect') ||
          line.contains(r'$csp=') ||
          line.contains(r'$removeparam')) {
        continue;
      }

      // 1) Cosmetic hiding rules (`##selector` or `domain1,domain2##selector`)
      final cosmeticIdx = line.indexOf('##');
      if (cosmeticIdx != -1) {
        if (!req.cosmeticFiltering) continue;
        final domainsPart = line.substring(0, cosmeticIdx).trim();
        final selector = line.substring(cosmeticIdx + 2).trim();
        if (!_isSafeCssSelector(selector)) continue;

        countForList++;
        totalCosmeticRules++;
        if (domainsPart.isEmpty) {
          if (globalCosmetic.length < 400 && globalCosmeticSeen.add(selector)) {
            globalCosmetic.add(selector);
            if (wkCssBucket.length < 220) {
              wkCssBucket.add(selector);
            }
          }
        } else {
          final domTokens = domainsPart.split(',');
          final positiveDomains = <String>[];
          var hasNegative = false;
          for (final d in domTokens) {
            final clean = d.trim().toLowerCase();
            if (clean.isEmpty) continue;
            if (clean.startsWith('~')) {
              hasNegative = true;
              continue;
            }
            if (_validDomainRe.hasMatch(clean)) {
              positiveDomains.add(clean);
            }
          }
          if (!hasNegative && positiveDomains.isNotEmpty) {
            for (final d in positiveDomains) {
              final bucket = domainCosmetic.putIfAbsent(d, () => <String>[]);
              if (bucket.length < 40 && !bucket.contains(selector)) {
                bucket.add(selector);
              }
            }
            if (wkRules.length < maxRulesPerWebKitList - 1000 &&
                positiveDomains.length <= 16) {
              wkRules.add({
                'trigger': {
                  'url-filter': '.*',
                  'if-domain': positiveDomains.map((d) => '*$d').toList(),
                },
                'action': {
                  'type': 'css-display-none',
                  'selector': selector,
                },
              });
            }
          }
        }
        continue;
      }

      // 2) Hosts-file lines (`0.0.0.0 tracker.example.com`)
      final hostsMatch = _hostsLineRe.firstMatch(line);
      if (hostsMatch != null) {
        final dom = hostsMatch.group(1)!.toLowerCase();
        if (_validDomainRe.hasMatch(dom)) {
          blockedDomains.add(dom);
          countForList++;
          totalNetworkRules++;
          if (wkRules.length < maxRulesPerWebKitList - 1000) {
            wkRules.add({
              'trigger': {
                'url-filter':
                    '^https?://([^:/]+\\.)?${_escapeWebKitRegex(dom)}[:/?#]',
              },
              'action': {'type': 'block'},
            });
          }
        }
        continue;
      }

      // 3) Network filter rules (ABP / uBlock Origin syntax)
      var isException = false;
      var body = line;
      if (body.startsWith('@@')) {
        isException = true;
        body = body.substring(2);
      }

      // Separate `$options`
      String patternPart = body;
      String optionsPart = '';
      final dollarIdx = body.lastIndexOf(r'$');
      if (dollarIdx > 0) {
        patternPart = body.substring(0, dollarIdx);
        optionsPart = body.substring(dollarIdx + 1);
      }

      if (patternPart.isEmpty ||
          patternPart.length > 300 ||
          !_asciiOnlyRe.hasMatch(patternPart)) {
        continue;
      }
      // Skip raw regex rules `/regex/` for WebKit safety.
      if (patternPart.startsWith('/') && patternPart.endsWith('/') && patternPart.length > 2) {
        continue;
      }

      final resourceTypes = <String>{};
      String? loadType;
      final ifDomains = <String>[];
      final unlessDomains = <String>[];
      var caseSensitive = false;
      var unsupportedOption = false;

      if (optionsPart.isNotEmpty) {
        for (final rawOpt in optionsPart.split(',')) {
          final opt = rawOpt.trim().toLowerCase();
          if (opt.isEmpty) continue;
          if (opt == 'third-party' || opt == '3p') {
            loadType = 'third-party';
          } else if (opt == '~third-party' || opt == 'first-party' || opt == '1p') {
            loadType = 'first-party';
          } else if (opt == 'script') {
            resourceTypes.add('script');
          } else if (opt == 'image') {
            resourceTypes.add('image');
          } else if (opt == 'stylesheet' || opt == 'css') {
            resourceTypes.add('style-sheet');
          } else if (opt == 'xmlhttprequest' || opt == 'xhr' || opt == 'fetch' || opt == 'ping' || opt == 'beacon' || opt == 'websocket') {
            resourceTypes.add('raw');
          } else if (opt == 'font') {
            resourceTypes.add('font');
          } else if (opt == 'media') {
            resourceTypes.add('media');
          } else if (opt == 'subdocument' || opt == 'frame') {
            resourceTypes.add('document');
          } else if (opt == 'popup') {
            resourceTypes.add('popup');
          } else if (opt == 'document' || opt == 'doc') {
            if (isException) {
              // Document-level exception handled via domain allow.
              resourceTypes.add('document');
            } else {
              unsupportedOption = true;
              break;
            }
          } else if (opt.startsWith('domain=') || opt.startsWith('from=')) {
            final rawDomains = opt.startsWith('domain=')
                ? opt.substring(7)
                : opt.substring(5);
            final vals = rawDomains.split('|');
            var hasPositive = false;
            var hasNegative = false;
            var invalidNegative = false;
            for (final v in vals) {
              if (v.isEmpty) continue;
              if (v.startsWith('~')) {
                hasNegative = true;
                final clean = v.substring(1);
                if (_validDomainRe.hasMatch(clean)) {
                  unlessDomains.add('*$clean');
                } else {
                  invalidNegative = true;
                }
              } else {
                hasPositive = true;
                if (_validDomainRe.hasMatch(v)) {
                  ifDomains.add('*$v');
                }
              }
            }
            // Never widen a domain-scoped rule into a global block rule when
            // wildcard/TLD domains (e.g. `domain=vinaurl.*`) or negated
            // exclusions cannot be represented in WebKit.
            if ((hasPositive && hasNegative) ||
                (hasPositive && ifDomains.isEmpty) ||
                (hasNegative && invalidNegative)) {
              unsupportedOption = true;
              break;
            }
          } else if (opt == 'match-case') {
            caseSensitive = true;
          } else if (opt == 'important' || opt == 'all') {
            // Accepted without altering WebKit trigger semantics.
          } else {
            // Skip any unsupported uBlock/ABP modifier (such as `replace=`,
            // `removeparam=`, `redirect=`, `rewrite=`, `urlskip=`, `to=`,
            // `denyallow=`, `method=`, `csp=`, `ghide`/`generichide`,
            // `badfilter`, or negated resource types) so it is never silently
            // converted into an over-broad block or allow rule.
            unsupportedOption = true;
            break;
          }
        }
      }

      if (unsupportedOption) continue;
      // WebKit forbids both if-domain and unless-domain in one trigger.
      if (ifDomains.isNotEmpty && unlessDomains.isNotEmpty) continue;
      if (ifDomains.length > 32 || unlessDomains.length > 32) continue;

      String? wkUrlFilter;

      // Case A: Domain anchor `||example.com^` or `||example.com/path`
      if (patternPart.startsWith('||')) {
        final rest = patternPart.substring(2);
        var hostEnd = rest.length;
        for (var i = 0; i < rest.length; i++) {
          final c = rest[i];
          if (c == '^' || c == '/' || c == '?' || c == '*' || c == ':') {
            hostEnd = i;
            break;
          }
        }
        final dom = rest.substring(0, hostEnd).toLowerCase();
        if (!_validDomainRe.hasMatch(dom)) continue;
        final tail = rest.substring(hostEnd);

        // Pure domain rule (`||ads.example.com^` or `||ads.example.com`)
        if (tail.isEmpty || tail == '^') {
          if (isException) {
            if (ifDomains.isEmpty && resourceTypes.isEmpty && loadType == null) {
              exceptionDomains.add(dom);
            }
          } else {
            if (ifDomains.isEmpty &&
                unlessDomains.isEmpty &&
                resourceTypes.isEmpty &&
                loadType == null) {
              blockedDomains.add(dom);
            }
          }
          wkUrlFilter =
              '^https?://([^:/]+\\.)?${_escapeWebKitRegex(dom)}[:/?#]';
        } else {
          // Domain + path (`||example.com/ads/*`)
          final cleanedTail = tail.replaceAll('^', '[:/?#]');
          final escapedTail = _escapeWebKitRegex(
            tail.replaceAll('^', ''),
          );
          if (cleanedTail.contains('[:/?#]') && tail.startsWith('^')) {
            final afterCaret = _escapeWebKitRegex(tail.substring(1));
            wkUrlFilter =
                '^https?://([^:/]+\\.)?${_escapeWebKitRegex(dom)}[:/?#]$afterCaret';
          } else {
            wkUrlFilter =
                '^https?://([^:/]+\\.)?${_escapeWebKitRegex(dom)}$escapedTail';
          }
        }
      } else if (patternPart.startsWith('|http://') ||
          patternPart.startsWith('|https://')) {
        final cleaned = patternPart.substring(1).replaceAll('^', '');
        wkUrlFilter = '^${_escapeWebKitRegex(cleaned)}';
      } else if (patternPart.startsWith('/') && patternPart.length >= 6) {
        final cleaned = patternPart.replaceAll('^', '');
        if (!isException &&
            ifDomains.isEmpty &&
            unlessDomains.isEmpty &&
            resourceTypes.isEmpty &&
            loadType == null &&
            !cleaned.contains('*') &&
            blockedSubstrings.length < 250) {
          blockedSubstrings.add(cleaned.toLowerCase());
        }
        wkUrlFilter = '^https?://.*${_escapeWebKitRegex(cleaned)}';
      } else {
        continue;
      }

      if (wkUrlFilter.length > 512) continue;

      final trigger = <String, dynamic>{
        'url-filter': wkUrlFilter,
      };
      if (caseSensitive) {
        trigger['url-filter-is-case-sensitive'] = true;
      }
      if (resourceTypes.isNotEmpty) {
        trigger['resource-type'] = resourceTypes.toList();
      }
      if (loadType != null) {
        trigger['load-type'] = [loadType];
      }
      if (ifDomains.isNotEmpty) {
        trigger['if-domain'] = ifDomains;
      } else if (unlessDomains.isNotEmpty) {
        trigger['unless-domain'] = unlessDomains;
      }

      countForList++;
      totalNetworkRules++;

      if (isException) {
        final allowRule = <String, dynamic>{
          'trigger': trigger,
          'action': {'type': 'ignore-previous-rules'},
        };
        if (wkAllowRules.length < 3000) {
          wkAllowRules.add(allowRule);
        }
        if (listId == 'ublock_quick_fixes' &&
            quickFixesAllowRules.length < 300) {
          quickFixesAllowRules.add(allowRule);
        } else if (listId == 'custom_user' &&
            customUserAllowRules.length < 300) {
          customUserAllowRules.add(allowRule);
        }
      } else {
        if (wkRules.length < maxRulesPerWebKitList - 1000) {
          wkRules.add({
            'trigger': trigger,
            'action': {'type': 'block'},
          });
        }
      }
    }

    // Add batched global cosmetic hiding rules (1 rule per 40 selectors).
    if (req.cosmeticFiltering && wkCssBucket.isNotEmpty) {
      const selChunk = 40;
      for (var i = 0; i < wkCssBucket.length; i += selChunk) {
        final end = (i + selChunk < wkCssBucket.length)
            ? i + selChunk
            : wkCssBucket.length;
        wkRules.add({
          'trigger': {'url-filter': '.*'},
          'action': {
            'type': 'css-display-none',
            'selector': wkCssBucket.sublist(i, end).join(', '),
          },
        });
      }
    }

    listRuleCounts[listId] = countForList;

    if (wkRules.isNotEmpty) {
      pendingNativeLists.add((
        id: listId,
        wkRules: wkRules,
        wkAllowRules: wkAllowRules,
      ));
    }
  }

  for (final pending in pendingNativeLists) {
    // Order matters in WebKit: block/hide rules -> list allow rules ->
    // cross-list unbreak/user allow rules -> safety allow rules.
    final combined = <Map<String, dynamic>>[
      ...pending.wkRules,
      ...pending.wkAllowRules,
      if (pending.id != 'ublock_quick_fixes') ...quickFixesAllowRules,
      if (pending.id != 'custom_user') ...customUserAllowRules,
      ...safetyAllowRules,
    ];
    final encoded = jsonEncode(combined);
    final hash =
        sha256.convert(utf8.encode(encoded)).toString().substring(0, 12);
    nativePayloads.add(
      NativeRuleListPayload(
        id: pending.id,
        hash: hash,
        rulesJson: encoded,
      ),
    );
  }

  // Optional HTTPS-Only native WebKit upgrade rule list (keeps localhost/LAN HTTP untouched).
  if (req.httpsOnlyUpgrade) {
    final httpsRules = <Map<String, dynamic>>[
      {
        'trigger': {
          'url-filter': r'^http://.*',
          'unless-domain': ['localhost', '*local', '*lan', '127.0.0.1'],
        },
        'action': {'type': 'make-https'},
      },
      ...safetyAllowRules,
    ];
    final encoded = jsonEncode(httpsRules);
    final hash =
        sha256.convert(utf8.encode(encoded)).toString().substring(0, 12);
    nativePayloads.add(
      NativeRuleListPayload(
        id: 'https_upgrade',
        hash: hash,
        rulesJson: encoded,
      ),
    );
  }

  // Build compact <= 256 WebViewContentRule list for Android/Windows/Linux fallback.
  final fallbackRules = <WebViewContentRule>[];
  if (req.httpsOnlyUpgrade) {
    fallbackRules.add(
      WebViewContentRule(
        urlPattern: 'http://*',
        action: WebViewContentRuleAction.upgradeToHttps,
        unlessDomains: const ['localhost', '127.0.0.1'],
      ),
    );
  }
  for (final dom in _corePriorityDomains) {
    if (fallbackRules.length >= 230) break;
    fallbackRules.add(
      WebViewContentRule(
        urlPattern: '*://*$dom/*',
        action: WebViewContentRuleAction.block,
      ),
    );
  }
  if (req.cosmeticFiltering && globalCosmetic.isNotEmpty) {
    final safeSel = globalCosmetic.take(40).join(', ');
    if (safeSel.length <= 4000) {
      fallbackRules.add(
        WebViewContentRule(
          urlPattern: '*',
          action: WebViewContentRuleAction.hideElements,
          selector: safeSel,
        ),
      );
    }
  }
  // Always keep Cloudflare & paused hosts allowed in fallback too.
  fallbackRules.add(
    WebViewContentRule(
      urlPattern: '*://challenges.cloudflare.com/*',
      action: WebViewContentRuleAction.allow,
    ),
  );
  fallbackRules.add(
    WebViewContentRule(
      urlPattern: '*/cdn-cgi/challenge-platform/*',
      action: WebViewContentRuleAction.allow,
    ),
  );
  final validPaused = req.pausedHosts
      .map(BrowserPrivacySettings.normalizeHost)
      .where(_validDomainRe.hasMatch)
      .map((h) => '*$h')
      .take(32)
      .toList();
  if (validPaused.isNotEmpty && fallbackRules.length < 256) {
    fallbackRules.add(
      WebViewContentRule(
        urlPattern: '*',
        action: WebViewContentRuleAction.allow,
        ifDomains: validPaused,
      ),
    );
  }

  // Build compact domain sample for live JS fetch/XHR/beacon shield & counter
  // (prioritizes core ad/tracker/popunder domains + up to 1,200 total domains).
  final jsDomains = <String>{
    ..._corePriorityDomains,
  };
  for (final d in blockedDomains) {
    if (jsDomains.length >= 1200) break;
    if (!exceptionDomains.contains(d)) {
      jsDomains.add(d);
    }
  }

  return UblockCompiledSnapshot(
    nativePayloads: nativePayloads,
    fallbackContentRules: fallbackRules,
    blockedDomains: blockedDomains,
    exceptionDomains: exceptionDomains,
    blockedUrlSubstrings: blockedSubstrings.toList(),
    globalCosmeticSelectors: globalCosmetic,
    domainCosmeticSelectors: domainCosmetic,
    totalNetworkRules: totalNetworkRules,
    totalCosmeticRules: totalCosmeticRules,
    listRuleCounts: listRuleCounts,
    jsBlockedDomainsSample: jsDomains.toList(),
  );
}

const List<String> _corePriorityDomains = [
  // Major Ad Networks
  'doubleclick.net',
  'googlesyndication.com',
  'googleadservices.com',
  'adservice.google.com',
  'pagead2.googlesyndication.com',
  'adnxs.com',
  'amazon-adsystem.com',
  'criteo.com',
  'criteo.net',
  'taboola.com',
  'outbrain.com',
  'mgid.com',
  'pubmatic.com',
  'rubiconproject.com',
  'openx.net',
  'casalemedia.com',
  'indexww.com',
  'smartadserver.com',
  'advertising.com',
  'adsrvr.org',
  'adform.net',
  'adroll.com',
  'bidswitch.net',
  'sharethrough.com',
  'triplelift.com',
  'spotxchange.com',
  'yieldmo.com',
  '33across.com',
  'media.net',
  'revcontent.com',
  'zemanta.com',
  'lijit.com',
  'sovrn.com',
  'teads.tv',
  'unityads.unity3d.com',
  'applovin.com',
  'vungle.com',
  'inmobi.com',
  'mopub.com',
  'flurry.com',
  // Manga / Anime / Streaming Popunder & Aggressive Ad Networks
  'popads.net',
  'popcash.net',
  'propellerads.com',
  'propellerclick.com',
  'exoclick.com',
  'exosrv.com',
  'realsrv.com',
  'syndication.exdynsrv.com',
  'exdynsrv.com',
  'juicyads.com',
  'adsterra.com',
  'effectivegatecpm.com',
  'highperformanceformat.com',
  'profitablegatecpm.com',
  'topcreativeformat.com',
  'hilltopads.net',
  'clickadu.com',
  'adcash.com',
  'acscdn.com',
  'acint.net',
  'trafficjunky.net',
  'trafficstars.com',
  'tsyndicate.com',
  'tsdtocl.com',
  'admaven.com',
  'monetag.com',
  'alwingulla.com',
  'onclickalgo.com',
  'onclickmax.com',
  'onclicksuper.com',
  'pushame.com',
  'pushub.net',
  'notifpush.com',
  'galaksion.com',
  'a-ads.com',
  'coinzilla.com',
  'bitmedia.io',
  'adspyglass.com',
  'magsrv.com',
  'a.magsrv.com',
  'ad-score.com',
  'plugrush.com',
  'ero-advertising.com',
  'dtscout.com',
  'bnhtml.com',
  'bet365.com',
  '1xbet.com',
  'onclkds.com',
  'deloplen.com',
  'dolohen.com',
  'chaturbate.com',
  'stripchat.com',
  'bongacams.com',
  'livejasmin.com',
  // Analytics, Trackers & Fingerprinting
  'google-analytics.com',
  'googletagmanager.com',
  'googletagservices.com',
  'analytics.google.com',
  'stats.g.doubleclick.net',
  'scorecardresearch.com',
  'quantserve.com',
  'quantcount.com',
  'hotjar.com',
  'hotjar.io',
  'clarity.ms',
  'mixpanel.com',
  'segment.io',
  'segment.com',
  'amplitude.com',
  'fullstory.com',
  'mouseflow.com',
  'crazyegg.com',
  'luckyorange.com',
  'heap.io',
  'heapanalytics.com',
  'newrelic.com',
  'nr-data.net',
  'browser-intake-datadoghq.com',
  'sentry.io',
  'bugsnag.com',
  'logrocket.io',
  'fpjs.io',
  'fingerprintjs.com',
  'fpnpmcdn.net',
  'omtrdc.net',
  'demdex.net',
  '2o7.net',
  'everesttech.net',
  'krxd.net',
  'bluekai.com',
  'rlcdn.com',
  'tapad.com',
  'exelator.com',
  'agkn.com',
  'eyeota.net',
  'crwdcntrl.net',
  'addthis.com',
  'sharethis.com',
  'chartbeat.com',
  'chartbeat.net',
  'parsely.com',
  'branch.io',
  'app.link',
  'appsflyer.com',
  'adjust.com',
  'kochava.com',
  'singular.net',
  'onesignal.com',
  'pushwoosh.com',
  'braze.com',
  'intercom.io',
  'drift.com',
  'hubspot.com',
  'hs-analytics.net',
  'hs-scripts.com',
  'hsforms.net',
  'marketo.net',
  'mktoresp.com',
  'pardot.com',
  'optimizely.com',
  'vwo.com',
  'visualwebsiteoptimizer.com',
  'abtasty.com',
  'kameleoon.eu',
  'permutive.com',
  'id5-sync.com',
  'liadm.com',
  'intentiq.com',
  'liveramp.com',
  'c.bing.com',
  'bat.bing.com',
  'pixel.wp.com',
  'stats.wp.com',
  'mc.yandex.ru',
  'an.yandex.ru',
  'hm.baidu.com',
  // Social Trackers
  'connect.facebook.net',
  'pixel.facebook.com',
  'analytics.tiktok.com',
  'ads.tiktok.com',
  'tr.snapchat.com',
  'sc-static.net',
  'ct.pinterest.com',
  'ads-twitter.com',
  'analytics.twitter.com',
  'static.ads-twitter.com',
  'px.ads.linkedin.com',
  'snap.licdn.com',
  'events.reddit.com',
  'alb.reddit.com',
  // Cryptominers & Malware
  'coinhive.com',
  'coin-hive.com',
  'authedmine.com',
  'cryptoloot.pro',
  'minero.cc',
  'webminepool.com',
  'jsecoin.com',
  'monerominer.rocks',
  // Anti-Adblock & Paywall Trackers
  'blockadblock.com',
  'fuckadblock.com',
  'admiral.mgr.consensu.org',
  'getadmiral.com',
  'tinypass.com',
  'piano.io',
  'bounceexchange.com',
  'bnc.lt',
  'adthrive.com',
  'mediavine.com',
  'ezoic.net',
  'ezojs.com',
  'nitropay.com',
  'freestar.com',
  'snigelweb.com',
  'buysellads.com',
  'carbonads.com',
  'srv.carbonads.net',
];

final String _bundledCoreFilterList = () {
  final buf = StringBuffer()
    ..writeln('! AnymeX Built-in uBlock Origin Core Filter List')
    ..writeln('! Instant offline blocking for ads, popunders, trackers, miners & cosmetics');

  for (final domain in _corePriorityDomains) {
    buf.writeln('||$domain^');
  }

  buf.writeln('''
! Common ad & tracking URL paths
/pagead/js/adsbygoogle.js
/pagead/show_ads.js
/gpt/pubads_impl
/ads/popunder
/popunder.js
/popads.js
/adblock-detect
/fuckadblock.js
/blockadblock.js
/prebid.js
/hb-wrapper
/gtag/js
/gtm.js
/analytics.js
/fbevents.js
/tr?id=
/pixel.gif
/beacon.js
/telemetry.js

! Core cosmetic ad & overlay hiding rules
##.adsbygoogle
##ins.adsbygoogle
##iframe[src*="doubleclick.net"]
##iframe[src*="googlesyndication.com"]
##iframe[src*="exoclick.com"]
##iframe[src*="juicyads.com"]
##iframe[src*="adsterra"]
##iframe[src*="popads"]
##iframe[src*="a-ads.com"]
##iframe[id^="google_ads_iframe"]
##div[id^="google_ads_iframe"]
##div[id^="div-gpt-ad"]
##div[class*="ad-banner"]
##div[class*="ad_banner"]
##div[class*="ads-container"]
##div[class*="ad-container"]
##div[class*="ad-wrapper"]
##div[class*="advertisement"]
##div[class*="sponsored-content"]
##div[id*="taboola-"]
##div[class*="taboola"]
##div[class*="outbrain"]
##div[id*="mgid"]
##div[class*="mgid"]
##.popunder-overlay
##.ad-overlay
##.adsbox
##.ad-slot
##.ad-unit
##.banner-ad
##.sticky-ad
##.floating-ad
##.sidebar-ad
##.header-ad
##.footer-ad
##aside.widget_ads
##[data-ad-slot]
##[data-ad-client]
##[data-google-query-id]
##[aria-label="Advertisement"]
''');
  return buf.toString();
}();
