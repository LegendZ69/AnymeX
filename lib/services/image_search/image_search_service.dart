import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anymex/services/image_search/native_image_search_bridge.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:http/http.dart' as http;

enum QueryScript {
  latin,
  japaneseKana,
  cjkIdeograph,
  korean,
  other,
}

enum ReverseImageEngine {
  googleLens,
  yandex,
  sauceNao,
  ascii2d,
  bingVisual,
  iqdb;

  String get label => switch (this) {
        ReverseImageEngine.googleLens => 'Google Lens',
        ReverseImageEngine.yandex => 'Yandex',
        ReverseImageEngine.sauceNao => 'SauceNAO',
        ReverseImageEngine.ascii2d => 'ASCII2D',
        ReverseImageEngine.bingVisual => 'Bing Visual',
        ReverseImageEngine.iqdb => 'IQDB',
      };

  String get bestFor => switch (this) {
        ReverseImageEngine.googleLens => 'Obscure covers, MangaBaka & JP/EN text',
        ReverseImageEngine.yandex => 'Cropped panels, raw manga & mirrors',
        ReverseImageEngine.sauceNao => 'MangaDex, Pixiv, MAL & doujinshi',
        ReverseImageEngine.ascii2d => 'JP Twitter / Pixiv & indie one-shots',
        ReverseImageEngine.bingVisual => 'Alternate covers & JP manga sites',
        ReverseImageEngine.iqdb => 'Booru art & anime illustrations',
      };

  String get uploadPageUrl => switch (this) {
        ReverseImageEngine.googleLens => 'https://lens.google.com/',
        ReverseImageEngine.yandex => 'https://yandex.com/images/',
        ReverseImageEngine.sauceNao => 'https://saucenao.com/',
        ReverseImageEngine.ascii2d => 'https://ascii2d.net/',
        ReverseImageEngine.bingVisual => 'https://www.bing.com/visualsearch',
        ReverseImageEngine.iqdb => 'https://iqdb.org/',
      };

  String searchByUrl(String imageUrl) {
    final encoded = Uri.encodeComponent(imageUrl.trim());
    return switch (this) {
      ReverseImageEngine.googleLens =>
        'https://lens.google.com/uploadbyurl?url=$encoded',
      ReverseImageEngine.yandex =>
        'https://yandex.com/images/search?rpt=imageview&url=$encoded',
      ReverseImageEngine.sauceNao => 'https://saucenao.com/search.php?url=$encoded',
      ReverseImageEngine.ascii2d => 'https://ascii2d.net/search/url/$encoded',
      ReverseImageEngine.bingVisual =>
        'https://www.bing.com/images/search?view=detailv2&iss=sbi&q=${Uri.encodeComponent('imgurl:${imageUrl.trim()}')}',
      ReverseImageEngine.iqdb => 'https://iqdb.org/?url=$encoded',
    };
  }
}

class SauceNaoMatch {
  final double similarity;
  final String title;
  final String? author;
  final String indexName;
  final String thumbnail;
  final List<String> extUrls;
  final String? source;
  final String? part;
  final String? malId;
  final String? anilistId;
  final String? mangadexId;
  final String? mangaUpdatesId;

  const SauceNaoMatch({
    required this.similarity,
    required this.title,
    this.author,
    required this.indexName,
    required this.thumbnail,
    this.extUrls = const [],
    this.source,
    this.part,
    this.malId,
    this.anilistId,
    this.mangadexId,
    this.mangaUpdatesId,
  });

  String? get primaryUrl => extUrls.isNotEmpty ? extUrls.first : null;
}

class SeriesLookupMatch {
  final String provider;
  final String id;
  final String title;
  final String? nativeTitle;
  final String? romajiTitle;
  final List<String> altTitles;
  final String coverUrl;
  final String? format;
  final String? status;
  final int? year;
  final bool isManga;
  final String? canonicalUrl;
  final String? anilistId;
  final String? malId;
  final List<String> authors;
  final List<String> genres;

  const SeriesLookupMatch({
    required this.provider,
    required this.id,
    required this.title,
    this.nativeTitle,
    this.romajiTitle,
    this.altTitles = const [],
    this.coverUrl = '',
    this.format,
    this.status,
    this.year,
    required this.isManga,
    this.canonicalUrl,
    this.anilistId,
    this.malId,
    this.authors = const [],
    this.genres = const [],
  });

