import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:anymex/controllers/track/track_binding.dart';
import 'package:anymex/controllers/track/track_binding_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/database/kv_helper.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/download_screen.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/services/koharu/koharu_bridge_service.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

class _TestSettings extends Settings {
  _TestSettings() {
    uiSettings = UISettings().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {}
}

class _TestTrackBindingController extends TrackBindingController {
  @override
  List<TrackBinding> getBindingsFor(String mediaId) => const [];
}

class _TestDownloadController extends DownloadController {
  _TestDownloadController({
    required String rootPath,
    required String statePath,
  }) {
    rootDirOverride = rootPath;
    stateDirOverride = statePath;
  }

  @override
  // ignore: must_call_super
  void onInit() {
    isInitialized.value = true;
  }
}

class _StubKoharuNativeBridge extends KoharuNativeBridge {
  final List<({String projectPath, List<({String label, String filePath})> pages})>
      writes = [];

  @override
  Future<KoharuWriteResult> createOrAppendProject({
    required String projectPath,
    required List<({String label, String filePath})> pages,
    bool appendIfExists = true,
    bool skipDuplicates = true,
  }) async {
    writes.add((projectPath: projectPath, pages: List.of(pages)));
    return KoharuWriteResult(
      projectPath: projectPath,
      documentId: 'doc_test',
      revision: writes.length,
      addedPages: pages.length,
      skippedDuplicates: 0,
      totalPages: pages.length,
      created: writes.length == 1,
    );
  }
}

class _FakeRemoteSource extends Source implements SourceMethods {
  _FakeRemoteSource({
    required this.pagesByChapterUrl,
    required String super.name,
    required String super.baseUrl,
  }) : super(id: 'fake_source', lang: 'ja', itemType: ItemType.manga);

  final Map<String, List<PageUrl>> pagesByChapterUrl;
  int getPageListCalls = 0;

  @override
  Source get source => this;

  @override
  Future<List<PageUrl>> getPageList(
    DEpisode episode, {
    SourceParams? parameters,
  }) async {
    getPageListCalls++;
    return pagesByChapterUrl[episode.url ?? ''] ?? const [];
  }

  @override
  Future<void> cancelRequest(String token) async {}

  @override
  Future<DMedia> getDetail(DMedia media, {SourceParams? parameters}) =>
      throw UnimplementedError();

  @override
  Future<List<dynamic>> getFilterList() async => const [];

  @override
  Future<Pages> getLatestUpdates(int page, {SourceParams? parameters}) =>
      throw UnimplementedError();

  @override
  Future<String?> getNovelContent(
    String chapterTitle,
    String chapterId, {
    SourceParams? parameters,
  }) async =>
      null;

  @override
  Future<Pages> getPopular(int page, {SourceParams? parameters}) =>
      throw UnimplementedError();

  @override
  Future<List<SourcePreference>> getPreference() async => const [];

  @override
  Future<List<Video>> getVideoList(
    DEpisode episode, {
    SourceParams? parameters,
  }) async =>
      const [];

  @override
  Stream<Video>? getVideoListStream(
    DEpisode episode, {
    SourceParams? parameters,
  }) =>
      null;

  @override
  Future<Pages> search(
    String query,
    int page,
    List<dynamic> filters, {
    SourceParams? parameters,
  }) =>
      throw UnimplementedError();

  @override
  Future<bool> setPreference(SourcePreference pref, dynamic value) async =>
      false;

  @override
  Future<void> stopHttpServer() async {}
}

class _FakeImageHttpClient extends http.BaseClient {
  _FakeImageHttpClient(this.onFetch);

  final void Function(Uri url) onFetch;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    onFetch(request.url);
    return http.StreamedResponse(
      Stream<List<int>>.value(_validJpegBytes),
      200,
      headers: const {'content-type': 'image/jpeg'},
    );
  }
}

Widget _wrapApp(Widget home) {
  return GetMaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: home,
  );
}

// Minimal valid JPEG SOI + APP0 payload recognized by ImageHeaderInspector & detectImageExtension.
const _validJpegBytes = <int>[
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
  0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01,
  0x00, 0x01, 0x00, 0x00, 0xFF, 0xD9,
];

