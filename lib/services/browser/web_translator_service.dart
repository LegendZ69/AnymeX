import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

class WebTranslateLanguage {
  const WebTranslateLanguage({
    required this.code,
    required this.name,
    required this.nativeName,
  });

  final String code;
  final String name;
  final String nativeName;

  static const List<WebTranslateLanguage> supported = [
    WebTranslateLanguage(code: 'en', name: 'English', nativeName: 'English'),
    WebTranslateLanguage(code: 'ja', name: 'Japanese', nativeName: '日本語'),
    WebTranslateLanguage(code: 'ko', name: 'Korean', nativeName: '한국어'),
    WebTranslateLanguage(
      code: 'zh-CN',
      name: 'Chinese (Simplified)',
      nativeName: '简体中文',
    ),
    WebTranslateLanguage(
      code: 'zh-TW',
      name: 'Chinese (Traditional)',
      nativeName: '繁體中文',
    ),
    WebTranslateLanguage(code: 'es', name: 'Spanish', nativeName: 'Español'),
    WebTranslateLanguage(code: 'fr', name: 'French', nativeName: 'Français'),
    WebTranslateLanguage(code: 'de', name: 'German', nativeName: 'Deutsch'),
    WebTranslateLanguage(code: 'pt', name: 'Portuguese', nativeName: 'Português'),
    WebTranslateLanguage(code: 'ru', name: 'Russian', nativeName: 'Русский'),
    WebTranslateLanguage(
      code: 'id',
      name: 'Indonesian',
      nativeName: 'Bahasa Indonesia',
    ),
    WebTranslateLanguage(
      code: 'vi',
      name: 'Vietnamese',
      nativeName: 'Tiếng Việt',
    ),
    WebTranslateLanguage(code: 'th', name: 'Thai', nativeName: 'ไทย'),
    WebTranslateLanguage(code: 'ar', name: 'Arabic', nativeName: 'العربية'),
    WebTranslateLanguage(code: 'it', name: 'Italian', nativeName: 'Italiano'),
    WebTranslateLanguage(code: 'tr', name: 'Turkish', nativeName: 'Türkçe'),
    WebTranslateLanguage(code: 'pl', name: 'Polish', nativeName: 'Polski'),
    WebTranslateLanguage(code: 'nl', name: 'Dutch', nativeName: 'Nederlands'),
    WebTranslateLanguage(code: 'hi', name: 'Hindi', nativeName: 'हिन्दी'),
    WebTranslateLanguage(
      code: 'uk',
      name: 'Ukrainian',
      nativeName: 'Українська',
    ),
    WebTranslateLanguage(code: 'ms', name: 'Malay', nativeName: 'Bahasa Melayu'),
    WebTranslateLanguage(code: 'tl', name: 'Filipino', nativeName: 'Tagalog'),
  ];

  static WebTranslateLanguage fromCode(String? code) {
    final normalized = (code ?? '').trim().toLowerCase();
    for (final lang in supported) {
      if (lang.code.toLowerCase() == normalized) return lang;
    }
    if (normalized.startsWith('zh')) {
      if (normalized.contains('tw') ||
          normalized.contains('hk') ||
          normalized.contains('hant')) {
        return supported.firstWhere((l) => l.code == 'zh-TW');
      }
      return supported.firstWhere((l) => l.code == 'zh-CN');
    }
    final prefix = normalized.split('-').first;
    for (final lang in supported) {
      if (lang.code.toLowerCase() == prefix) return lang;
    }
    return supported.first;
  }

  static String displayNameForCode(String? code) {
    final raw = (code ?? '').trim();
    if (raw.isEmpty || raw.toLowerCase() == 'auto') return 'Auto';
    final normalized = raw.toLowerCase();
    for (final lang in supported) {
      if (lang.code.toLowerCase() == normalized) return lang.name;
    }
    if (normalized.startsWith('zh')) {
      return (normalized.contains('tw') ||
              normalized.contains('hk') ||
              normalized.contains('hant'))
          ? 'Chinese (Traditional)'
          : 'Chinese (Simplified)';
    }
    final prefix = normalized.split('-').first;
    for (final lang in supported) {
      if (lang.code.toLowerCase() == prefix) return lang.name;
    }
    return raw.toUpperCase();
  }
}

class WebTranslationBatchResult {
  const WebTranslationBatchResult({
    required this.translations,
    this.detectedSourceLang,
    this.error,
  });