  List<String> get searchableTitles {
    final seen = <String>{};
    final out = <String>[];
    void add(String? v) {
      final cleaned = v?.trim() ?? '';
      if (cleaned.isEmpty) return;
      final key = cleaned.toLowerCase();
      if (seen.add(key)) out.add(cleaned);
    }

    add(title);
    add(nativeTitle);
    add(romajiTitle);
    for (final alt in altTitles) {
      add(alt);
    }
    return out;
  }
}

class ImageSearchService {
  static const String mangaBakaBaseUrl = 'https://api.mangabaka.org/v1';

  /// Fetches image bytes from either a local filesystem path (`file://` or raw
  /// path) or an HTTP(S) URL using extension headers/cookies when provided.
  static Future<Uint8List?> fetchImageBytes(
    String urlOrPath, {
    Map<String, String>? headers,
    String? sourceBaseUrl,
  }) async {
    final trimmed = urlOrPath.trim();
    if (trimmed.isEmpty) return null;

    try {
      if (trimmed.startsWith('file://')) {
        final file = File.fromUri(Uri.parse(trimmed));
        if (await file.exists()) return await file.readAsBytes();
        return null;
      }

      if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
        final file = File(trimmed);
        if (await file.exists()) return await file.readAsBytes();
        return null;
      }

      final uri = Uri.tryParse(trimmed);
      if (uri == null) return null;

      final resolvedHeaders = getPageImageHeaders(headers, sourceBaseUrl, trimmed);
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
      try {
        final req = await client.getUrl(uri);
        resolvedHeaders.forEach((k, v) => req.headers.set(k, v));
        final resp = await req.close().timeout(const Duration(seconds: 18));
        if (resp.statusCode < 200 || resp.statusCode >= 300) {
          return null;
        }
        final chunks = await resp.expand((c) => c).toList();
        return chunks.isEmpty ? null : Uint8List.fromList(chunks);
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      return null;
    }
  }

  /// Detects a best-effort image MIME type from magic header bytes.
  static String detectMimeType(Uint8List bytes) {
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    return 'image/jpeg';
  }

