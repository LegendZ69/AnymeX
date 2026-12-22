import 'dart:convert';

import 'package:anymex/database/kv_helper.dart';

enum BrowserSearchEngine {
  duckDuckGo(
    id: 'ddg',
    label: 'DuckDuckGo',
    searchTemplate: 'https://duckduckgo.com/?q=%s&kp=-1&k1=-1',
    homeUrl: 'https://duckduckgo.com',
  ),
  startpage(
    id: 'startpage',
    label: 'Startpage',
    searchTemplate: 'https://www.startpage.com/sp/search?query=%s',
    homeUrl: 'https://www.startpage.com',
  ),
  brave(
    id: 'brave',
    label: 'Brave Search',
    searchTemplate: 'https://search.brave.com/search?q=%s',
    homeUrl: 'https://search.brave.com',
  ),
  kagi(
    id: 'kagi',
    label: 'Kagi',
    searchTemplate: 'https://kagi.com/search?q=%s',
    homeUrl: 'https://kagi.com',
  ),
  google(
    id: 'google',
    label: 'Google',
    searchTemplate: 'https://www.google.com/search?q=%s',
    homeUrl: 'https://www.google.com',
  );

  const BrowserSearchEngine({
    required this.id,
    required this.label,
    required this.searchTemplate,
    required this.homeUrl,
  });

  final String id;
  final String label;
  final String searchTemplate;
  final String homeUrl;

  String buildSearchUrl(String query) =>
      searchTemplate.replaceFirst('%s', Uri.encodeQueryComponent(query));

  static BrowserSearchEngine fromId(String? id) {
    for (final e in values) {
      if (e.id == id) return e;
    }
    return BrowserSearchEngine.duckDuckGo;
  }
}

enum BrowserUserAgentPreset {
  defaultUa(
    id: 'default',
    label: 'System Default (Recommended for Cloudflare)',
    userAgent: '',
  ),
  desktopSafari(
    id: 'safari_mac',
    label: 'macOS Safari',
    userAgent:
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15',
  ),
  desktopChrome(
    id: 'chrome_desktop',
    label: 'Desktop Chrome',
    userAgent:
        'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36',
  ),
  desktopFirefox(
    id: 'firefox_desktop',
    label: 'Desktop Firefox (Privacy)',
    userAgent:
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:135.0) Gecko/20100101 Firefox/135.0',
  ),
  mobileSafari(
    id: 'safari_ios',
    label: 'Mobile Safari (iPhone)',
    userAgent:
        'Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1',
  );

  const BrowserUserAgentPreset({
    required this.id,
    required this.label,
    required this.userAgent,
  });

  final String id;
  final String label;
  final String userAgent;

  static BrowserUserAgentPreset fromId(String? id) {
    for (final e in values) {
      if (e.id == id) return e;
    }
    return BrowserUserAgentPreset.defaultUa;
  }
}

class BrowserBookmark {
  const BrowserBookmark({
    required this.title,
    required this.url,
    required this.addedAtMs,
  });

  final String title;
  final String url;
  final int addedAtMs;

  Map<String, dynamic> toJson() => {
        'title': title,
        'url': url,
        'addedAtMs': addedAtMs,
      };

  factory BrowserBookmark.fromJson(Map<String, dynamic> json) =>
      BrowserBookmark(
        title: json['title']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        addedAtMs: (json['addedAtMs'] as num?)?.toInt() ?? 0,
      );
}

class BrowserPrivacySettings {
  static const String _storageKey = 'anymex_privacy_browser_settings_v1';

  static const Set<String> defaultEnabledLists = {
    'ublock_core',
    'ublock_filters',
    'ublock_privacy',
    'ublock_badware',
    'ublock_quick_fixes',
    'easylist',
    'easyprivacy',
    'peter_lowe',
  };

  const BrowserPrivacySettings({
    this.ublockEnabled = true,
    this.cosmeticFiltering = true,
    this.antiFingerprinting = true,
    this.blockWebRtcLeak = true,
    this.stripTrackingParams = true,
    this.httpsOnlyUpgrade = true,
    this.blockPopups = true,
    this.strictReferrer = true,
    this.privateTabsByDefault = false,
    this.pureOledBlack = false,
    this.oledDarkenWebPages = true,
    this.oledExcludedHosts = const {},
    this.translateTargetLang = 'en',
    this.translateBilingual = false,
    this.translateEnabled = false,
    this.autoTranslateHosts = const {},
    this.searchEngine = BrowserSearchEngine.duckDuckGo,
    this.userAgentPreset = BrowserUserAgentPreset.defaultUa,
    this.pausedHosts = const {},
    this.enabledFilterLists = defaultEnabledLists,
    this.customFilters = '',
    this.bookmarks = const [],
  });