void main() {
  late Directory tempRoot;
  late Directory downloadsDir;
  late Directory stateDir;
  late Directory koharuProjectsDir;
  late _TestDownloadController dlController;

  setUp(() async {
    Get.testMode = true;
    Get.reset();
    KvHelper.setMemoryOnlyForTesting(true);
    tempRoot = await Directory.systemTemp.createTemp('anymex_koharu_dl_test_');
    downloadsDir = await Directory(p.join(tempRoot.path, 'Downloads')).create();
    stateDir = await Directory(p.join(tempRoot.path, 'State')).create();
    koharuProjectsDir =
        await Directory(p.join(tempRoot.path, 'KoharuProjects')).create();

    Get.put<ThemeController>(ThemeController());
    Get.put<Settings>(_TestSettings());
    Get.put<TrackBindingController>(_TestTrackBindingController());
    dlController = Get.put<DownloadController>(
      _TestDownloadController(
        rootPath: downloadsDir.path,
        statePath: stateDir.path,
      ),
    ) as _TestDownloadController;
  });

  tearDown(() async {
    Get.reset();
    KvHelper.setMemoryOnlyForTesting(false);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('Send to Better Koharu download persistence', () {
    test(
      'persists remote chapters to AnymeX Downloads, marks chapters downloaded, '
      'populates Downloaded Media, and reuses local files on resend',
      () async {
        var imageFetchCount = 0;
        const baseUrl = 'https://rawlazy.example';
        const mangaTitle = 'おままごとはそのまま';
        const mediaId = '/manga-lazy/おままごとはそのまま-raw-free/';
        const posterUrl = 'https://example.com/poster.jpg';

        final ch1 = Chapter(
          number: 1.0,
          title: '第1話',
          link: '/omamagoto-ch1/',
          releaseDate: '01-01-1970',
          sourceName: 'RawLazy',
        );
        final ch2 = Chapter(
          number: 2.0,
          title: '第2話',
          link: '/omamagoto-ch2/',
          releaseDate: '01-01-1970',
          sourceName: 'RawLazy',
        );

        final source = _FakeRemoteSource(
          name: 'RawLazy',
          baseUrl: baseUrl,
          pagesByChapterUrl: {
            '/omamagoto-ch1/': [
              PageUrl('$baseUrl/ch1_p1.jpg'),
              PageUrl('$baseUrl/ch1_p2.jpg'),
            ],
            '/omamagoto-ch2/': [
              PageUrl('$baseUrl/ch2_p1.jpg'),
              PageUrl('$baseUrl/ch2_p2.jpg'),
              PageUrl('$baseUrl/ch2_p3.jpg'),
            ],
          },
        );

        final stubNative = _StubKoharuNativeBridge();
        final bridge = KoharuBridgeService(native: stubNative);
        final settings = KoharuSettings(
          projectsDirectory: koharuProjectsDir.path,
        );

        final result = await bridge.sendChaptersToKoharu(
          mangaTitle: mangaTitle,
          chapters: [ch1, ch2],
          projectName: mangaTitle,
          settings: settings,
          skipDuplicates: true,
          remoteSource: source,
          mediaId: mediaId,
          clientFactory: () => _FakeImageHttpClient((_) => imageFetchCount++),
          onChapterDownloaded: ({
            required Chapter chapter,
            required List<String> downloadedPageFiles,
          }) =>
              dlController.saveExternalDownloadedChapter(
            mangaTitle: mangaTitle,
            chapter: chapter,
            sourceImagePaths: downloadedPageFiles,
            extensionName: source.name ?? 'AnymeX',
            mediaId: mediaId,
            poster: posterUrl,
            scheduleResync: false,
          ),
        );

        expect(result.addedPages, 5);
        expect(source.getPageListCalls, 2);
        expect(imageFetchCount, 5);

        // Persisted files passed to Koharu native bridge must remain on disk
        // after sendChaptersToKoharu cleans up its temporary staging dirs.
        expect(stubNative.writes, hasLength(1));
        for (final page in stubNative.writes.single.pages) {
          expect(File(page.filePath).existsSync(), isTrue);
          expect(
            p.isWithin(downloadsDir.path, page.filePath),
            isTrue,
          );
        }

        // Immediately shows in Downloaded Media with poster preserved.
        expect(dlController.downloadedMedia, hasLength(1));
        final summary = dlController.downloadedMedia.single;
        expect(summary.title, mangaTitle);
        expect(summary.mediaType, 'Manga');
        expect(summary.poster, posterUrl);

        // Immediately shows as downloaded (no AnymeX download arrow!) and has local path.
        for (final ch in [ch1, ch2]) {
          final state = dlController.getChapterState(
            'RawLazy',
            mangaTitle,
            ch.number,
            chapterLink: ch.link,
            chapterTitle: ch.title,
            mediaId: mediaId,
          );
          expect(state.status, DownloadItemStatus.downloaded);

          final localPath = resolveChapterLocalPathSync(
            chapter: ch,
            extName: 'RawLazy',
            mediaTitle: mangaTitle,
            mediaId: mediaId,
            downloadController: dlController,
          );
          expect(localPath, isNotNull);
          expect(Directory(localPath!).existsSync(), isTrue);
        }

        // Survives a full disk resync with cache cleared.
        dlController.mangaMetaCache.clear();
        await dlController.resyncDownloads();
        expect(dlController.downloadedMedia, hasLength(1));
        expect(
          dlController.getChapterState(
            'RawLazy',
            mangaTitle,
            1.0,
            chapterLink: ch1.link,
            chapterTitle: ch1.title,
            mediaId: mediaId,
          ).status,
          DownloadItemStatus.downloaded,
        );
        expect(
          dlController.getChapterState(
            'RawLazy',
            mangaTitle,
            2.0,
            chapterLink: ch2.link,
            chapterTitle: ch2.title,
            mediaId: mediaId,
          ).status,
          DownloadItemStatus.downloaded,
        );

        // Re-sending the same chapters reuses the saved local files with zero network calls.
        final callsBefore = source.getPageListCalls;
        final fetchesBefore = imageFetchCount;
        final resend = await bridge.sendChaptersToKoharu(
          mangaTitle: mangaTitle,
          chapters: [ch1, ch2],
          projectName: '$mangaTitle Copy',
          settings: settings,
          skipDuplicates: true,
          remoteSource: source,
          mediaId: mediaId,
          clientFactory: () => _FakeImageHttpClient((_) => imageFetchCount++),
        );
        expect(resend.addedPages, 5);
        expect(source.getPageListCalls, callsBefore);
        expect(imageFetchCount, fetchesBefore);
      },
    );
  });

  group('DownloadController cache, index, and resync robustness', () {
    test('does not overwrite Anime summary when Manga has the same title', () async {
      // Seed an Anime file and resync.
      final animeDir =
          await Directory(p.join(downloadsDir.path, 'Anime', 'Shared Title'))
              .create(recursive: true);
      await File(p.join(animeDir.path, 'Episode 1.mp4'))
          .writeAsBytes([0, 1, 2, 3, 4]);
      await dlController.resyncDownloads();
      expect(
        dlController.downloadedMedia.where((m) => m.mediaType == 'Anime'),
        hasLength(1),
      );

      // Save a Manga chapter with the exact same title.
      final tmpPage = File(p.join(tempRoot.path, 'page1.jpg'));
      await tmpPage.writeAsBytes(_validJpegBytes);
      await dlController.saveExternalDownloadedChapter(
        mangaTitle: 'Shared Title',
        chapter: Chapter(number: 1.0, title: 'Chapter 1', link: '/ch-1'),
        sourceImagePaths: [tmpPage.path],
        scheduleResync: false,
      );

      expect(
        dlController.downloadedMedia.where((m) => m.mediaType == 'Anime'),
        hasLength(1),
      );
      expect(
        dlController.downloadedMedia.where((m) => m.mediaType == 'Manga'),
        hasLength(1),
      );
    });

    test('matches >80-char long manga titles after cache clear and resync', () async {
      const longTitle =
          'A Very Long Light Novel Adapted Manga Title That Easily Exceeds The Eighty Character Path Segment Limit On Disk';
      expect(longTitle.length, greaterThan(80));

      final tmpPage = File(p.join(tempRoot.path, 'long_p1.jpg'));
      await tmpPage.writeAsBytes(_validJpegBytes);
      final chapter = Chapter(
        number: 1.0,
        title: '第1話',
        link: '/long-title/ch-1',
      );

      await dlController.saveExternalDownloadedChapter(
        mangaTitle: longTitle,
        chapter: chapter,
        sourceImagePaths: [tmpPage.path],
        mediaId: 'long-media-1',
        scheduleResync: false,
      );

      // Clear in-memory cache and simulate fresh app startup resync.
      dlController.mangaMetaCache.clear();
      await dlController.resyncDownloads();

      expect(dlController.downloadedMedia, hasLength(1));
      expect(dlController.downloadedMedia.single.title, longTitle);
      expect(
        dlController.getChapterState(
          'SomeExtension',
          longTitle,
          1.0,
          chapterLink: chapter.link,
          chapterTitle: chapter.title,
          mediaId: 'long-media-1',
        ).status,
        DownloadItemStatus.downloaded,
      );
    });

    test('does not promote unfinished/failed active task chapter folders as downloaded', () async {
      final mediaDir =
          await Directory(p.join(downloadsDir.path, 'Manga', 'Partial Series'))
              .create(recursive: true);
      final partialChDir =
          await Directory(p.join(mediaDir.path, '第5話')).create();
      await File(p.join(partialChDir.path, 'page_001.jpg'))
          .writeAsBytes(_validJpegBytes);

      dlController.activeMangaTasks.add(
        ActiveMangaDownloadTask(
          taskId: 'failed_ch5',
          mediaTitle: 'Partial Series',
          extensionName: 'AnymeX',
          chapter: Chapter(number: 5.0, title: '第5話', link: '/partial/5'),
          status: MangaDownloadStatus.failed,
          chapterDirPath: partialChDir.path,
          media: OfflineMedia(name: 'Partial Series'),
        ),
      );

      await dlController.resyncDownloads();

      expect(
        dlController.isChapterDownloaded(
          'AnymeX',
          'Partial Series',
          5.0,
          chapterLink: '/partial/5',
          chapterTitle: '第5話',
        ),
        isFalse,
      );
      expect(dlController.downloadedMedia, isEmpty);
    });
    test(
      'falls back to remote download when existing chapter localPath directory is empty',
      () async {
        final emptyDir = await Directory(p.join(tempRoot.path, 'empty_ch'))
            .create(recursive: true);
        var imageFetchCount = 0;
        const baseUrl = 'https://rawlazy.example';
        final chapter = Chapter(
          number: 1.0,
          title: '第1話',
          link: '/empty-fallback/ch1/',
          localPath: emptyDir.path,
          sourceName: 'RawLazy',
        );
        final source = _FakeRemoteSource(
          name: 'RawLazy',
          baseUrl: baseUrl,
          pagesByChapterUrl: {
            '/empty-fallback/ch1/': [PageUrl('$baseUrl/p1.jpg')],
          },
        );
        final stubNative = _StubKoharuNativeBridge();
        final bridge = KoharuBridgeService(native: stubNative);

        final res = await bridge.sendChaptersToKoharu(
          mangaTitle: 'Empty Dir Fallback',
          chapters: [chapter],
          projectName: 'Empty Dir Fallback',
          settings: KoharuSettings(projectsDirectory: koharuProjectsDir.path),
          skipDuplicates: true,
          remoteSource: source,
          clientFactory: () => _FakeImageHttpClient((_) => imageFetchCount++),
          onChapterDownloaded: ({
            required Chapter chapter,
            required List<String> downloadedPageFiles,
          }) =>
              dlController.saveExternalDownloadedChapter(
            mangaTitle: 'Empty Dir Fallback',
            chapter: chapter,
            sourceImagePaths: downloadedPageFiles,
            extensionName: 'RawLazy',
            scheduleResync: false,
          ),
        );

        expect(res.addedPages, 1);
        expect(imageFetchCount, 1);
        expect(
          dlController.getChapterState(
            'RawLazy',
            'Empty Dir Fallback',
            1.0,
            chapterLink: chapter.link,
            chapterTitle: chapter.title,
          ).status,
          DownloadItemStatus.downloaded,
        );
      },
    );
  });

  group('DownloadScreen Downloaded Media visibility and live updates', () {
    testWidgets(
      'auto-selects Manga tab when only Manga is downloaded and updates chapter count live',
      (tester) async {
        await tester.runAsync(() async {
          final p1 = File(p.join(tempRoot.path, 'ui_p1.jpg'));
          await p1.writeAsBytes(_validJpegBytes);

          await dlController.saveExternalDownloadedChapter(
            mangaTitle: 'おままごとはそのまま',
            chapter: Chapter(number: 1.0, title: '第1話', link: '/ch1'),
            sourceImagePaths: [p1.path],
            scheduleResync: false,
          );
        });

        await tester.binding.setSurfaceSize(const Size(1000, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(_wrapApp(const DownloadScreen()));
        await tester.pumpAndSettle();

        // Visible immediately on Downloaded Media without manually tapping Manga!
        expect(find.text('おままごとはそのまま'), findsOneWidget);
        expect(find.text('1 ch'), findsOneWidget);

        // Save a second chapter and verify live reactive count update.
        await tester.runAsync(() async {
          final p2 = File(p.join(tempRoot.path, 'ui_p2.jpg'));
          await p2.writeAsBytes(_validJpegBytes);
          await dlController.saveExternalDownloadedChapter(
            mangaTitle: 'おままごとはそのまま',
            chapter: Chapter(number: 2.0, title: '第2話', link: '/ch2'),
            sourceImagePaths: [p2.path],
            scheduleResync: false,
          );
        });
        await tester.pumpAndSettle();

        expect(find.text('2 ch'), findsOneWidget);
      },
    );

    testWidgets(
      'chapter download status and local path update reactively after Koharu Send save',
      (tester) async {
        const mangaTitle = 'おままごとはそのまま';
        const mediaId = '/manga-lazy/omamagoto/';
        final chapter = Chapter(
          number: 1.0,
          title: '第1話',
          link: '/omamagoto-ch1/',
          sourceName: 'RawLazy',
        );

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: Obx(() {
                final state = dlController.getChapterState(
                  'RawLazy',
                  mangaTitle,
                  chapter.number,
                  chapterLink: chapter.link,
                  chapterTitle: chapter.title,
                  mediaId: mediaId,
                );
                final localPath = resolveChapterLocalPathSync(
                  chapter: chapter,
                  extName: 'RawLazy',
                  mediaTitle: mangaTitle,
                  mediaId: mediaId,
                  downloadController: dlController,
                );
                return Row(
                  children: [
                    if (localPath != null) const Icon(Icons.folder_open_rounded),
                    Icon(
                      state.status == DownloadItemStatus.downloaded
                          ? Icons.check_rounded
                          : Icons.download_rounded,
                    ),
                  ],
                );
              }),
            ),
          ),
        );

        expect(find.byIcon(Icons.download_rounded), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsNothing);
        expect(find.byIcon(Icons.folder_open_rounded), findsNothing);

        await tester.runAsync(() async {
          final pageFile = File(p.join(tempRoot.path, 'live_p1.jpg'));
          await pageFile.writeAsBytes(_validJpegBytes);
          await dlController.saveExternalDownloadedChapter(
            mangaTitle: mangaTitle,
            chapter: chapter,
            sourceImagePaths: [pageFile.path],
            extensionName: 'RawLazy',
            mediaId: mediaId,
            scheduleResync: false,
          );
        });
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.download_rounded), findsNothing);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.byIcon(Icons.folder_open_rounded), findsOneWidget);
      },
    );
  });
}