  /// Returns true when the URL is a public HTTP(S) URL that remote reverse
  /// image engines can likely fetch without local cookies or auth headers.
  static bool isPublicHttpUrl(String? url) {
    if (url == null) return false;
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host.endsWith('.local')) {
      return false;
    }
    return true;
  }

  /// Builds a JavaScript snippet for the built-in Privacy Browser that attaches
  /// local image bytes to a reverse-search engine's `<input type="file">` (or
  /// dispatches a drag-and-drop / paste event) without using third-party hosts.
  static String buildAutoUploadScript({
    required ReverseImageEngine engine,
    required String base64Image,
    required String filename,
    required String mimeType,
  }) {
    final safeB64 = jsonEncode(base64Image);
    final safeName = jsonEncode(filename);
    final safeMime = jsonEncode(mimeType);
    final engineName = jsonEncode(engine.name);

    return '''
(function() {
  if (window.__anymexImageUploaded) return 'already';
  const b64 = $safeB64;
  const filename = $safeName;
  const mimeType = $safeMime;
  const engine = $engineName;

  function makeFile() {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return new File([bytes], filename, { type: mimeType });
  }

  function assignToInput(input, autoSubmit) {
    try {
      const dt = new DataTransfer();
      dt.items.add(makeFile());
      input.files = dt.files;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
      if (autoSubmit && input.form) {
        setTimeout(() => {
          try {
            const submitBtn = input.form.querySelector('input[type="submit"], button[type="submit"], #searchButton');
            if (submitBtn) submitBtn.click();
            else input.form.submit();
          } catch (_) {}
        }, 180);
      }
      window.__anymexImageUploaded = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  function tryUpload() {
    if (window.__anymexImageUploaded) return true;

    const inputs = Array.from(document.querySelectorAll('input[type="file"]'));
    if (engine === 'sauceNao' || engine === 'iqdb' || engine === 'ascii2d') {
      const target = inputs.find((el) => /file|image/i.test(el.name || el.id || '')) || inputs[0];
      if (target) return assignToInput(target, true);
      return false;
    }

    if (inputs.length > 0) {
      const imgInput = inputs.find((el) => /image/i.test(el.accept || '')) || inputs[0];
      if (assignToInput(imgInput, false)) return true;
    }

    // For Google Lens / Yandex / Bing: click camera/upload trigger if file input is lazy-mounted.
    if (engine === 'yandex') {
      const btn = document.querySelector('button[aria-label*="image" i], button[aria-label*="Image" i], .cbir-search-by-image-button, [data-bem*="cbir"]');
      if (btn && !window.__anymexClickedTrigger) {
        window.__anymexClickedTrigger = true;
        btn.click();
      }
    } else if (engine === 'googleLens') {
      const pasteDt = new DataTransfer();
      pasteDt.items.add(makeFile());
      try {
        const dropTarget = document.querySelector('[role="main"], main, body');
        if (dropTarget) {
          dropTarget.dispatchEvent(new DragEvent('dragenter', { bubbles: true, dataTransfer: pasteDt }));
          dropTarget.dispatchEvent(new DragEvent('dragover', { bubbles: true, cancelable: true, dataTransfer: pasteDt }));
          dropTarget.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: pasteDt }));
        }
      } catch (_) {}
      try {
        const pasteEvt = new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: pasteDt });
        document.dispatchEvent(pasteEvt);
      } catch (_) {}
    }
    return false;
  }

  if (tryUpload()) return 'submitted';
  let attempts = 0;
  const timer = setInterval(() => {
    attempts++;
    if (tryUpload() || attempts >= 16) clearInterval(timer);
  }, 450);
  return 'scheduled';
})();
''';
  }

  /// Queries SauceNAO JSON API (`output_type=2`) when the user has provided an
  /// optional free SauceNAO API key.
  static Future<List<SauceNaoMatch>> searchSauceNao({
    Uint8List? imageBytes,
    String? imageUrl,
    required String apiKey,
    String filename = 'search.jpg',
    int numResults = 10,
    http.Client? client,
  }) async {
    final trimmedKey = apiKey.trim();
    if (trimmedKey.isEmpty) return const [];
    if ((imageBytes == null || imageBytes.isEmpty) &&
        (imageUrl == null || imageUrl.trim().isEmpty)) {
      return const [];
    }

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      http.Response response;
      if (imageBytes != null && imageBytes.isNotEmpty) {
        final uri = Uri.https('saucenao.com', '/search.php', {
          'db': '999',
          'output_type': '2',
          'numres': '$numResults',
          'api_key': trimmedKey,
        });
        final req = http.MultipartRequest('POST', uri);
        req.files.add(
          http.MultipartFile.fromBytes('file', imageBytes, filename: filename),
        );
        final streamed = await httpClient
            .send(req)
            .timeout(const Duration(seconds: 20));
        response = await http.Response.fromStream(streamed);
      } else {
        final uri = Uri.https('saucenao.com', '/search.php', {
          'db': '999',
          'output_type': '2',
          'numres': '$numResults',
          'api_key': trimmedKey,
          'url': imageUrl!.trim(),
        });
        response =
            await httpClient.get(uri).timeout(const Duration(seconds: 20));
      }

      if (response.statusCode != 200) {
        throw HttpException('SauceNAO returned HTTP ${response.statusCode}');
      }

      final decoded = json.decode(response.body) as Map<String, dynamic>;
      final header = decoded['header'];
      if (header is Map && (header['status'] as num?) != null) {
        final status = (header['status'] as num).toInt();
        if (status < 0) {
          final msg = (header['message'] ?? 'SauceNAO error ($status)').toString();
          throw Exception(msg);
        }
      }
      return parseSauceNaoResults(decoded);
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  static List<SauceNaoMatch> parseSauceNaoResults(Map<String, dynamic> decoded) {
    final rawList = decoded['results'];
    if (rawList is! List) return const [];

    final matches = <SauceNaoMatch>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final header = item['header'] is Map ? item['header'] as Map : const {};
      final data = item['data'] is Map ? item['data'] as Map : const {};
      final sim = double.tryParse((header['similarity'] ?? '0').toString()) ?? 0.0;
      if (sim < 40.0) continue;

      final title = _firstNonEmpty([
        data['source'],
        data['title'],
        data['jp_name'],
        data['eng_name'],
        data['material'],
        header['index_name'],
      ]);
      if (title.isEmpty) continue;

      final author = _firstNonEmpty([
        data['author'],
        data['author_name'],
        data['member_name'],
        data['creator'] is List
            ? (data['creator'] as List).join(', ')
            : data['creator'],
      ]);

      final extUrls = <String>[];
      final rawUrls = data['ext_urls'];
      if (rawUrls is List) {
        for (final u in rawUrls) {
          final s = u?.toString().trim() ?? '';
          if (s.isNotEmpty) extUrls.add(s);
        }
      }

      matches.add(SauceNaoMatch(
        similarity: sim,
        title: title,
        author: author.isEmpty ? null : author,
        indexName: (header['index_name'] ?? 'SauceNAO').toString(),
        thumbnail: (header['thumbnail'] ?? '').toString(),
        extUrls: extUrls,
        source: data['source']?.toString(),
        part: data['part']?.toString(),
        malId: data['mal_id']?.toString(),
        anilistId: data['anilist_id']?.toString(),
        mangadexId: data['md_id']?.toString(),
        mangaUpdatesId: data['mu_id']?.toString(),
      ));
    }

    matches.sort((a, b) => b.similarity.compareTo(a.similarity));
    return matches;
  }

  /// Searches MangaBaka v1 API (`api.mangabaka.org`) — excels at obscure
  /// manga, one-shots, manhwa, and raw series missing from AniList/MAL.
  static Future<List<SeriesLookupMatch>> searchMangaBaka(
    String query, {
    int limit = 10,
    http.Client? client,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final uri = Uri.parse(
        '$mangaBakaBaseUrl/series/search?q=${Uri.encodeComponent(trimmed)}&limit=$limit',
      );
      final resp = await httpClient.get(
        uri,
        headers: const {'User-Agent': 'AnymeX/1.0', 'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) return const [];
      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      return parseMangaBakaSearch(decoded);
    } catch (_) {
      return const [];
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  static List<SeriesLookupMatch> parseMangaBakaSearch(
    Map<String, dynamic> decoded,
  ) {
    final data = decoded['data'];
    if (data is! List) return const [];

    final results = <SeriesLookupMatch>[];
    for (final raw in data) {
      if (raw is! Map) continue;
      final id = raw['id']?.toString() ?? '';
      final title = (raw['title'] ?? '').toString().trim();
      final nativeTitle = raw['native_title']?.toString().trim();
      final romajiTitle = raw['romanized_title']?.toString().trim();
      if (id.isEmpty ||
          (title.isEmpty &&
              (nativeTitle == null || nativeTitle.isEmpty) &&
              (romajiTitle == null || romajiTitle.isEmpty))) {
        continue;
      }

      String coverUrl = '';
      final cover = raw['cover'];
      if (cover is Map) {
        final x350 = cover['x350'];
        final x250 = cover['x250'];
        final rawCover = cover['raw'];
        coverUrl = _firstNonEmpty([
          x350 is Map ? x350['x2'] : null,
          x350 is Map ? x350['x1'] : null,
          x250 is Map ? x250['x2'] : null,
          x250 is Map ? x250['x1'] : null,
          rawCover is Map ? rawCover['url'] : null,
        ]);
      }

      final altTitles = <String>[];
      final rawTitles = raw['titles'];
      if (rawTitles is List) {
        for (final entry in rawTitles) {
          if (entry is Map) {
            final t = entry['title']?.toString().trim() ?? '';
            if (t.isNotEmpty) altTitles.add(t);
          }
        }
      }

      String? anilistId;
      String? malId;
      final source = raw['source'];
      if (source is Map) {
        final al = source['anilist'];
        if (al is Map && al['id'] != null) anilistId = al['id'].toString();
        final mal = source['my_anime_list'];
        if (mal is Map && mal['id'] != null) malId = mal['id'].toString();
      }

      final authors = <String>[];
      if (raw['authors'] is List) {
        for (final a in raw['authors'] as List) {
          final s = a?.toString().trim() ?? '';
          if (s.isNotEmpty) authors.add(s);
        }
      }

      final genres = <String>[];
      if (raw['genres'] is List) {
        for (final g in raw['genres'] as List) {
          final s = g?.toString().trim() ?? '';
          if (s.isNotEmpty) genres.add(s);
        }
      }

      results.add(SeriesLookupMatch(
        provider: 'MangaBaka',
        id: id,
        title: title.isNotEmpty ? title : (romajiTitle ?? nativeTitle ?? ''),
        nativeTitle: (nativeTitle?.isNotEmpty == true) ? nativeTitle : null,
        romajiTitle: (romajiTitle?.isNotEmpty == true) ? romajiTitle : null,
        altTitles: altTitles,
        coverUrl: coverUrl,
        format: raw['type']?.toString(),
        status: raw['status']?.toString(),
        year: (raw['year'] as num?)?.toInt(),
        isManga: true,
        canonicalUrl: raw['canonical_url']?.toString() ??
            'https://mangabaka.org/manga/$id',
        anilistId: anilistId,
        malId: malId,
        authors: authors,
        genres: genres,
      ));
    }
    return results;
  }

  /// Lightweight direct AniList GraphQL search (no login required, never mutates
  /// global ServiceHandler state).
  static Future<List<SeriesLookupMatch>> searchAniList(
    String query, {
    required bool isManga,
    bool includeAdult = false,
    int limit = 8,
    http.Client? client,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    const gql = r'''
query ($search: String, $type: MediaType, $perPage: Int, $isAdult: Boolean) {
  Page(page: 1, perPage: $perPage) {
    media(search: $search, type: $type, isAdult: $isAdult, sort: SEARCH_MATCH) {
      id
      idMal
      format
      status
      seasonYear
      startDate { year }
      title { romaji english native }
      synonyms
      coverImage { large medium }
      genres
      siteUrl
    }
  }
}
''';

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final variables = <String, dynamic>{
        'search': trimmed,
        'type': isManga ? 'MANGA' : 'ANIME',
        'perPage': limit,
        if (!includeAdult) 'isAdult': false,
      };
      final resp = await httpClient
          .post(
            Uri.parse('https://graphql.anilist.co'),
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: json.encode({'query': gql, 'variables': variables}),
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) return const [];
      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final mediaList = decoded['data']?['Page']?['media'];
      if (mediaList is! List) return const [];

      final results = <SeriesLookupMatch>[];
      for (final raw in mediaList) {
        if (raw is! Map) continue;
        final id = raw['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        final titleMap = raw['title'] is Map ? raw['title'] as Map : const {};
        final english = titleMap['english']?.toString().trim();
        final romaji = titleMap['romaji']?.toString().trim();
        final native = titleMap['native']?.toString().trim();
        final display = _firstNonEmpty([english, romaji, native]);
        if (display.isEmpty) continue;

        final coverMap =
            raw['coverImage'] is Map ? raw['coverImage'] as Map : const {};
        final coverUrl =
            _firstNonEmpty([coverMap['large'], coverMap['medium']]);

        final syns = <String>[];
        if (raw['synonyms'] is List) {
          for (final s in raw['synonyms'] as List) {
            final v = s?.toString().trim() ?? '';
            if (v.isNotEmpty) syns.add(v);
          }
        }

        final genres = <String>[];
        if (raw['genres'] is List) {
          for (final g in raw['genres'] as List) {
            final v = g?.toString().trim() ?? '';
            if (v.isNotEmpty) genres.add(v);
          }
        }

        final startDate = raw['startDate'] is Map ? raw['startDate'] as Map : null;
        final year = (raw['seasonYear'] as num?)?.toInt() ??
            (startDate?['year'] as num?)?.toInt();

        results.add(SeriesLookupMatch(
          provider: 'AniList',
          id: id,
          title: display,
          nativeTitle: (native?.isNotEmpty == true) ? native : null,
          romajiTitle: (romaji?.isNotEmpty == true) ? romaji : null,
          altTitles: syns,
          coverUrl: coverUrl,
          format: raw['format']?.toString(),
          status: raw['status']?.toString(),
          year: year,
          isManga: isManga,
          canonicalUrl: raw['siteUrl']?.toString() ??
              'https://anilist.co/${isManga ? 'manga' : 'anime'}/$id',
          anilistId: id,
          malId: raw['idMal']?.toString(),
          genres: genres,
        ));
      }
      return results;
    } catch (_) {
      return const [];
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  /// Queries MyAnimeList via Jikan v4 with a short timeout (fail-soft).
  static Future<List<SeriesLookupMatch>> searchJikan(
    String query, {
    required bool isManga,
    int limit = 6,
    http.Client? client,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final ownsClient = client == null;
    final httpClient = client ?? http.Client();
    try {
      final path = isManga ? 'manga' : 'anime';
      final uri = Uri.parse(
        'https://api.jikan.moe/v4/$path?q=${Uri.encodeComponent(trimmed)}&limit=$limit',
      );
      final resp = await httpClient.get(uri).timeout(const Duration(seconds: 7));
      if (resp.statusCode != 200) return const [];
      final decoded = json.decode(resp.body) as Map<String, dynamic>;
      final data = decoded['data'];
      if (data is! List) return const [];

      final results = <SeriesLookupMatch>[];
      for (final raw in data) {
        if (raw is! Map) continue;
        final malId = raw['mal_id']?.toString() ?? '';
        final title = _firstNonEmpty([raw['title_english'], raw['title']]);
        if (malId.isEmpty || title.isEmpty) continue;

        final images = raw['images'] is Map ? raw['images'] as Map : const {};
        final jpg = images['jpg'] is Map ? images['jpg'] as Map : const {};
        final coverUrl = _firstNonEmpty([
          jpg['large_image_url'],
          jpg['image_url'],
        ]);

        final altTitles = <String>[];
        if (raw['title_synonyms'] is List) {
          for (final s in raw['title_synonyms'] as List) {
            final v = s?.toString().trim() ?? '';
            if (v.isNotEmpty) altTitles.add(v);
          }
        }

        final published = raw['published'] is Map
            ? raw['published'] as Map
            : (raw['aired'] is Map ? raw['aired'] as Map : const {});
        final prop = published['prop'] is Map ? published['prop'] as Map : const {};
        final from = prop['from'] is Map ? prop['from'] as Map : const {};
        final year = (raw['year'] as num?)?.toInt() ?? (from['year'] as num?)?.toInt();

        results.add(SeriesLookupMatch(
          provider: 'MAL',
          id: malId,
          title: title,
          nativeTitle: raw['title_japanese']?.toString().trim(),
          romajiTitle: raw['title']?.toString().trim(),
          altTitles: altTitles,
          coverUrl: coverUrl,
          format: raw['type']?.toString(),
          status: raw['status']?.toString(),
          year: year,
          isManga: isManga,
          canonicalUrl: raw['url']?.toString() ??
              'https://myanimelist.net/$path/$malId',
          malId: malId,
        ));
      }
      return results;
    } catch (_) {
      return const [];
    } finally {
      if (ownsClient) httpClient.close();
    }
  }

  /// Queries MangaBaka (for manga), AniList, and MAL/Jikan in parallel,
  /// deduplicating overlaps while keeping MangaBaka-only obscure titles intact.
  static Future<List<SeriesLookupMatch>> searchAllDatabases(
    String query, {
    required bool isManga,
    bool includeAdult = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final futures = <Future<List<SeriesLookupMatch>>>[
      if (isManga) searchMangaBaka(trimmed, limit: 8),
      searchAniList(trimmed, isManga: isManga, includeAdult: includeAdult, limit: 8),
      searchJikan(trimmed, isManga: isManga, limit: 5),
    ];
    final batches = await Future.wait(futures);

    final merged = <SeriesLookupMatch>[];
    final seenAnilist = <String>{};
    final seenMal = <String>{};
    final seenTitles = <String>{};

    for (final batch in batches) {
      for (final m in batch) {
        if (m.anilistId != null &&
            m.anilistId!.isNotEmpty &&
            !seenAnilist.add(m.anilistId!)) {
          continue;
        }
        if (m.malId != null && m.malId!.isNotEmpty && !seenMal.add(m.malId!)) {
          continue;
        }
        final normKey =
            '${m.provider == 'MangaBaka' ? 'mb' : 'db'}:${m.title.toLowerCase().trim()}:${m.year ?? 0}';
        if (!seenTitles.add(normKey)) continue;
        merged.add(m);
      }
    }
    return merged;
  }

  /// Filters raw Apple Vision OCR text blocks into clean, deduplicated
  /// title/author search candidates (removing prices, ISBNs, volume labels,
  /// URLs, and single-symbol noise).
  static List<String> extractTitleCandidates(
    List<OcrTextBlock> blocks, {
    int maxCandidates = 10,
  }) {
    final noisePattern = RegExp(
      r'^(?:vol\.?\s*\d+|ch\.?\s*\d+|isbn[\d\-xX\s]*|¥\s*\d[\d,]*|\$\s*\d[\d.,]*|https?://\S+|www\.\S+|©.*|\d{1,4}[pP]?|18\+|\+税|定価.*)$',
      caseSensitive: false,
    );
    final punctOnly = RegExp(r'^[\p{P}\p{S}\s\d]+$', unicode: true);
    final cjkPattern = RegExp(r'[\u3040-\u30FF\u3400-\u9FFF\uAC00-\uD7AF]');

    final seen = <String>{};
    final out = <String>[];

    for (final block in blocks) {
      final text = block.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isEmpty) continue;
      if (punctOnly.hasMatch(text)) continue;
      if (noisePattern.hasMatch(text)) continue;
      // Skip lone Latin characters (often OCR artifacts on manga borders),
      // while preserving 2+ char CJK/Japanese titles like 奇麗.
      final hasCjk = cjkPattern.hasMatch(text);
      if (!hasCjk && text.length < 3) continue;
      if (hasCjk && text.length < 2) continue;
      if (text.length > 72) continue;

      final key = text.toLowerCase();
      if (seen.add(key)) {
        out.add(text);
        if (out.length >= maxCandidates) break;
      }
    }
    return out;
  }

  static final RegExp _hangulRe =
      RegExp(r'[\uAC00-\uD7AF\u1100-\u11FF\u3130-\u318F]');
  static final RegExp _kanaRe = RegExp(r'[\u3040-\u30FF\uFF66-\uFF9F]');
  static final RegExp _hanRe = RegExp(r'[\u3400-\u9FFF\uF900-\uFAFF]');
  static final RegExp _latinRe = RegExp(r'[A-Za-z]');
  static final RegExp _nonAlnumUnicodeRe =
      RegExp(r'[\s\p{P}\p{S}]+', unicode: true);

  static const Set<String> _latinLangCodes = {
    'en',
    'es',
    'fr',
    'pt',
    'de',
    'it',
    'id',
    'vi',
    'pl',
    'tr',
    'nl',
    'sv',
    'ro',
    'cs',
    'hu',
    'fi',
    'da',
    'no',
    'tl',
  };

  /// Detects the primary script of a search query so extension search ordering
  /// and cross-script fallbacks match source languages accurately.
  static QueryScript detectQueryScript(String query) {
    final text = query.trim();
    if (text.isEmpty) return QueryScript.other;
    if (_hangulRe.hasMatch(text)) return QueryScript.korean;
    if (_kanaRe.hasMatch(text)) return QueryScript.japaneseKana;
    if (_hanRe.hasMatch(text)) return QueryScript.cjkIdeograph;
    if (_latinRe.hasMatch(text)) return QueryScript.latin;
    return QueryScript.other;
  }

  /// Normalizes an extension language tag (e.g., `en-US`, `zh-Hans`, `jp`, `all`)
  /// into a canonical short language code.
  static String normalizeExtensionLang(String? rawLang) {
    final cleaned = (rawLang ?? '').trim().toLowerCase();
    if (cleaned.isEmpty ||
        cleaned == 'all' ||
        cleaned == 'multi' ||
        cleaned == 'other') {
      return 'all';
    }
    final primary = cleaned.split(RegExp(r'[-_]')).first;
    return switch (primary) {
      'jp' || 'jpn' => 'ja',
      'kr' || 'kor' => 'ko',
      'cn' || 'tw' || 'hk' || 'zho' => 'zh',
      'eng' => 'en',
      _ => primary,
    };
  }

  /// Normalizes a series title for strict comparison across punctuation/case differences.
  static String normalizeTitleForComparison(String value) {
    return value.trim().toLowerCase().replaceAll(_nonAlnumUnicodeRe, '');
  }

  /// Stably orders installed extensions so sources whose language matches the
  /// query's script (followed by multi-language `all` sources) execute first.
  static List<T> prioritizeExtensionSources<T>(
    List<T> sources,
    String query,
    String? Function(T source) langOf,
  ) {
    if (sources.length < 2) return List<T>.from(sources);
    final script = detectQueryScript(query);
    if (script == QueryScript.other) return List<T>.from(sources);

    int bucketFor(String lang) {
      switch (script) {
        case QueryScript.japaneseKana:
          if (lang == 'ja') return 0;
          if (lang == 'all') return 1;
          if (lang == 'en') return 2;
          if (lang == 'zh') return 3;
          if (lang == 'ko') return 4;
          return 5;
        case QueryScript.cjkIdeograph:
          if (lang == 'ja' || lang == 'zh') return 0;
          if (lang == 'all') return 1;
          if (lang == 'en') return 2;
          if (lang == 'ko') return 3;
          return 4;
        case QueryScript.korean:
          if (lang == 'ko') return 0;
          if (lang == 'all') return 1;
          if (lang == 'en') return 2;
          if (lang == 'ja') return 3;
          if (lang == 'zh') return 4;
          return 5;
        case QueryScript.latin:
          if (lang == 'en') return 0;
          if (lang == 'all') return 1;
          if (_latinLangCodes.contains(lang)) return 2;
          if (lang == 'ja') return 3;
          if (lang == 'ko') return 4;
          if (lang == 'zh') return 5;
          return 6;
        case QueryScript.other:
          return 0;
      }
    }

    final indexed = sources.asMap().entries.toList(growable: false);
    indexed.sort((a, b) {
      final ba = bucketFor(normalizeExtensionLang(langOf(a.value)));
      final bb = bucketFor(normalizeExtensionLang(langOf(b.value)));
      return ba != bb ? ba.compareTo(bb) : a.key.compareTo(b.key);
    });
    return indexed.map((e) => e.value).toList(growable: false);
  }

  static bool _isCjkOrKorean(QueryScript script) =>
      script == QueryScript.japaneseKana ||
      script == QueryScript.cjkIdeograph ||
      script == QueryScript.korean;

  /// Extracts the complementary cross-script title from a specific [match]
  /// relative to [primaryTitle] (e.g., romaji/English for a Japanese title, or
  /// native Japanese/Korean/Chinese for a Latin title).
  static String? pickCrossScriptTitleFromMatch(
    SeriesLookupMatch match, {
    required String primaryTitle,
  }) {
    final normPrimary = normalizeTitleForComparison(primaryTitle);
    if (normPrimary.isEmpty) return null;

    final primaryScript = detectQueryScript(primaryTitle);
    final wantLatin = _isCjkOrKorean(primaryScript);
    final wantNative = primaryScript == QueryScript.latin;
    if (!wantLatin && !wantNative) return null;

    final candidates = wantLatin
        ? <String?>[match.title, match.romajiTitle, ...match.altTitles]
        : <String?>[match.nativeTitle, ...match.altTitles, match.title];

    for (final raw in candidates) {
      final candidate = raw?.trim() ?? '';
      if (candidate.isEmpty) continue;
      if (normalizeTitleForComparison(candidate) == normPrimary) continue;
      final candidateScript = detectQueryScript(candidate);
      if (wantLatin && candidateScript == QueryScript.latin) {
        return candidate;
      }
      if (wantNative && _isCjkOrKorean(candidateScript)) {
        return candidate;
      }
    }
    return null;
  }

  /// Given the active search [query] and database lookup [matches], returns a
  /// verified cross-script canonical title ONLY when a database match explicitly
  /// lists [query] among its known titles.
  static String? pickVerifiedCrossScriptTitle(
    String query,
    List<SeriesLookupMatch> matches,
  ) {
    final normQuery = normalizeTitleForComparison(query);
    if (normQuery.isEmpty) return null;

    for (final match in matches) {
      final confirmsQuery = match.searchableTitles.any(
        (t) => normalizeTitleForComparison(t) == normQuery,
      );
      if (!confirmsQuery) continue;
      final alt = pickCrossScriptTitleFromMatch(match, primaryTitle: query);
      if (alt != null && alt.isNotEmpty) return alt;
    }
    return null;
  }

  static bool _langMatchesScript(String lang, QueryScript script) {
    return switch (script) {
      QueryScript.latin => _latinLangCodes.contains(lang),
      QueryScript.japaneseKana => lang == 'ja',
      QueryScript.cjkIdeograph => lang == 'ja' || lang == 'zh',
      QueryScript.korean => lang == 'ko',
      QueryScript.other => false,
    };
  }

  /// Selects the best primary and optional zero-result fallback query for an
  /// extension of language [sourceLang], combining [primaryQuery] with a
  /// verified cross-script [altQuery] when available.
  static ({String primary, String? fallback}) selectExtensionQueriesForLang({
    required String primaryQuery,
    String? altQuery,
    String? sourceLang,
  }) {
    final p = primaryQuery.trim();
    final a = altQuery?.trim();
    if (a == null ||
        a.isEmpty ||
        normalizeTitleForComparison(a) == normalizeTitleForComparison(p)) {
      return (primary: p, fallback: null);
    }

    final lang = normalizeExtensionLang(sourceLang);
    if (lang == 'all') {
      return (primary: p, fallback: a);
    }

    final primaryScript = detectQueryScript(p);
    final altScript = detectQueryScript(a);
    final langMatchesPrimary = _langMatchesScript(lang, primaryScript);
    final langMatchesAlt = _langMatchesScript(lang, altScript);

    if (langMatchesAlt && !langMatchesPrimary) {
      // e.g., EN source with Japanese query + verified English/romaji alt -> use alt first.
      // e.g., JA source with Latin query + verified Japanese native alt -> use alt first, fall back to romaji.
      final fallback = (primaryScript == QueryScript.latin &&
              (lang == 'ja' || lang == 'ko' || lang == 'zh'))
          ? p
          : null;
      return (primary: a, fallback: fallback);
    }

    return (primary: p, fallback: null);
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final v in values) {
      final s = v?.toString().trim() ?? '';
      if (s.isNotEmpty) return s;
    }
    return '';
  }
}