  final bool ublockEnabled;
  final bool cosmeticFiltering;
  final bool antiFingerprinting;
  final bool blockWebRtcLeak;
  final bool stripTrackingParams;
  final bool httpsOnlyUpgrade;
  final bool blockPopups;
  final bool strictReferrer;
  final bool privateTabsByDefault;
  final bool pureOledBlack;
  final bool oledDarkenWebPages;
  final Set<String> oledExcludedHosts;
  final String translateTargetLang;
  final bool translateBilingual;
  final bool translateEnabled;
  final Set<String> autoTranslateHosts;
  final BrowserSearchEngine searchEngine;
  final BrowserUserAgentPreset userAgentPreset;
  final Set<String> pausedHosts;
  final Set<String> enabledFilterLists;
  final String customFilters;
  final List<BrowserBookmark> bookmarks;

  bool isHostPaused(String host) {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return false;
    return pausedHosts.contains(normalized);
  }

  bool isHostOledExcluded(String host) {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return false;
    return oledExcludedHosts.contains(normalized);
  }

  bool isWebPageOledActiveForHost(String host) =>
      pureOledBlack && oledDarkenWebPages && !isHostOledExcluded(host);

  bool isHostAutoTranslate(String host) {
    final normalized = normalizeHost(host);
    if (normalized.isEmpty) return false;
    return autoTranslateHosts.contains(normalized);
  }

