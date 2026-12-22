import 'dart:io';

import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/theme.dart';
import 'package:anymex/controllers/track/track_binding.dart';
import 'package:anymex/controllers/track/track_binding_controller.dart';
import 'package:anymex/database/data_keys/keys.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/l10n/app_localizations.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/download_screen.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/widgets/downloaded_media_view.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

class _TestSettings extends Settings {
  _TestSettings() {
    uiSettings = UISettings().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {}
}

class _TestKoharuController extends KoharuController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

class _TestTrackBindingController extends TrackBindingController {
  @override
  List<TrackBinding> getBindingsFor(String mediaId) => const [];
}

class _DeleteCall {
  final String ext;
  final String title;
  final String mediaType;
  final String? displayTitle;

  const _DeleteCall({
    required this.ext,
    required this.title,
    required this.mediaType,
    required this.displayTitle,
  });
}

class _FakeDownloadController extends DownloadController {
  final List<_DeleteCall> deleteCalls = [];
  bool shouldThrowOnDelete = false;
  int mangaChapterCount = 1;
  int animeEpisodeCount = 2;

  @override
  // ignore: must_call_super
  void onInit() {
    isInitialized.value = true;
  }

  @override
  Future<DownloadedMangaMeta?> getMangaMeta(String ext, String title) async {
    return DownloadedMangaMeta(
      chapters: List.generate(
        mangaChapterCount,
        (i) => DownloadedChapterMeta(
          chapter: Chapter(title: 'Chapter ${i + 1}', number: (i + 1).toDouble()),
          imageDir: '',
          pageCount: 10,
          downloadedAt: 0,
        ),
      ),
    );
  }

  @override
  Future<DownloadedMediaMeta?> getMediaMeta(String ext, String title) async {
    return DownloadedMediaMeta(
      episodes: List.generate(
        animeEpisodeCount,
        (i) => DownloadedEpisodeMeta(
          episode: Episode(number: '${i + 1}', title: 'Episode ${i + 1}'),
          fileName: 'ep${i + 1}.mp4',
          filePath: '',
          downloadedAt: 0,
        ),
      ),
    );
  }

