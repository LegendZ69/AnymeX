import 'dart:io';

import 'package:anymex/controllers/offline/offline_storage_controller.dart';
import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:anymex/controllers/track/track_binding.dart';
import 'package:anymex/controllers/track/track_binding_controller.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/widgets/downloaded_media_view.dart';
import 'package:anymex/screens/downloads/widgets/manga_chapter_download_confirm.dart';
import 'package:anymex/screens/manga/widgets/chapter_list_builder.dart';
import 'package:anymex/services/koharu/koharu_bridge_service.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType, Source;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _TestSettings extends Settings {
  _TestSettings() {
    uiSettings = UISettings().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {
    chapterStyle = 'detailed';
  }
}

class _FakeOfflineStorageController extends OfflineStorageController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  OfflineMedia? getMangaById(String id) => null;

  @override
  OfflineMedia? getNovelById(String id) => null;
}

class _FakeServiceHandler implements ServiceHandler {
  @override
  final RxBool isLoggedIn = false.obs;

  @override
  final Rx<ServicesType> serviceType = ServicesType.extensions.obs;

  @override
  bool get initialized => true;

  @override
  bool get isClosed => false;

  @override
  void onInit() {}

  @override
  void onReady() {}

  @override
  void onClose() {}

  @override
  InternalFinalCallback<void> get onStart =>
      InternalFinalCallback<void>(callback: () {});

  @override
  InternalFinalCallback<void> get onDelete =>
      InternalFinalCallback<void>(callback: () {});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSourceController extends SourceController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _TestTrackBindingController extends TrackBindingController {
  @override
  List<TrackBinding> getBindingsFor(String mediaId) => const [];

  @override
  List<Tracker> loggedInTrackers() => const [];
}

class _EnqueuedBatchCall {
  final List<Chapter> chapters;
  final Source source;
  final OfflineMedia media;
  final bool isFromMetadataPage;

  const _EnqueuedBatchCall({
    required this.chapters,
    required this.source,
    required this.media,
    required this.isFromMetadataPage,
  });
}

class _FakeDownloadController extends DownloadController {
  final List<_EnqueuedBatchCall> enqueuedBatches = [];
  final List<String> cancelledTaskIds = [];
  final Map<String, DownloadItemState> stateByChapterLink = {};
  final List<DownloadedChapterMeta> fakeDownloadedChapters = [];

  @override
  // ignore: must_call_super
  void onInit() {
    isInitialized.value = true;
  }

  @override
  Future<DownloadedMangaMeta?> ensureMangaMetaLoaded(
    String ext,
    String title, {
    String? mediaId,
  }) async =>
      null;

  @override
  Future<DownloadedMangaMeta?> getMangaMeta(String ext, String title) async {
    return DownloadedMangaMeta(chapters: fakeDownloadedChapters);
  }

  @override
  DownloadItemState getChapterState(
    String ext,
    String title,
    double? chNum, {
    String? chapterLink,
    String? chapterTitle,
    String? mediaId,
  }) {
    // Subscribe enclosing Obx to DownloadController's observables.
    activeMangaTasks.length;
    if (chapterLink != null && stateByChapterLink.containsKey(chapterLink)) {
      return stateByChapterLink[chapterLink]!;
    }
    return const DownloadItemState(status: DownloadItemStatus.notDownloaded);
  }

  @override
  Future<void> enqueueMangaDownloadBatch({
    required List<Chapter> chapters,
    required Source source,
    required OfflineMedia media,
    bool isFromMetadataPage = true,
  }) async {
    enqueuedBatches.add(
      _EnqueuedBatchCall(
        chapters: List<Chapter>.from(chapters),
        source: source,
        media: media,
        isFromMetadataPage: isFromMetadataPage,
      ),
    );
  }

  @override
  Future<void> cancelMangaDownload(String taskId) async {
    cancelledTaskIds.add(taskId);
  }
}

class _RecordingKoharuBridge extends KoharuBridgeService {
  final List<String?> launchedProjectPaths = [];

  @override
  Future<bool> launchKoharu(
    KoharuSettings settings, {
    String? projectPath,
  }) async {
    launchedProjectPaths.add(projectPath);
    return true;
  }
}

class _StartedKoharuSendCall {
  final String mangaTitle;
  final String mediaId;
  final List<Chapter> chapters;
  final String projectName;
  final bool appendIfExists;
  final bool startInBackground;

