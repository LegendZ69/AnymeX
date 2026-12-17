import 'dart:async';
import 'dart:io';

import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/utils/download_isolate_pool.dart' as dl;
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex_extension_runtime_bridge/AnymeXBridge.dart';
import 'package:anymex_extension_runtime_bridge/Models/Source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Chapter identity & folder naming for split/paid chapters', () {
    test('distinguishes chapters sharing the same chapter number by link', () {
      final ch2Part1 = Chapter(
        link: '130303',
        title: '第2話 -1',
        number: 2.0,
      );
      final ch2Part2Locked = Chapter(
        link: '130306',
        title: '🔒 第2話 -2',
        number: 2.0,
      );
      final ch2Part2Unlocked = Chapter(
        link: '130306',
        title: '第2話 -2',
        number: 2.0,
      );

      expect(
        DownloadController.chaptersMatch(
          ch2Part1,
          number: ch2Part2Locked.number,
          link: ch2Part2Locked.link,
          title: ch2Part2Locked.title,
        ),
        isFalse,
      );
      expect(
        DownloadController.chaptersMatch(
          ch2Part2Locked,
          number: ch2Part2Unlocked.number,
          link: ch2Part2Unlocked.link,
          title: ch2Part2Unlocked.title,
        ),
        isTrue,
      );
    });

    test('strips lock icon when matching or naming chapter folders', () {
      final locked = Chapter(
        link: '130306',
        title: '🔒 第2話 -2',
        number: 2.0,
      );
      final unlocked = Chapter(
        link: '130306',
        title: '第2話 -2',
        number: 2.0,
      );

      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(locked),
        equals('第2話 -2'),
      );
      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(unlocked),
        equals('第2話 -2'),
      );
      expect(
        DownloadController.chaptersMatch(
          locked,
          number: 2.0,
          title: '第2話 -2',
        ),
        isTrue,
      );
    });

    test('preserves Ch. N folder naming for generic Chapter N titles', () {
      final generic = Chapter(
        link: '/manga/chapter-5',
        title: 'Chapter 5',
        number: 5.0,
      );
      final split1 = Chapter(
        link: '129676',
        title: '第1話 -1',
        number: 1.0,
      );
      final split2 = Chapter(
        link: '129679',
        title: '第1話 -2',
        number: 1.0,
      );

      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(generic),
        equals('Ch. 5'),
      );
      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(split1),
        equals('第1話 -1'),
      );
      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(split2),
        equals('第1話 -2'),
      );
      expect(
        ActiveMangaDownloadTask.buildChapterFolderName(
          generic,
          disambiguateWithLink: true,
        ),
        isNot(equals('Ch. 5')),
      );
    });
  });

  group('Flat Layout v2 media directory detection', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anymex_dl_flat_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('detects Layout v2 manga title directory via metadata.json or images',
        () async {
      final v2WithMeta = Directory(p.join(tempDir.path, 'Manga Title A'));
      await v2WithMeta.create(recursive: true);
      await File(p.join(v2WithMeta.path, 'metadata.json')).writeAsString('{}');
      await Directory(p.join(v2WithMeta.path, 'Ch. 1')).create();

      final v2WithImagesOnly = Directory(p.join(tempDir.path, 'Manga Title B'));
      final chDir = Directory(p.join(v2WithImagesOnly.path, 'Ch. 1'));
      await chDir.create(recursive: true);
      await File(p.join(chDir.path, 'page_001.jpg')).writeAsBytes([1, 2, 3]);

      final legacyExtDir = Directory(p.join(tempDir.path, 'Flower Comics'));
      final legacyTitleDir = Directory(p.join(legacyExtDir.path, 'Title C'));
      final legacyChDir = Directory(p.join(legacyTitleDir.path, 'Ch. 1'));
      await legacyChDir.create(recursive: true);
      await File(p.join(legacyTitleDir.path, 'metadata.json'))
          .writeAsString('{}');
      await File(p.join(legacyChDir.path, 'page_001.jpg'))
          .writeAsBytes([4, 5, 6]);

      expect(
        await DownloadController.isFlatMediaDir(v2WithMeta, 'Manga'),
        isTrue,
      );
      expect(
        await DownloadController.isFlatMediaDir(v2WithImagesOnly, 'Manga'),
        isTrue,
      );
      expect(
        await DownloadController.isFlatMediaDir(legacyExtDir, 'Manga'),
        isFalse,
      );
    });
  });

  group('getPageImageHeaders cookie and user-agent propagation', () {
    tearDown(() {
      AnymeXRuntimeBridge.cookiesMap.clear();
      AnymeXRuntimeBridge.userAgentMap.clear();
    });

    test('attaches synced cookies & UA for same-site image URLs only', () {
      AnymeXRuntimeBridge.cookiesMap['flowercomics.jp'] =
          'session=secret123; __Host-token=xyz';
      AnymeXRuntimeBridge.userAgentMap['flowercomics.jp'] =
          'Mozilla/5.0 CustomWebView/1.0';

      final sameSiteHeaders = getPageImageHeaders(
        null,
        'https://flowercomics.jp',
        'https://img.flowercomics.jp/chapter/131227/001.webp',
      );
      expect(
        sameSiteHeaders['Cookie'],
        equals('session=secret123; __Host-token=xyz'),
      );
      expect(
        sameSiteHeaders['User-Agent'],
        equals('Mozilla/5.0 CustomWebView/1.0'),
      );

      final unrelatedHeaders = getPageImageHeaders(
        null,
        'https://flowercomics.jp',
        'https://cdn.unrelated-host.example/image.jpg',
      );
      expect(unrelatedHeaders.containsKey('Cookie'), isFalse);
    });

    test('does not inject remote headers into local MangaImageProxy URLs', () {
      AnymeXRuntimeBridge.cookiesMap['flowercomics.jp'] = 'session=secret123';

      final proxyHeaders = getPageImageHeaders(
        const {},
        'https://flowercomics.jp',
        'http://127.0.0.1:51353/image?sourceId=123&imageUrl=https%3A%2F%2Fimg.flowercomics.jp%2F1.webp',
      );
      expect(proxyHeaders, isEmpty);
    });
  });

  group('DownloadIsolatePool manga resilience and fast-fail', () {
    late HttpServer server;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anymex_pool_test_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      await server.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('fast-fails when initial pages all return HTTP 500 instead of stalling at 0%', () async {
      int hitCount = 0;
      server.listen((req) {
        hitCount++;
        req.response.statusCode = 500;
        req.response.headers.contentType = ContentType.text;
        req.response.write('Proxy fetch failed: upstream error');
        req.response.close();
      });

      final pages = List.generate(
        25,
        (i) => dl.PageUrl(
          url: 'http://127.0.0.1:${server.port}/page_$i.jpg',
          fileName: p.join(tempDir.path, 'page_${i + 1}.jpg'),
        ),
      );

      final completer = Completer<Object>();
      final sw = Stopwatch()..start();
      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'test_fast_fail_500',
        pageUrls: pages,
        concurrentDownloads: 3,
        itemType: ItemType.manga,
        onProgress: (_) {},
        onComplete: () => completer.complete('unexpected_complete'),
        onError: (e) => completer.complete(e),
      );

      final result = await completer.future.timeout(const Duration(seconds: 15));
      sw.stop();

      expect(result, isA<dl.DownloadPoolException>());
      expect(result.toString(), contains('0/25 succeeded'));
      expect(result.toString(), contains('HTTP 500'));
      // Should abort well before trying all 25 pages across multiple passes.
      expect(hitCount, lessThan(25));
      expect(sw.elapsed.inSeconds, lessThan(10));
    });

    test('rejects 0-byte empty responses and HTML pages, succeeds on valid images', () async {
      server.listen((req) {
        if (req.uri.path == '/empty.jpg') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType('image', 'jpeg');
          req.response.close();
        } else if (req.uri.path == '/html.jpg') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html><body>Login required</body></html>');
          req.response.close();
        } else {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType('image', 'jpeg');
          req.response.add(const [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]);
          req.response.close();
        }
      });

      final emptyTarget = File(p.join(tempDir.path, 'empty.jpg'));
      final emptyErr = Completer<Object>();
      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'test_empty_page',
        pageUrls: [
          dl.PageUrl(
            url: 'http://127.0.0.1:${server.port}/empty.jpg',
            fileName: emptyTarget.path,
          ),
        ],
        concurrentDownloads: 1,
        itemType: ItemType.manga,
        onProgress: (_) {},
        onComplete: () => emptyErr.complete('unexpected'),
        onError: (e) => emptyErr.complete(e),
      );
      expect(await emptyErr.future.timeout(const Duration(seconds: 10)), isA<dl.DownloadPoolException>());
      expect(emptyTarget.existsSync(), isFalse);

      final htmlTarget = File(p.join(tempDir.path, 'html.jpg'));
      final htmlErr = Completer<Object>();
      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'test_html_page',
        pageUrls: [
          dl.PageUrl(
            url: 'http://127.0.0.1:${server.port}/html.jpg',
            fileName: htmlTarget.path,
          ),
        ],
        concurrentDownloads: 1,
        itemType: ItemType.manga,
        onProgress: (_) {},
        onComplete: () => htmlErr.complete('unexpected'),
        onError: (e) => htmlErr.complete(e),
      );
      final htmlRes = await htmlErr.future.timeout(const Duration(seconds: 10));
      expect(htmlRes, isA<dl.DownloadPoolException>());
      expect(htmlRes.toString(), contains('HTML'));
      expect(htmlTarget.existsSync(), isFalse);

      final okPages = List.generate(
        5,
        (i) => dl.PageUrl(
          url: 'http://127.0.0.1:${server.port}/ok_$i.jpg',
          fileName: p.join(tempDir.path, 'ok_$i.jpg'),
        ),
      );
      int lastCompleted = 0;
      final okDone = Completer<void>();
      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'test_ok_pages',
        pageUrls: okPages,
        concurrentDownloads: 3,
        itemType: ItemType.manga,
        onProgress: (prog) => lastCompleted = prog.completed,
        onComplete: () => okDone.complete(),
        onError: (e) => okDone.completeError(e),
      );
      await okDone.future.timeout(const Duration(seconds: 10));
      expect(lastCompleted, equals(5));
      for (final page in okPages) {
        expect(File(page.fileName!).lengthSync(), equals(6));
      }
    });
  });
}
