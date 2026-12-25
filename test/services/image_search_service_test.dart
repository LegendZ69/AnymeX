import 'dart:typed_data';

import 'package:anymex/services/image_search/image_search_service.dart';
import 'package:anymex/services/image_search/native_image_search_bridge.dart';
import 'package:anymex/utils/sauce_finder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
}
