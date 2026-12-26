import 'package:anymex/services/image_search/image_search_service.dart';
import 'package:anymex/services/image_search/native_image_search_bridge.dart';
import 'package:anymex/utils/sauce_finder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('ReverseImageEngine URLs', () {
    const sampleUrl = 'https://cdn.example.com/covers/kirei cover.jpg?v=1&w=400';

    test('builds properly encoded direct URLs for all engines', () {
      final encoded = Uri.encodeComponent(sampleUrl);
      expect(
        ReverseImageEngine.googleLens.searchByUrl(sampleUrl),
        'https://lens.google.com/uploadbyurl?url=$encoded',
      );
      expect(
        ReverseImageEngine.yandex.searchByUrl(sampleUrl),
        'https://yandex.com/images/search?rpt=imageview&url=$encoded',
      );
      expect(
        ReverseImageEngine.sauceNao.searchByUrl(sampleUrl),
        'https://saucenao.com/search.php?url=$encoded',
      );
      expect(
        ReverseImageEngine.ascii2d.searchByUrl(sampleUrl),
        'https://ascii2d.net/search/url/$encoded',
      );
      expect(
        ReverseImageEngine.bingVisual.searchByUrl(sampleUrl),
        contains('iss=sbi'),
      );
      expect(
        ReverseImageEngine.iqdb.searchByUrl(sampleUrl),
        'https://iqdb.org/?url=$encoded',
      );
    });

    test('distinguishes public HTTP URLs from local paths and loopback hosts', () {
      expect(ImageSearchService.isPublicHttpUrl('https://cdn.mangabaka.org/a.jpg'), isTrue);
      expect(ImageSearchService.isPublicHttpUrl('http://127.0.0.1:8080/a.jpg'), isFalse);
      expect(ImageSearchService.isPublicHttpUrl('http://localhost/a.jpg'), isFalse);
      expect(ImageSearchService.isPublicHttpUrl('file:///tmp/cover.png'), isFalse);
      expect(ImageSearchService.isPublicHttpUrl('/Users/me/cover.png'), isFalse);
      expect(ImageSearchService.isPublicHttpUrl(''), isFalse);
    });

    test('detects image MIME types from magic bytes', () {
      expect(
        ImageSearchService.detectMimeType(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D])),
        'image/png',
      );
      expect(
        ImageSearchService.detectMimeType(Uint8List.fromList([
          0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
        ])),
        'image/webp',
      );
      expect(
        ImageSearchService.detectMimeType(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        'image/jpeg',
      );
    });
  });

  group('SauceFinder trace.moe parsing', () {
    test('parses anilistInfo object and deduplicates by AniList ID keeping highest similarity', () {
      final raw = [
        {
          'anilist': {
            'id': 21,
            'idMal': 21,
            'isAdult': false,
            'title': {
              'native': 'ONE PIECE',
              'romaji': 'ONE PIECE',
              'english': 'One Piece',
            },
            'synonyms': ['OP'],
          },
          'filename': '[Sub] One Piece - 1015.mp4',
          'episode': 1015,
          'from': 754.2,
          'to': 756.0,
          'similarity': 0.91,
          'image': 'https://media.trace.moe/img1.jpg',
          'video': 'https://media.trace.moe/vid1.mp4',
        },
        {
          'anilist': {
            'id': 21,
            'idMal': 21,
            'isAdult': false,
            'title': {
              'native': 'ONE PIECE',
              'romaji': 'ONE PIECE',
              'english': 'One Piece',
            },
          },
          'filename': '[Sub] One Piece - 1015.mp4',
          'episode': 1015,
          'from': 755.0,
          'to': 757.0,
          'similarity': 0.97,
          'image': 'https://media.trace.moe/img2.jpg',
          'video': 'https://media.trace.moe/vid2.mp4',
        },
        {
          'anilist': 1535,
          'filename': '[Group] Death Note - 01.mkv',
          'episode': 1,
          'from': 65.0,
          'to': 67.0,
          'similarity': 0.82,
          'image': 'https://media.trace.moe/img3.jpg',
          'video': 'https://media.trace.moe/vid3.mp4',
        },
      ];

      final results = SauceFinder.parseTraceMoeResults(raw);
      expect(results, hasLength(2));
      expect(results.first.anilistId, '21');
      expect(results.first.malId, '21');
      expect(results.first.displayTitle, 'One Piece');
      expect(results.first.similarity, closeTo(0.97, 0.0001));
      expect(results.first.formattedTimestamp, '12:35');

      expect(results[1].anilistId, '1535');
      expect(results[1].displayTitle, 'Death Note');
      expect(results[1].formattedTimestamp, '01:05');
    });
  });

  group('MangaBaka & SauceNAO parsing', () {
    test('parses obscure MangaBaka-only series (e.g. Kirei one-shot)', () {
      final payload = {
        'status': 200,
        'data': [
          {
            'id': 597860,
            'title': 'Kirei',
            'native_title': '奇麗',
            'romanized_title': 'Kirei',
            'type': 'manga',
            'status': 'completed',
            'year': 2026,
            'canonical_url': 'https://mangabaka.org/manga/597860/Kirei',
            'cover': {
              'x350': {'x1': 'https://cdn.mangabaka.dev/imgproxy/plain/x350@1/abc'},
            },
            'source': {
              'anilist': {'id': null},
              'my_anime_list': {'id': null},
            },
            'authors': ['Mori Tonkatsu'],
          },
        ],
      };

      final matches = ImageSearchService.parseMangaBakaSearch(payload);
      expect(matches, hasLength(1));
      final m = matches.first;
      expect(m.provider, 'MangaBaka');
      expect(m.title, 'Kirei');
      expect(m.nativeTitle, '奇麗');
      expect(m.searchableTitles, containsAll(['Kirei', '奇麗']));
      expect(m.coverUrl, 'https://cdn.mangabaka.dev/imgproxy/plain/x350@1/abc');
      expect(m.year, 2026);
      expect(m.anilistId, isNull);
    });

    test('parses SauceNAO JSON matches and filters low-similarity noise', () {
      final payload = {
        'results': [
          {
            'header': {
              'similarity': '92.4',
              'thumbnail': 'https://img.saucenao.com/thumb.jpg',
              'index_name': 'Index #37: MangaDex',
            },
            'data': {
              'source': 'Kirei',
              'author': 'Mori Tonkatsu',
              'md_id': '12345',
              'ext_urls': ['https://mangadex.org/chapter/12345'],
            },
          },
          {
            'header': {
              'similarity': '25.0',
              'thumbnail': '',
              'index_name': 'Low Match',
            },
            'data': {'source': 'Unrelated'},
          },
        ],
      };

      final matches = ImageSearchService.parseSauceNaoResults(payload);
      expect(matches, hasLength(1));
      expect(matches.first.title, 'Kirei');
      expect(matches.first.author, 'Mori Tonkatsu');
      expect(matches.first.mangadexId, '12345');
      expect(matches.first.primaryUrl, 'https://mangadex.org/chapter/12345');
    });
  });

  group('OCR title candidate extraction', () {
    test('preserves 2-char CJK titles while filtering prices, volumes, and punctuation', () {
      final blocks = [
        const OcrTextBlock(text: '奇麗', prominence: 0.9),
        const OcrTextBlock(text: '森とんかつ', prominence: 0.7),
        const OcrTextBlock(text: 'VOL. 1', prominence: 0.5),
        const OcrTextBlock(text: '¥680', prominence: 0.4),
        const OcrTextBlock(text: 'ISBN978-4-00-000000-0', prominence: 0.3),
        const OcrTextBlock(text: '© 2026 Publisher', prominence: 0.2),
        const OcrTextBlock(text: 'a', prominence: 0.2),
        const OcrTextBlock(text: '18+', prominence: 0.2),
        const OcrTextBlock(text: '奇麗', prominence: 0.1),
      ];

      final candidates = ImageSearchService.extractTitleCandidates(blocks);
      expect(candidates, ['奇麗', '森とんかつ']);
    });
  });

  group('Smart extension search prioritization & cross-script lookup', () {
    test('detects query scripts accurately', () {
      expect(
        ImageSearchService.detectQueryScript('人形の傷跡'),
        QueryScript.japaneseKana,
      );
      expect(
        ImageSearchService.detectQueryScript('奇麗'),
        QueryScript.cjkIdeograph,
      );
      expect(
        ImageSearchService.detectQueryScript('나 혼자만 레벨업'),
        QueryScript.korean,
      );
      expect(
        ImageSearchService.detectQueryScript('Ningyo no Kizuato'),
        QueryScript.latin,
      );
      expect(
        ImageSearchService.detectQueryScript('12345'),
        QueryScript.other,
      );
    });

    test('prioritizes script-matching and multi-language sources stably', () {
      final sources = [
        (name: 'EN1', lang: 'en'),
        (name: 'KO1', lang: 'ko'),
        (name: 'ALL1', lang: 'all'),
        (name: 'JA1', lang: 'ja'),
        (name: 'ZH1', lang: 'zh-Hans'),
        (name: 'JA2', lang: 'jp'),
        (name: 'ALL2', lang: ''),
      ];

      final jpOrdered = ImageSearchService.prioritizeExtensionSources(
        sources,
        '人形の傷跡',
        (s) => s.lang,
      );
      expect(
        jpOrdered.map((s) => s.name).toList(),
        ['JA1', 'JA2', 'ALL1', 'ALL2', 'EN1', 'ZH1', 'KO1'],
      );

      final koOrdered = ImageSearchService.prioritizeExtensionSources(
        sources,
        '나 혼자만 레벨업',
        (s) => s.lang,
      );
      expect(
        koOrdered.map((s) => s.name).toList(),
        ['KO1', 'ALL1', 'ALL2', 'EN1', 'JA1', 'JA2', 'ZH1'],
      );

      final latinOrdered = ImageSearchService.prioritizeExtensionSources(
        sources,
        'Ningyo no Kizuato',
        (s) => s.lang,
      );
      expect(
        latinOrdered.map((s) => s.name).toList(),
        ['EN1', 'ALL1', 'ALL2', 'JA1', 'JA2', 'KO1', 'ZH1'],
      );
    });

    test('picks verified cross-script title only when database match confirms query', () {
      const ningyo = SeriesLookupMatch(
        provider: 'MangaBaka',
        id: '101',
        title: 'Ningyo no Kizuato',
        nativeTitle: '人形の傷跡',
        romajiTitle: 'Ningyo no Kizuato',
        isManga: true,
      );
      const soloLeveling = SeriesLookupMatch(
        provider: 'MangaBaka',
        id: '202',
        title: 'Solo Leveling',
        nativeTitle: '나 혼자만 레벨업',
        isManga: true,
      );

      expect(
        ImageSearchService.pickVerifiedCrossScriptTitle('人形の傷跡', [ningyo]),
        'Ningyo no Kizuato',
      );
      expect(
        ImageSearchService.pickVerifiedCrossScriptTitle(
          'ningyo no kizuato!',
          [ningyo],
        ),
        '人形の傷跡',
      );
      expect(
        ImageSearchService.pickVerifiedCrossScriptTitle(
          '나 혼자만 레벨업',
          [soloLeveling],
        ),
        'Solo Leveling',
      );
      // Unrelated query should NOT return a false-positive alt title
      expect(
        ImageSearchService.pickVerifiedCrossScriptTitle(
          'Unrelated Manga',
          [ningyo, soloLeveling],
        ),
        isNull,
      );
    });

    test('selects optimal primary and fallback extension queries by language', () {
      // Japanese primary + verified romaji alt:
      final jaOnJa = ImageSearchService.selectExtensionQueriesForLang(
        primaryQuery: '人形の傷跡',
        altQuery: 'Ningyo no Kizuato',
        sourceLang: 'ja',
      );
      expect(jaOnJa.primary, '人形の傷跡');
      expect(jaOnJa.fallback, isNull);

      final jaOnEn = ImageSearchService.selectExtensionQueriesForLang(
        primaryQuery: '人形の傷跡',
        altQuery: 'Ningyo no Kizuato',
        sourceLang: 'en',
      );
      expect(jaOnEn.primary, 'Ningyo no Kizuato');
      expect(jaOnEn.fallback, isNull);

      final jaOnAll = ImageSearchService.selectExtensionQueriesForLang(
        primaryQuery: '人形の傷跡',
        altQuery: 'Ningyo no Kizuato',
        sourceLang: 'all',
      );
      expect(jaOnAll.primary, '人形の傷跡');
      expect(jaOnAll.fallback, 'Ningyo no Kizuato');

      // Latin primary + verified Japanese native alt:
      final enOnJa = ImageSearchService.selectExtensionQueriesForLang(
        primaryQuery: 'Ningyo no Kizuato',
        altQuery: '人形の傷跡',
        sourceLang: 'ja',
      );
      expect(enOnJa.primary, '人形の傷跡');
      expect(enOnJa.fallback, 'Ningyo no Kizuato');

      // Latin primary + verified Korean alt must not override Japanese sources:
      final koAltOnJa = ImageSearchService.selectExtensionQueriesForLang(
        primaryQuery: 'Solo Leveling',
        altQuery: '나 혼자만 레벨업',
        sourceLang: 'ja',
      );
      expect(koAltOnJa.primary, 'Solo Leveling');
      expect(koAltOnJa.fallback, isNull);
    });
  });

  group('NativeImageSearchBridge drag-and-drop dispatch', () {
    test('routes drag state and dropped payloads to the topmost registered target', () async {
      final firstDragStates = <bool>[];
      final firstDrops = <DroppedImagePayload>[];
      final secondDragStates = <bool>[];
      final secondDrops = <DroppedImagePayload>[];

      final unregisterFirst = NativeImageSearchBridge.registerDropTarget(
        onDragStateChanged: firstDragStates.add,
        onImageDropped: firstDrops.add,
      );
      final unregisterSecond = NativeImageSearchBridge.registerDropTarget(
        onDragStateChanged: secondDragStates.add,
        onImageDropped: secondDrops.add,
      );

      final sampleBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);

      await NativeImageSearchBridge.handleMethodCallForTest(
        const MethodCall('onDragStateChanged', {'dragging': true}),
      );
      await NativeImageSearchBridge.handleMethodCallForTest(
        MethodCall('onImageDropped', {
          'bytes': sampleBytes,
          'filename': 'cover.png',
          'path': '/tmp/cover.png',
        }),
      );

      expect(firstDragStates, isEmpty);
      expect(firstDrops, isEmpty);
      expect(secondDragStates, [true]);
      expect(secondDrops, hasLength(1));
      expect(secondDrops.single.filename, 'cover.png');
      expect(secondDrops.single.bytes, sampleBytes);

      // Unregistering top target hands control back to previous target.
      unregisterSecond();
      await NativeImageSearchBridge.handleMethodCallForTest(
        const MethodCall('onImageDropped', {
          'url': 'https://cdn.example.com/cover.jpg',
        }),
      );
      expect(firstDrops, hasLength(1));
      expect(firstDrops.single.url, 'https://cdn.example.com/cover.jpg');

      unregisterFirst();
    });
  });
}