  static String normalizeHost(String host) {
    final h = host.trim().toLowerCase();
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  BrowserPrivacySettings copyWith({
    bool? ublockEnabled,
    bool? cosmeticFiltering,
    bool? antiFingerprinting,
    bool? blockWebRtcLeak,
    bool? stripTrackingParams,
    bool? httpsOnlyUpgrade,
    bool? blockPopups,
    bool? strictReferrer,
    bool? privateTabsByDefault,
    bool? pureOledBlack,
    bool? oledDarkenWebPages,
    Set<String>? oledExcludedHosts,
    String? translateTargetLang,
    bool? translateBilingual,
    bool? translateEnabled,
    Set<String>? autoTranslateHosts,
    BrowserSearchEngine? searchEngine,
    BrowserUserAgentPreset? userAgentPreset,
    Set<String>? pausedHosts,
    Set<String>? enabledFilterLists,
    String? customFilters,
    List<BrowserBookmark>? bookmarks,
  }) {
    return BrowserPrivacySettings(
      ublockEnabled: ublockEnabled ?? this.ublockEnabled,
      cosmeticFiltering: cosmeticFiltering ?? this.cosmeticFiltering,
      antiFingerprinting: antiFingerprinting ?? this.antiFingerprinting,
      blockWebRtcLeak: blockWebRtcLeak ?? this.blockWebRtcLeak,
      stripTrackingParams: stripTrackingParams ?? this.stripTrackingParams,
      httpsOnlyUpgrade: httpsOnlyUpgrade ?? this.httpsOnlyUpgrade,
      blockPopups: blockPopups ?? this.blockPopups,
      strictReferrer: strictReferrer ?? this.strictReferrer,
      privateTabsByDefault: privateTabsByDefault ?? this.privateTabsByDefault,
      pureOledBlack: pureOledBlack ?? this.pureOledBlack,
      oledDarkenWebPages: oledDarkenWebPages ?? this.oledDarkenWebPages,
      oledExcludedHosts: oledExcludedHosts ?? this.oledExcludedHosts,
      translateTargetLang: translateTargetLang ?? this.translateTargetLang,
      translateBilingual: translateBilingual ?? this.translateBilingual,
      translateEnabled: translateEnabled ?? this.translateEnabled,
      autoTranslateHosts: autoTranslateHosts ?? this.autoTranslateHosts,
      searchEngine: searchEngine ?? this.searchEngine,
      userAgentPreset: userAgentPreset ?? this.userAgentPreset,
      pausedHosts: pausedHosts ?? this.pausedHosts,
      enabledFilterLists: enabledFilterLists ?? this.enabledFilterLists,
      customFilters: customFilters ?? this.customFilters,
      bookmarks: bookmarks ?? this.bookmarks,
    );
  }

  Map<String, dynamic> toJson() => {
        'ublockEnabled': ublockEnabled,
        'cosmeticFiltering': cosmeticFiltering,
        'antiFingerprinting': antiFingerprinting,
        'blockWebRtcLeak': blockWebRtcLeak,
        'stripTrackingParams': stripTrackingParams,
        'httpsOnlyUpgrade': httpsOnlyUpgrade,
        'blockPopups': blockPopups,
        'strictReferrer': strictReferrer,
        'privateTabsByDefault': privateTabsByDefault,
        'pureOledBlack': pureOledBlack,
        'oledDarkenWebPages': oledDarkenWebPages,
        'oledExcludedHosts': oledExcludedHosts.toList(),
        'translateTargetLang': translateTargetLang,
        'translateBilingual': translateBilingual,
        'translateEnabled': translateEnabled,
        'autoTranslateHosts': autoTranslateHosts.toList(),
        'searchEngine': searchEngine.id,
        'userAgentPreset': userAgentPreset.id,
        'pausedHosts': pausedHosts.toList(),
        'enabledFilterLists': enabledFilterLists.toList(),
        'customFilters': customFilters,
        'bookmarks': bookmarks.map((b) => b.toJson()).toList(),
      };

  factory BrowserPrivacySettings.fromJson(Map<String, dynamic> json) {
    final listsRaw = json['enabledFilterLists'];
    final enabledLists = listsRaw is List
        ? listsRaw.map((e) => e.toString()).toSet()
        : defaultEnabledLists;
    final pausedRaw = json['pausedHosts'];
    final paused = pausedRaw is List
        ? pausedRaw.map((e) => normalizeHost(e.toString())).where((e) => e.isNotEmpty).toSet()
        : <String>{};
    final oledExcludedRaw = json['oledExcludedHosts'];
    final oledExcluded = oledExcludedRaw is List
        ? oledExcludedRaw
            .map((e) => normalizeHost(e.toString()))
            .where((e) => e.isNotEmpty)
            .toSet()
        : <String>{};
    final autoTranslateRaw = json['autoTranslateHosts'];
    final autoTranslate = autoTranslateRaw is List
        ? autoTranslateRaw
            .map((e) => normalizeHost(e.toString()))
            .where((e) => e.isNotEmpty)
            .toSet()
        : <String>{};
    final bookmarksRaw = json['bookmarks'];
    final bookmarks = bookmarksRaw is List
        ? bookmarksRaw
            .whereType<Map>()
            .map((e) => BrowserBookmark.fromJson(Map<String, dynamic>.from(e)))
            .where((b) => b.url.isNotEmpty)
            .toList()
        : <BrowserBookmark>[];

    final rawTargetLang = json['translateTargetLang']?.toString().trim() ?? '';

    return BrowserPrivacySettings(
      ublockEnabled: json['ublockEnabled'] as bool? ?? true,
      cosmeticFiltering: json['cosmeticFiltering'] as bool? ?? true,
      antiFingerprinting: json['antiFingerprinting'] as bool? ?? true,
      blockWebRtcLeak: json['blockWebRtcLeak'] as bool? ?? true,
      stripTrackingParams: json['stripTrackingParams'] as bool? ?? true,
      httpsOnlyUpgrade: json['httpsOnlyUpgrade'] as bool? ?? true,
      blockPopups: json['blockPopups'] as bool? ?? true,
      strictReferrer: json['strictReferrer'] as bool? ?? true,
      privateTabsByDefault: json['privateTabsByDefault'] as bool? ?? false,
      pureOledBlack: json['pureOledBlack'] as bool? ?? false,
      oledDarkenWebPages: json['oledDarkenWebPages'] as bool? ?? true,
      oledExcludedHosts: oledExcluded,
      translateTargetLang: rawTargetLang.isNotEmpty ? rawTargetLang : 'en',
      translateBilingual: json['translateBilingual'] as bool? ?? false,
      translateEnabled: json['translateEnabled'] as bool? ?? false,
      autoTranslateHosts: autoTranslate,
      searchEngine: BrowserSearchEngine.fromId(json['searchEngine']?.toString()),
      userAgentPreset:
          BrowserUserAgentPreset.fromId(json['userAgentPreset']?.toString()),
      pausedHosts: paused,
      enabledFilterLists:
          enabledLists.isEmpty ? defaultEnabledLists : enabledLists,
      customFilters: json['customFilters']?.toString() ?? '',
      bookmarks: bookmarks,
    );
  }

  static BrowserPrivacySettings load() {
    try {
      final raw = KvHelper.get<String>(_storageKey, defaultVal: '');
      if (raw.isEmpty) return const BrowserPrivacySettings();
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return BrowserPrivacySettings.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
    } catch (_) {}
    return const BrowserPrivacySettings();
  }

  Future<void> save() async {
    try {
      await KvHelper.setAsync<String>(_storageKey, jsonEncode(toJson()));
    } catch (_) {}
  }
}