  const _StartedKoharuSendCall({
    required this.mangaTitle,
    required this.mediaId,
    required this.chapters,
    required this.projectName,
    required this.appendIfExists,
    required this.startInBackground,
  });
}

class _FakeKoharuController extends KoharuController {
  _FakeKoharuController({required this.recordingBridge});

  final _RecordingKoharuBridge recordingBridge;
  final List<_StartedKoharuSendCall> sendCalls = [];
  final List<KoharuProjectInfo> openedInNativeReader = [];

  @override
  KoharuBridgeService get bridge => recordingBridge;

  @override
  // ignore: must_call_super
  void onInit() {
    settings.value = const KoharuSettings(enabled: true);
  }

  @override
  // ignore: must_call_super
  void onClose() {}

  @override
  Future<void> openProjectInNativeReader(
    KoharuProjectInfo project, {
    int? page0Based,
  }) async {
    openedInNativeReader.add(project);
  }

  @override
  KoharuTransferTask startSendChaptersTransfer({
    required String mangaTitle,
    required String mediaId,
    required List<Chapter> chapters,
    required String projectName,
    bool appendIfExists = true,
    bool? skipDuplicates,
    bool? openKoharuAfter,
    Source? remoteSource,
    String? poster,
    OfflineMedia? media,
    bool startInBackground = false,
  }) {
    sendCalls.add(
      _StartedKoharuSendCall(
        mangaTitle: mangaTitle,
        mediaId: mediaId,
        chapters: List<Chapter>.from(chapters),
        projectName: projectName,
        appendIfExists: appendIfExists,
        startInBackground: startInBackground,
      ),
    );
    final task = KoharuTransferTask(
      id: 'fake_send_${sendCalls.length}',
      kind: KoharuTransferKind.sendToKoharu,
      mangaTitle: mangaTitle,
      mediaId: mediaId,
      projectName: projectName,
      chapterCount: chapters.length,
      chapterKeys: chapters
          .map((c) => koharuChapterKey(mangaTitle, c))
          .toSet()
          .toList(growable: false),
      status: KoharuTransferStatus.running,
      statusText: 'Downloading page 1/10...',
      progress: 0.1,
      isBackgrounded: startInBackground,
    );
    transfers.insert(0, task);
    return task;
  }
}

Widget _wrapSliver(Widget sliver) {
  return GetMaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(
      body: CustomScrollView(
        slivers: [sliver],
      ),
    ),
  );
}

KoharuProjectInfo _makeProject({
  required String name,
  required String path,
  int pageCount = 20,
  int translatedPageCount = 0,
}) {
  return KoharuProjectInfo(
    documentId: name,
    name: name,
    path: path,
    revision: 1,
    pageOrderEpoch: 1,
    pageCount: pageCount,
    detectedPageCount: translatedPageCount,
    ocrPageCount: translatedPageCount,
    inpaintedPageCount: translatedPageCount,
    translatedPageCount: translatedPageCount,
    totalTextBlocks: 40,
    translatedTextBlocks: translatedPageCount > 0 ? 40 : 0,
    lastModifiedMs: 1700000000000,
    isOpenInKoharu: false,
  );
}