  @override
  Future<void> deleteMedia(
    String ext,
    String title, {
    String mediaType = 'Anime',
    String? displayTitle,
  }) async {
    deleteCalls.add(
      _DeleteCall(
        ext: ext,
        title: title,
        mediaType: mediaType,
        displayTitle: displayTitle,
      ),
    );
    if (shouldThrowOnDelete) {
      throw const FileSystemException('Simulated delete error');
    }
    downloadedMedia.removeWhere(
      (m) =>
          m.extensionName == ext &&
          m.folderName == title &&
          m.mediaType == mediaType,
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

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int maxAttempts = 25,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    if (finder.evaluate().isNotEmpty) {
      await tester.pumpAndSettle();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  late _FakeDownloadController fakeDownloads;
  late Directory tempRoot;

  setUp(() {
    Get.testMode = true;
    Get.reset();
    tempRoot = Directory.systemTemp.createTempSync('anymex_dl_delete_test_');
    KvHelper.setMemoryOnlyForTesting(true);
    KvHelper.seedCacheForTesting({
      UISettingsKeys.dialogBlurEnabled.name: false,
      UISettingsKeys.dialogBlurAmount.name: 0.0,
      DownloadKeys.downloadPath.name: tempRoot.path,
    });
    Get.put<ThemeController>(ThemeController());
    Get.put<Settings>(_TestSettings());
    Get.put<TrackBindingController>(_TestTrackBindingController());
    fakeDownloads = Get.put<DownloadController>(_FakeDownloadController())
        as _FakeDownloadController;
  });

  tearDown(() {
    KvHelper.setMemoryOnlyForTesting(false);
    Get.reset();
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  group('showSeriesKoharuAndFinderSheet', () {
    testWidgets('shows Delete Download and invokes callback on tap',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      koharu.settings.value = koharu.settings.value.copyWith(enabled: true);

      var deleteTapped = false;
      final media = Media(
        id: 'test-manga',
        title: 'Test Manga',
        mediaType: ItemType.manga,
        serviceType: ServicesType.anilist,
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showSeriesKoharuAndFinderSheet(
                  context: context,
                  media: media,
                  chapters: [Chapter(title: 'Ch 1', number: 1)],
                  onDeleteDownload: () => deleteTapped = true,
                ),
                child: const Text('Open Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sheet'));
      await _pumpUntilFound(tester, find.text('Delete Download'));

      expect(find.text('Delete Download'), findsOneWidget);
      expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);

      await tester.tap(find.text('Delete Download'));
      await tester.pumpAndSettle();

      expect(deleteTapped, isTrue);
      expect(find.text('Delete Download'), findsNothing);
    });

    testWidgets('omits Delete Download when onDeleteDownload is null',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      koharu.settings.value = koharu.settings.value.copyWith(enabled: true);

      final media = Media(
        id: 'test-manga',
        title: 'Test Manga',
        mediaType: ItemType.manga,
        serviceType: ServicesType.anilist,
      );

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showSeriesKoharuAndFinderSheet(
                  context: context,
                  media: media,
                  chapters: [Chapter(title: 'Ch 1', number: 1)],
                ),
                child: const Text('Open Sheet'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sheet'));
      await _pumpUntilFound(tester, find.text('Link Existing Koharu Project'));

      expect(find.text('Link Existing Koharu Project'), findsOneWidget);
      expect(find.text('Delete Download'), findsNothing);
    });
  });

  group('confirmDeleteDownloadedMedia', () {
    testWidgets('confirms and calls deleteMedia on confirm', (tester) async {
      const summary = DownloadedMediaSummary(
        title: 'ヘル・ベジタブル/2026年4月期ブロンズルーキー賞',
        extensionName: 'AnymeX',
        folderName: 'ヘル・ベジタブル_2026年4月期ブロンズルーキー賞',
        mediaType: 'Manga',
      );
      fakeDownloads.downloadedMedia.assignAll([summary]);
      fakeDownloads.mangaChapterCount = 3;

      var onDeletedCalled = false;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => confirmDeleteDownloadedMedia(
                  context,
                  summary,
                  onDeleted: () => onDeletedCalled = true,
                ),
                child: const Text('Trigger Delete'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete all chapters?'), findsOneWidget);
      expect(find.textContaining('3 chapters will be permanently removed.'),
          findsOneWidget);

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, hasLength(1));
      expect(fakeDownloads.deleteCalls.single.ext, 'AnymeX');
      expect(
        fakeDownloads.deleteCalls.single.title,
        'ヘル・ベジタブル_2026年4月期ブロンズルーキー賞',
      );
      expect(fakeDownloads.deleteCalls.single.mediaType, 'Manga');
      expect(
        fakeDownloads.deleteCalls.single.displayTitle,
        'ヘル・ベジタブル/2026年4月期ブロンズルーキー賞',
      );
      expect(onDeletedCalled, isTrue);
      expect(fakeDownloads.downloadedMedia, isEmpty);
    });

    testWidgets('does not delete when cancelled', (tester) async {
      const summary = DownloadedMediaSummary(
        title: 'Sample Anime',
        extensionName: 'AnymeX',
        folderName: 'Sample Anime',
        mediaType: 'Anime',
      );
      fakeDownloads.downloadedMedia.assignAll([summary]);

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => confirmDeleteDownloadedMedia(context, summary),
                child: const Text('Trigger Delete'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger Delete'));
      await tester.pumpAndSettle();

      expect(find.text('Delete all episodes?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, isEmpty);
      expect(fakeDownloads.downloadedMedia, hasLength(1));
    });

    testWidgets('dismisses loading dialog on delete error without calling onDeleted',
        (tester) async {
      const summary = DownloadedMediaSummary(
        title: 'Broken Manga',
        extensionName: 'AnymeX',
        folderName: 'Broken Manga',
        mediaType: 'Manga',
      );
      fakeDownloads.shouldThrowOnDelete = true;
      var onDeletedCalled = false;

      await tester.pumpWidget(
        _wrapApp(
          Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => confirmDeleteDownloadedMedia(
                  context,
                  summary,
                  onDeleted: () => onDeletedCalled = true,
                ),
                child: const Text('Trigger Delete'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger Delete'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, hasLength(1));
      expect(onDeletedCalled, isFalse);
      expect(find.text('Deleting manga...'), findsNothing);
    });
  });

  group('DownloadScreen downloaded media card menus', () {
    testWidgets('right-click menu includes Delete Download and deletes media',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      koharu.settings.value = koharu.settings.value.copyWith(enabled: true);

      final seriesDir =
          Directory(p.join(tempRoot.path, 'Manga', 'Ank _ a mirroring ape'))
            ..createSync(recursive: true);
      expect(seriesDir.existsSync(), isTrue);

      const summary = DownloadedMediaSummary(
        title: 'Ank : a mirroring ape',
        extensionName: 'AnymeX',
        folderName: 'Ank _ a mirroring ape',
        mediaType: 'Manga',
      );
      fakeDownloads.downloadedMedia.assignAll([summary]);

      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrapApp(const DownloadScreen()));
      await _pumpUntilFound(tester, find.text('Manga'));

      // Switch Downloaded Media filter from Anime to Manga.
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();

      final cardFinder = find.text('Ank : a mirroring ape');
      expect(cardFinder, findsOneWidget);

      // Right-click (secondary tap) on the card.
      final center = tester.getCenter(cardFinder);
      final gesture = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await _pumpUntilFound(tester, find.text('Delete Download'));

      expect(find.text('Show in Finder'), findsOneWidget);
      expect(find.text('Better Koharu...'), findsOneWidget);
      expect(find.text('Delete Download'), findsOneWidget);

      await tester.tap(find.text('Delete Download'));
      await _pumpUntilFound(tester, find.text('Delete all chapters?'));

      expect(find.text('Delete all chapters?'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, hasLength(1));
      expect(fakeDownloads.downloadedMedia, isEmpty);
      expect(find.text('Ank : a mirroring ape'), findsNothing);
    });

    testWidgets('long-press bottom sheet includes Delete Download and deletes media',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      koharu.settings.value = koharu.settings.value.copyWith(enabled: true);

      Directory(
        p.join(tempRoot.path, 'Manga', 'ヘル・ベジタブル_2026年4月期ブロンズルーキー賞'),
      ).createSync(recursive: true);

      const summary = DownloadedMediaSummary(
        title: 'ヘル・ベジタブル/2026年4月期ブロンズルーキー賞',
        extensionName: 'AnymeX',
        folderName: 'ヘル・ベジタブル_2026年4月期ブロンズルーキー賞',
        mediaType: 'Manga',
      );
      fakeDownloads.downloadedMedia.assignAll([summary]);

      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrapApp(const DownloadScreen()));
      await _pumpUntilFound(tester, find.text('Manga'));

      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();

      final cardFinder = find.text('ヘル・ベジタブル/2026年4月期ブロンズルーキー賞');
      expect(cardFinder, findsOneWidget);

      await tester.longPress(cardFinder);
      await _pumpUntilFound(tester, find.text('Delete Download'));

      expect(find.text('Show in Finder'), findsOneWidget);
      expect(find.text('Link Existing Koharu Project'), findsOneWidget);
      expect(find.text('Delete Download'), findsOneWidget);

      await tester.tap(find.text('Delete Download'));
      await _pumpUntilFound(tester, find.text('Delete all chapters?'));

      expect(find.text('Delete all chapters?'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, hasLength(1));
      expect(fakeDownloads.downloadedMedia, isEmpty);
    });

    testWidgets('anime card long-press opens sheet with Delete Download',
        (tester) async {
      Directory(p.join(tempRoot.path, 'Anime', 'Test Anime'))
          .createSync(recursive: true);

      const summary = DownloadedMediaSummary(
        title: 'Test Anime',
        extensionName: 'AnymeX',
        folderName: 'Test Anime',
        mediaType: 'Anime',
      );
      fakeDownloads.downloadedMedia.assignAll([summary]);

      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrapApp(const DownloadScreen()));
      await _pumpUntilFound(tester, find.text('Test Anime'));

      await tester.longPress(find.text('Test Anime'));
      await _pumpUntilFound(tester, find.text('Delete Download'));

      expect(find.text('Show in Finder'), findsOneWidget);
      expect(find.text('Delete Download'), findsOneWidget);
      expect(find.text('Link Existing Koharu Project'), findsNothing);

      await tester.tap(find.text('Delete Download'));
      await _pumpUntilFound(tester, find.text('Delete all episodes?'));

      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();

      expect(fakeDownloads.deleteCalls, hasLength(1));
      expect(fakeDownloads.deleteCalls.single.mediaType, 'Anime');
      expect(fakeDownloads.downloadedMedia, isEmpty);
    });
  });
}