  final List<String> translations;
  final String? detectedSourceLang;
  final String? error;
}

/// Privacy-first Dart web page translation service.
///
/// Runs translation HTTP requests from Dart (never from page JavaScript), so
/// websites with strict CSP/CORS still translate cleanly and zero browser
/// cookies, site storage, or referrer headers are sent to translation APIs.
class WebTranslatorService {
  WebTranslatorService._();
  static final WebTranslatorService instance = WebTranslatorService._();

  static const int _maxCacheEntries = 8000;
  static const int _maxBatchItems = 20;
  static const int _maxBatchChars = 2600;
  static const String _ua =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36';

  static const List<String> _arrayEndpoints = [
    'https://translate.googleapis.com/translate_a/t',
    'https://clients5.google.com/translate_a/t',
  ];

  final http.Client _client = http.Client();
  final LinkedHashMap<String, ({String text, String? lang})> _cache =
      LinkedHashMap();

  void clearCache() => _cache.clear();

  String _cacheKey(String sourceLang, String targetLang, String text) =>
      '$sourceLang|$targetLang|$text';

  void _putCache(String key, String text, String? lang) {
    _cache.remove(key);
    _cache[key] = (text: text, lang: lang);
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// Parses JSON returned by Google's `translate_a/t?client=dict-chrome-ex`
  /// endpoint into aligned translations + detected source languages.
  static ({List<String> texts, List<String?> detectedLangs}) parseArrayResponse(
    dynamic decoded,
    int expectedCount,
  ) {
    final texts = <String>[];
    final langs = <String?>[];

    if (decoded is List) {
      for (final item in decoded) {
        if (item is String) {
          texts.add(item);
          langs.add(null);
        } else if (item is List && item.isNotEmpty) {
          texts.add(item[0]?.toString() ?? '');
          langs.add(item.length > 1 ? item[1]?.toString() : null);
        } else if (item is Map && item['sentences'] is List) {
          final buf = StringBuffer();
          for (final s in item['sentences'] as List) {
            if (s is Map && s['trans'] != null) {
              buf.write(s['trans'].toString());
            }
          }
          texts.add(buf.toString());
          langs.add(item['src']?.toString());
        }
      }
    } else if (decoded is String) {
      texts.add(decoded);
      langs.add(null);
    }

    if (texts.length != expectedCount) {
      throw FormatException(
        'Translation count mismatch: expected $expectedCount, got ${texts.length}',
      );
    }
    return (texts: texts, detectedLangs: langs);
  }

  /// Translates a single text string cleanly.
  Future<({String translated, String? detectedLang, String? error})>
      translateText(
    String text, {
    required String targetLang,
    String sourceLang = 'auto',
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return (translated: text, detectedLang: null, error: null);
    }
    final res = await translateBatch(
      [trimmed],
      targetLang: targetLang,
      sourceLang: sourceLang,
    );
    return (
      translated: res.translations.isNotEmpty ? res.translations.first : text,
      detectedLang: res.detectedSourceLang,
      error: res.error,
    );
  }

  /// Translates a list of strings in order, leveraging in-memory caching and
  /// 1-to-1 array batching so DOM text nodes never misalign.
  Future<WebTranslationBatchResult> translateBatch(
    List<String> texts, {
    required String targetLang,
    String sourceLang = 'auto',
  }) async {
    if (texts.isEmpty) {
      return const WebTranslationBatchResult(translations: []);
    }

    final results = List<String>.from(texts);
    final langCounts = <String, int>{};

    // Identify unique uncached strings to minimize requests.
    final uncachedIndicesByText = <String, List<int>>{};
    for (var i = 0; i < texts.length; i++) {
      final raw = texts[i];
      if (raw.trim().isEmpty) continue;
      final key = _cacheKey(sourceLang, targetLang, raw);
      final hit = _cache[key];
      if (hit != null) {
        results[i] = hit.text;
        if (hit.lang != null && hit.lang!.isNotEmpty) {
          langCounts[hit.lang!] = (langCounts[hit.lang!] ?? 0) + 1;
        }
      } else {
        uncachedIndicesByText.putIfAbsent(raw, () => <int>[]).add(i);
      }
    }

    if (uncachedIndicesByText.isEmpty) {
      return WebTranslationBatchResult(
        translations: results,
        detectedSourceLang: _majorityLang(langCounts),
      );
    }

    final uniqueTexts = uncachedIndicesByText.keys.toList();
    String? lastError;

    // Partition unique uncached texts into safe POST batches.
    var cursor = 0;
    while (cursor < uniqueTexts.length) {
      final chunk = <String>[];
      var charCount = 0;
      while (cursor < uniqueTexts.length && chunk.length < _maxBatchItems) {
        final candidate = uniqueTexts[cursor];
        final len = candidate.length;
        if (chunk.isNotEmpty && charCount + len > _maxBatchChars) break;
        chunk.add(candidate);
        charCount += len;
        cursor++;
      }

      try {
        final translatedChunk = await _requestBatchWithFallback(
          chunk,
          sourceLang: sourceLang,
          targetLang: targetLang,
        );
        for (var j = 0; j < chunk.length; j++) {
          final srcText = chunk[j];
          final trText = translatedChunk.texts[j];
          final detLang = translatedChunk.detectedLangs[j];
          _putCache(_cacheKey(sourceLang, targetLang, srcText), trText, detLang);
          if (detLang != null && detLang.isNotEmpty) {
            langCounts[detLang] = (langCounts[detLang] ?? 0) + 1;
          }
          for (final idx in uncachedIndicesByText[srcText]!) {
            results[idx] = trText;
          }
        }
      } catch (e) {
        lastError = e.toString();
      }
    }

    return WebTranslationBatchResult(
      translations: results,
      detectedSourceLang: _majorityLang(langCounts),
      error: lastError,
    );
  }

  Future<({List<String> texts, List<String?> detectedLangs})>
      _requestBatchWithFallback(
    List<String> texts, {
    required String sourceLang,
    required String targetLang,
  }) async {
    Object? lastErr;
    final body = texts
        .map((t) => 'q=${Uri.encodeQueryComponent(t)}')
        .join('&');

    for (final base in _arrayEndpoints) {
      final uri = Uri.parse(base).replace(
        queryParameters: {
          'client': 'dict-chrome-ex',
          'sl': sourceLang,
          'tl': targetLang,
        },
      );
      try {
        final res = await _client
            .post(
              uri,
              headers: const {
                'User-Agent': _ua,
                'Content-Type':
                    'application/x-www-form-urlencoded; charset=UTF-8',
                'Accept': 'application/json, text/plain, */*',
              },
              body: body,
            )
            .timeout(const Duration(seconds: 12));

        if (res.statusCode == 200) {
          final decoded = jsonDecode(utf8.decode(res.bodyBytes));
          return parseArrayResponse(decoded, texts.length);
        }
        lastErr = 'HTTP ${res.statusCode}';
      } catch (e) {
        lastErr = e;
      }
    }

    // Fallback for single-item requests via GTX single endpoint.
    if (texts.length == 1) {
      try {
        final gtxUri = Uri.parse(
          'https://translate.googleapis.com/translate_a/single',
        ).replace(
          queryParameters: {
            'client': 'gtx',
            'sl': sourceLang,
            'tl': targetLang,
            'dt': 't',
          },
        );
        final res = await _client
            .post(
              gtxUri,
              headers: const {
                'User-Agent': _ua,
                'Content-Type':
                    'application/x-www-form-urlencoded; charset=UTF-8',
              },
              body: 'q=${Uri.encodeQueryComponent(texts.first)}',
            )
            .timeout(const Duration(seconds: 12));
        if (res.statusCode == 200) {
          final decoded = jsonDecode(utf8.decode(res.bodyBytes));
          if (decoded is List && decoded.isNotEmpty && decoded[0] is List) {
            final buf = StringBuffer();
            for (final seg in decoded[0] as List) {
              if (seg is List && seg.isNotEmpty && seg[0] != null) {
                buf.write(seg[0].toString());
              }
            }
            final det = decoded.length > 2 ? decoded[2]?.toString() : null;
            return (texts: [buf.toString()], detectedLangs: [det]);
          }
        }
      } catch (e) {
        lastErr = e;
      }
    }

    throw Exception('Translation request failed: $lastErr');
  }

  static String? _majorityLang(Map<String, int> counts) {
    if (counts.isEmpty) return null;
    String? best;
    var bestCount = -1;
    counts.forEach((lang, count) {
      if (count > bestCount) {
        bestCount = count;
        best = lang;
      }
    });
    return best;
  }
}

/// JavaScript helpers for live in-page DOM translation inside the Privacy
/// Browser WebView.
class WebTranslatorScripts {
  /// Installs `window.__anymexTranslator` (if needed), collects all eligible
  /// visible text nodes (prioritizing the current viewport), streams batches
  /// over `window.AnymeXTranslate`, and watches for newly added DOM nodes.
  static String buildStartTranslateScript({
    required int sessionId,
    required bool bilingual,
  }) {
    return '''
(function() {
  var SESSION_ID = $sessionId;
  var BILINGUAL = ${bilingual ? 'true' : 'false'};

  if (!window.__anymexTranslator) {
    (function() {
      var SKIP_TAGS = {
        SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, CODE: 1, PRE: 1, KBD: 1, SAMP: 1,
        SVG: 1, MATH: 1, TEXTAREA: 1, INPUT: 1, OPTION: 1, SELECT: 1,
        IFRAME: 1, CANVAS: 1, VIDEO: 1, AUDIO: 1, HEAD: 1, TITLE: 1
      };
      var PURE_NOISE = /^[\\s0-9.,:;!?@#\$%^&*()_+=\\-\\[\\]{}|\\\\/<>~`'"\\u00a0\\u200b-\\u200d\\ufeff]+\$/;

      var nextId = 1;
      var idToRec = new Map();
      var nodeToId = new WeakMap();
      var origTitle = null;
      var activeSession = 0;
      var activeBilingual = false;
      var isApplying = false;
      var lastAppliedTitle = null;
      var observer = null;
      var titleObserver = null;
      var pendingRoots = new Set();
      var pendingTextNodes = new Set();
      var debounceTimer = null;

      function post(payload) {
        try {
          if (window.AnymeXTranslate && typeof window.AnymeXTranslate.postMessage === 'function') {
            window.AnymeXTranslate.postMessage(JSON.stringify(payload));
          }
        } catch (_) {}
      }

      function isEligibleTextNode(node) {
        if (!node || node.nodeType !== 3) return false;
        var parent = node.parentElement;
        if (!parent) return false;
        if (SKIP_TAGS[parent.tagName]) return false;
        if (parent.closest && parent.closest('[contenteditable="true"], [translate="no"], .notranslate, #__anymex_zapper_banner, #__anymex_zapper_overlay')) {
          return false;
        }
        var raw = nodeToId.has(node) ? idToRec.get(nodeToId.get(node)).orig : (node.nodeValue || '');
        var trimmed = raw.trim();
        if (!trimmed || trimmed.length > 1800) return false;
        if (PURE_NOISE.test(trimmed)) return false;
        return true;
      }

      function registerNode(node, forceRefresh) {
        var existingId = nodeToId.get(node);
        if (existingId !== undefined && !forceRefresh) {
          return idToRec.get(existingId);
        }
        var orig = node.nodeValue || '';
        var leadMatch = orig.match(/^\\s*/);
        var trailMatch = orig.match(/\\s*\$/);
        var lead = leadMatch ? leadMatch[0] : '';
        var trail = trailMatch ? trailMatch[0] : '';
        var core = orig.trim();
        var id = existingId !== undefined ? existingId : nextId++;
        var rec = { id: id, node: node, orig: orig, lead: lead, core: core, trail: trail, applied: null };
        idToRec.set(id, rec);
        nodeToId.set(node, id);
        return rec;
      }

      function pruneDisconnected() {
        idToRec.forEach(function(rec, id) {
          if (!rec.node || !rec.node.isConnected) {
            idToRec.delete(id);
          }
        });
      }

      function scoreNode(n) {
        var score = 100000;
        try {
          var r = n.parentElement.getBoundingClientRect();
          if (r.width === 0 && r.height === 0) return -1;
          if (r.bottom >= -150 && r.top <= window.innerHeight + 250) {
            score = Math.max(0, Math.round(r.top + 150));
          } else {
            score = 10000 + Math.abs(Math.round(r.top));
          }
        } catch (_) {}
        return score;
      }

      function collectFromRoot(root, onlyNew) {
        var items = [];
        if (!root) return items;
        var walker;
        try {
          walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
        } catch (_) {
          return items;
        }
        var n;
        while ((n = walker.nextNode())) {
          if (onlyNew && nodeToId.has(n)) {
            var oldRec = idToRec.get(nodeToId.get(n));
            var curVal = n.nodeValue || '';
            if (oldRec && (curVal === oldRec.applied || curVal === oldRec.orig)) {
              continue;
            }
            if (!isEligibleTextNode(n)) continue;
            var refreshed = registerNode(n, true);
            var rScore = scoreNode(n);
            if (rScore < 0) continue;
            items.push({ id: refreshed.id, text: refreshed.core, score: rScore });
            if (items.length >= 1600) break;
            continue;
          }
          if (!isEligibleTextNode(n)) continue;
          var rec = registerNode(n, false);
          var score = scoreNode(n);
          if (score < 0) continue;
          items.push({ id: rec.id, text: rec.core, score: score });
          if (items.length >= 1600) break;
        }
        items.sort(function(a, b) { return a.score - b.score; });
        return items;
      }

      function emitBatches(sessionId, items, includeTitle) {
        var queue = [];
        if (includeTitle) {
          var curTitle = document.title || '';
          if (origTitle === null || (lastAppliedTitle !== null && curTitle !== lastAppliedTitle && curTitle !== origTitle)) {
            origTitle = curTitle;
          }
          var t = (origTitle || '').trim();
          if (t && !PURE_NOISE.test(t)) {
            queue.push({ id: 0, text: t });
          }
        }
        for (var i = 0; i < items.length; i++) {
          queue.push({ id: items[i].id, text: items[i].text });
        }

        if (queue.length === 0) {
          post({ type: 'empty', sessionId: sessionId });
          return;
        }

        var total = queue.length;
        var idx = 0;
        var batchIndex = 0;
        while (idx < queue.length) {
          var batch = [];
          var chars = 0;
          while (idx < queue.length && batch.length < 20) {
            var cand = queue[idx];
            if (batch.length > 0 && chars + cand.text.length > 2200) break;
            batch.push(cand);
            chars += cand.text.length;
            idx++;
          }
          post({
            type: 'batch',
            sessionId: sessionId,
            batchIndex: batchIndex++,
            totalNodes: total,
            isFinal: idx >= queue.length,
            items: batch
          });
        }
      }

      function stopObserver() {
        if (debounceTimer) {
          clearTimeout(debounceTimer);
          debounceTimer = null;
        }
        pendingRoots.clear();
        pendingTextNodes.clear();
        if (observer) {
          try { observer.disconnect(); } catch (_) {}
          observer = null;
        }
        if (titleObserver) {
          try { titleObserver.disconnect(); } catch (_) {}
          titleObserver = null;
        }
      }

      function scheduleFlush(sessionId) {
        if (debounceTimer) return;
        debounceTimer = setTimeout(function() {
          debounceTimer = null;
          if (activeSession !== sessionId) return;
          var collected = [];
          var seenIds = new Set();
          pendingRoots.forEach(function(r) {
            if (r && document.body && document.body.contains(r)) {
              var found = collectFromRoot(r, true);
              for (var k = 0; k < found.length; k++) {
                if (!seenIds.has(found[k].id)) {
                  seenIds.add(found[k].id);
                  collected.push(found[k]);
                }
              }
            }
          });
          pendingRoots.clear();
          pendingTextNodes.forEach(function(tn) {
            if (!tn || !tn.isConnected) return;
            var cur = tn.nodeValue || '';
            var existingId = nodeToId.get(tn);
            if (existingId !== undefined) {
              var existingRec = idToRec.get(existingId);
              if (existingRec && cur === existingRec.applied) return;
            }
            var trimmed = cur.trim();
            if (!trimmed || trimmed.length > 1800 || PURE_NOISE.test(trimmed)) return;
            var parent = tn.parentElement;
            if (!parent || SKIP_TAGS[parent.tagName]) return;
            if (parent.closest && parent.closest('[contenteditable="true"], [translate="no"], .notranslate, #__anymex_zapper_banner, #__anymex_zapper_overlay')) {
              return;
            }
            var rec = registerNode(tn, true);
            if (!seenIds.has(rec.id)) {
              var sc = scoreNode(tn);
              if (sc >= 0) {
                seenIds.add(rec.id);
                collected.push({ id: rec.id, text: rec.core, score: sc });
              }
            }
          });
          pendingTextNodes.clear();
          if (collected.length > 0) {
            collected.sort(function(a, b) { return a.score - b.score; });
            emitBatches(sessionId, collected, false);
          }
        }, 350);
      }

      function startObserver(sessionId) {
        stopObserver();
        if (!document.body) return;
        observer = new MutationObserver(function(mutations) {
          if (activeSession !== sessionId || isApplying) return;
          for (var i = 0; i < mutations.length; i++) {
            var m = mutations[i];
            if (m.type === 'characterData' && m.target && m.target.nodeType === 3) {
              pendingTextNodes.add(m.target);
            } else if (m.type === 'childList') {
              var added = m.addedNodes;
              for (var j = 0; j < added.length; j++) {
                var nd = added[j];
                if (nd && nd.nodeType === 1) {
                  pendingRoots.add(nd);
                } else if (nd && nd.nodeType === 3) {
                  pendingTextNodes.add(nd);
                }
              }
            }
          }
          if (pendingRoots.size > 0 || pendingTextNodes.size > 0) {
            scheduleFlush(sessionId);
          }
        });
        observer.observe(document.body, { childList: true, subtree: true, characterData: true });

        var titleEl = document.querySelector('title');
        if (titleEl) {
          titleObserver = new MutationObserver(function() {
            if (activeSession !== sessionId || isApplying) return;
            var cur = (document.title || '').trim();
            if (!cur || cur === lastAppliedTitle || PURE_NOISE.test(cur)) return;
            origTitle = document.title || '';
            post({
              type: 'batch',
              sessionId: sessionId,
              batchIndex: 0,
              totalNodes: 1,
              isFinal: true,
              items: [{ id: 0, text: cur }]
            });
          });
          titleObserver.observe(titleEl, { childList: true, subtree: true, characterData: true });
        }
      }

      window.__anymexTranslator = {
        start: function(sessionId, bilingual) {
          activeSession = sessionId;
          activeBilingual = !!bilingual;
          pruneDisconnected();
          var items = collectFromRoot(document.body, false);
          emitBatches(sessionId, items, true);
          startObserver(sessionId);
        },
        apply: function(sessionId, mapObj, bilingual) {
          if (activeSession !== sessionId) return;
          var useBilingual = bilingual !== undefined ? !!bilingual : activeBilingual;
          isApplying = true;
          try {
            for (var key in mapObj) {
              if (!Object.prototype.hasOwnProperty.call(mapObj, key)) continue;
              var id = Number(key);
              var tr = String(mapObj[key] || '');
              if (!tr) continue;
              if (id === 0) {
                lastAppliedTitle = tr;
                document.title = tr;
                continue;
              }
              var rec = idToRec.get(id);
              if (!rec || !rec.node || !rec.node.isConnected) continue;
              try {
                var nextVal;
                if (useBilingual && tr.trim().toLowerCase() !== rec.core.toLowerCase()) {
                  var sep = rec.core.length > 48 ? '\\n' : ' · ';
                  nextVal = rec.lead + rec.core + sep + tr + rec.trail;
                } else {
                  nextVal = rec.lead + tr + rec.trail;
                }
                rec.applied = nextVal;
                rec.node.nodeValue = nextVal;
              } catch (_) {}
            }
          } finally {
            isApplying = false;
          }
        },
        restore: function() {
          activeSession = 0;
          stopObserver();
          isApplying = true;
          try {
            if (origTitle !== null) {
              try { document.title = origTitle; } catch (_) {}
            }
            lastAppliedTitle = null;
            idToRec.forEach(function(rec) {
              try {
                if (rec.node && rec.node.isConnected) {
                  rec.node.nodeValue = rec.orig;
                  rec.applied = null;
                }
              } catch (_) {}
            });
          } finally {
            isApplying = false;
          }
        }
      };
    })();
  }

  window.__anymexTranslator.start(SESSION_ID, BILINGUAL);
})();
''';
  }

  static String buildApplyTranslationsScript({
    required int sessionId,
    required Map<int, String> translations,
    required bool bilingual,
  }) {
    final jsonMap = jsonEncode(
      translations.map((k, v) => MapEntry(k.toString(), v)),
    );
    return '''
(function() {
  if (window.__anymexTranslator) {
    window.__anymexTranslator.apply($sessionId, $jsonMap, ${bilingual ? 'true' : 'false'});
  }
})();
''';
  }

  static const String restoreOriginalScript = r'''
(function() {
  if (window.__anymexTranslator) {
    window.__anymexTranslator.restore();
  }
})();
''';

  static const String readSelectionScript =
      r'(function(){ try { return (window.getSelection ? window.getSelection().toString() : "").trim().slice(0, 1500); } catch(_) { return ""; } })()';
}