void main() {
  late Directory tempRoot;
  late _FakeDownloadController fakeDownloads;
  late _FakeSourceController fakeSources;
  late _FakeKoharuController fakeKoharu;
  late _RecordingKoharuBridge recordingBridge;

  final testSource = Source(
    id: 'piccoma_ja',
    name: 'Piccoma',
    lang: 'ja',
  );
  final testMedia = Media(
    id: 'manga_123',
    title: 'それでも僕たち友達だよね？ (分冊版)',
    mediaType: ItemType.manga,
    serviceType: ServicesType.extensions,
  );

  setUp(() {
    Get.testMode = true;
    Get.reset();
    tempRoot = Directory.systemTemp.createTempSync('anymex_quick_actions_');
    KvHelper.setMemoryOnlyForTesting(true);
    KvHelper.seedCacheForTesting({
      UISettingsKeys.dialogBlurEnabled.name: false,
      UISettingsKeys.dialogBlurAmount.name: 0.0,
      DownloadKeys.downloadPath.name: tempRoot.path,
    });
    Get.put<ThemeController>(ThemeController());
    Get.put<Settings>(_TestSettings());
    Get.put<TrackBindingController>(_TestTrackBindingController());
    Get.put<OfflineStorageController>(_FakeOfflineStorageController());
    Get.put<ServiceHandler>(_FakeServiceHandler());
    fakeSources = Get.put<SourceController>(_FakeSourceController())
        as _FakeSourceController;
    fakeSources.activeMangaSource.value = testSource;
    fakeDownloads = Get.put<DownloadController>(_FakeDownloadController())
        as _FakeDownloadController;
    recordingBridge = _RecordingKoharuBridge();
    fakeKoharu = Get.put<KoharuController>(
      _FakeKoharuController(recordingBridge: recordingBridge),
    ) as _FakeKoharuController;
  });

  tearDown(() async {
    Get.reset();
    KvHelper.setMemoryOnlyForTesting(false);
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('ChapterListBuilder buttons beside Read do not open popups', () {
    testWidgets('Download button starts chapter download immediately without sheet',
        (tester) async {
      final ch = Chapter(number: 8, title: '第8話 (2)', link: '/ch/8-2');

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Read'), findsOneWidget);
      final dlIcon = find.byIcon(Icons.download_rounded);
      expect(dlIcon, findsOneWidget);

      await tester.tap(dlIcon);
      await tester.pumpAndSettle();

      expect(find.byType(MangaChapterDownloadConfirm), findsNothing);
      expect(find.text('Start Manga Download'), findsNothing);
      expect(fakeDownloads.enqueuedBatches, hasLength(1));
      expect(fakeDownloads.enqueuedBatches.single.chapters, hasLength(1));
      expect(fakeDownloads.enqueuedBatches.single.chapters.single.link, '/ch/8-2');
      expect(fakeDownloads.enqueuedBatches.single.isFromMetadataPage, isTrue);
    });

    testWidgets('Retry button on failed chapter downloads immediately without sheet',
        (tester) async {
      final ch = Chapter(number: 8, title: '第8話 (3)', link: '/ch/8-3');
      fakeDownloads.stateByChapterLink['/ch/8-3'] = const DownloadItemState(
        status: DownloadItemStatus.failed,
        errorMessage: 'Network error',
      );

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.pumpAndSettle();

      expect(find.byType(MangaChapterDownloadConfirm), findsNothing);
      expect(find.text('Start Manga Download'), findsNothing);
      expect(fakeDownloads.enqueuedBatches, hasLength(1));
      expect(fakeDownloads.enqueuedBatches.single.chapters.single.link, '/ch/8-3');
    });

    testWidgets('Queued download button cancels queued task without popup',
        (tester) async {
      final ch = Chapter(number: 9, title: '第9話 (1)', link: '/ch/9-1');
      fakeDownloads.stateByChapterLink['/ch/9-1'] = const DownloadItemState(
        status: DownloadItemStatus.queued,
        taskId: 'task_q_1',
      );

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      // Allow entrance animation to settle without waiting on the indeterminate spinner.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      await tester.tap(find.byIcon(Icons.access_time_rounded));
      await tester.pump();

      expect(fakeDownloads.cancelledTaskIds, ['task_q_1']);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets(
        'Translate button sends unmatched chapter directly in background with no dialog and supports inline cancel',
        (tester) async {
      final ch = Chapter(number: 8, title: '第8話 (2)', link: '/ch/8-2');

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final translateIcon = find.byIcon(Icons.translate_rounded);
      expect(translateIcon, findsOneWidget);

      await tester.tap(translateIcon);
      await tester.pump();

      // Neither the Send confirmation dialog nor the Progress dialog opens.
      expect(find.text('Send to Better Koharu'), findsNothing);
      expect(find.text('Sending to Better Koharu'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);

      expect(fakeKoharu.sendCalls, hasLength(1));
      expect(fakeKoharu.sendCalls.single.startInBackground, isTrue);
      expect(
        fakeKoharu.sendCalls.single.projectName,
        'それでも僕たち友達だよね？ (分冊版) - 第8話 (2)',
      );
      expect(fakeKoharu.sendCalls.single.appendIfExists, isFalse);

      // Button switches to inline progress ring + cancel button.
      final cancelIcon = find.byIcon(Icons.close_rounded);
      expect(cancelIcon, findsOneWidget);

      await tester.tap(cancelIcon);
      await tester.pump(const Duration(seconds: 3));

      expect(fakeKoharu.transfers.single.cancelToken.isCancelled, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets(
        'Sending a second chapter of a long-title manga does not collide with chapter 1 project',
        (tester) async {
      final longMedia = Media(
        id: 'manga_long',
        title: 'The Apothecary Diaries Special Edition',
        mediaType: ItemType.manga,
        serviceType: ServicesType.extensions,
      );
      final ch1 = Chapter(number: 1, title: 'Chapter 1', link: '/long/1');
      final ch2 = Chapter(number: 2, title: 'Chapter 2', link: '/long/2');
      fakeKoharu.projects.add(
        _makeProject(
          name: 'The Apothecary Diaries Special Edition - Chapter 1',
          path: '/tmp/ch1.khr',
        ),
      );

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch1, ch2],
            anilistData: longMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap the second chapter's translate icon.
      final translateIcons = find.byIcon(Icons.translate_rounded);
      expect(translateIcons, findsNWidgets(2));
      await tester.tap(translateIcons.at(1));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(fakeKoharu.sendCalls, hasLength(1));
      expect(
        fakeKoharu.sendCalls.single.projectName,
        'The Apothecary Diaries Special Edition - Chapter 2',
      );
      expect(fakeKoharu.sendCalls.single.appendIfExists, isFalse);
    });

    testWidgets(
        'Translate button on matched untranslated chapter launches Koharu directly without bottom sheet',
        (tester) async {
      final ch = Chapter(number: 8, title: '第8話 (1)', link: '/ch/8-1');
      fakeKoharu.projects.add(
        _makeProject(
          name: 'それでも僕たち友達だよね？ (分冊版) - 第8話 (1)',
          path: '/tmp/ch8-1.khr',
          translatedPageCount: 0,
        ),
      );

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.translate_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Read Koharu Translation'), findsNothing);
      expect(find.text('Open in Better Koharu'), findsNothing);
      expect(recordingBridge.launchedProjectPaths, ['/tmp/ch8-1.khr']);
      expect(fakeKoharu.openedInNativeReader, isEmpty);
    });

    testWidgets(
        'Translate button on matched translated chapter opens native reader directly without bottom sheet',
        (tester) async {
      final ch = Chapter(number: 8, title: '第8話 (1)', link: '/ch/8-1');
      final proj = _makeProject(
        name: 'それでも僕たち友達だよね？ (分冊版) - 第8話 (1)',
        path: '/tmp/ch8-1-tl.khr',
        translatedPageCount: 15,
      );
      fakeKoharu.projects.add(proj);

      await tester.pumpWidget(
        _wrapSliver(
          ChapterListBuilder(
            chapterList: [ch],
            anilistData: testMedia,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.translate_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Read Koharu Translation'), findsNothing);
      expect(fakeKoharu.openedInNativeReader, hasLength(1));
      expect(fakeKoharu.openedInNativeReader.single.path, '/tmp/ch8-1-tl.khr');
      expect(recordingBridge.launchedProjectPaths, isEmpty);
    });
  });

  group('DownloadedMediaView chapter translate button does not open popups', () {
    testWidgets('Clicking translate icon starts background send with no popup',
        (tester) async {
      final chDir = Directory('${tempRoot.path}/ch1')..createSync();
      fakeDownloads.fakeDownloadedChapters.add(
        DownloadedChapterMeta(
          chapter: Chapter(number: 1, title: 'Chapter 1', link: '/dl/1'),
          imageDir: chDir.path,
          pageCount: 12,
          downloadedAt: 1700000000000,
        ),
      );
      const summary = DownloadedMediaSummary(
        extensionName: 'AnymeX',
        folderName: 'manga_123',
        title: 'Test Downloaded Manga',
        mediaType: 'Manga',
      );

      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const GetMaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: Locale('en'),
          home: DownloadedMediaView(summary: summary),
        ),
      );
      await tester.pumpAndSettle();

      final translateButton = find.byTooltip('Send Chapter to Better Koharu');
      expect(translateButton, findsOneWidget);
      await tester.ensureVisible(translateButton);
      await tester.pumpAndSettle();

      await tester.tap(translateButton);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text('Send to Better Koharu'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(fakeKoharu.sendCalls, hasLength(1));
      expect(fakeKoharu.sendCalls.single.startInBackground, isTrue);
      expect(
        fakeKoharu.sendCalls.single.projectName,
        'Test Downloaded Manga - Chapter 1',
      );
    });
  });
}
