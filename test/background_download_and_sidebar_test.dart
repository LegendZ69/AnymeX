import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/downloads/widgets/downloads_sidebar.dart';
import 'package:anymex/screens/koharu/koharu_actions.dart';
import 'package:anymex/services/koharu/koharu_bridge_service.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/widgets/common/navbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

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
  void onInit() {
    // Skip disk watchers & filesystem scans in unit/widget tests.
  }

  @override
  // ignore: must_call_super
  void onClose() {
    for (final task in transfers) {
      if (task.isActive) {
        task.cancelToken.cancel();
      }
    }
  }
}

void main() {
  setUp(() {
    Get.testMode = true;
    Get.reset();
    Get.put<Settings>(_TestSettings());
  });

  tearDown(() {
    Get.reset();
  });

  group('KoharuTransferCancellationToken', () {
    test('notifies registered and late listeners once and throws on check', () {
      final token = KoharuTransferCancellationToken();
      expect(token.isCancelled, isFalse);
      expect(() => token.throwIfCancelled(), returnsNormally);

      var earlyCalls = 0;
      token.addListener(() => earlyCalls++);
      token.cancel();
      token.cancel();

      expect(token.isCancelled, isTrue);
      expect(earlyCalls, 1);
      expect(
        () => token.throwIfCancelled(),
        throwsA(isA<KoharuTransferCancelledException>()),
      );

      var lateCalls = 0;
      token.addListener(() => lateCalls++);
      expect(lateCalls, 1);
    });
  });

  group('Settings.seedDownloadsTabIfNeeded', () {
    test('inserts Downloads before Extensions on desktop once', () {
      final seeded = Settings.seedDownloadsTabIfNeeded(
        ['Home', 'Discover', 'Library', 'History', 'Stats', 'Extensions'],
        isDesktop: true,
        alreadySeeded: false,
      );
      expect(
        seeded,
        ['Home', 'Discover', 'Library', 'History', 'Stats', 'Downloads', 'Extensions'],
      );
    });

    test('appends Downloads when Extensions is absent on desktop', () {
      final seeded = Settings.seedDownloadsTabIfNeeded(
        ['Home', 'Library', 'Stats'],
        isDesktop: true,
        alreadySeeded: false,
      );
      expect(seeded, ['Home', 'Library', 'Stats', 'Downloads']);
    });

    test('respects explicit hide once already seeded', () {
      final unchanged = Settings.seedDownloadsTabIfNeeded(
        ['Home', 'Library', 'Extensions'],
        isDesktop: true,
        alreadySeeded: true,
      );
      expect(unchanged, ['Home', 'Library', 'Extensions']);
    });

    test('does not seed on mobile or duplicate existing Downloads tab', () {
      final mobile = Settings.seedDownloadsTabIfNeeded(
        ['Home', 'Discover', 'Library'],
        isDesktop: false,
        alreadySeeded: false,
      );
      expect(mobile, ['Home', 'Discover', 'Library']);

      final existing = Settings.seedDownloadsTabIfNeeded(
        ['Home', 'Downloads', 'Extensions'],
        isDesktop: true,
        alreadySeeded: false,
      );
      expect(existing, ['Home', 'Downloads', 'Extensions']);
    });
  });

  group('KoharuBridgeService cancellation', () {
    test('aborts immediately when cancelToken is already cancelled', () async {
      final tempDir = await Directory.systemTemp.createTemp('koharu_cancel_test_');
      try {
        final token = KoharuTransferCancellationToken()..cancel();
        const bridge = KoharuBridgeService();
        await expectLater(
          () => bridge.sendChaptersToKoharu(
            mangaTitle: 'Legion',
            chapters: [Chapter(number: 1, title: 'Chapter 1')],
            projectName: 'Legion - Ch 1',
            settings: KoharuSettings(projectsDirectory: tempDir.path),
            skipDuplicates: true,
            cancelToken: token,
          ),
          throwsA(isA<KoharuTransferCancelledException>()),
        );
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('DownloadsSidebarController', () {
    test('toggles open state and aggregates active Koharu transfers', () {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      final sidebar = Get.put(DownloadsSidebarController());

      expect(sidebar.isOpen.value, isFalse);
      expect(sidebar.activeDownloadCount, 0);
      expect(sidebar.hasAnyItems, isFalse);

      sidebar.toggle();
      expect(sidebar.isOpen.value, isTrue);
      sidebar.close();
      expect(sidebar.isOpen.value, isFalse);
      sidebar.open();
      expect(sidebar.isOpen.value, isTrue);

      final task = KoharuTransferTask(
        id: 't1',
        kind: KoharuTransferKind.sendToKoharu,
        mangaTitle: 'Legion (TSUJI Yamori)',
        mediaId: 'legion_1',
        projectName: 'Legion - Ch 1',
        subtitle: 'Chapter 1',
        statusText: 'Downloading page 27/48...',
        progress: 27 / 48,
      );
      koharu.transfers.add(task);

      expect(sidebar.activeDownloadCount, 1);
      expect(sidebar.totalPendingOrActiveCount, 1);
      expect(sidebar.hasAnyItems, isTrue);

      task.status = KoharuTransferStatus.completed;
      koharu.transfers.refresh();
      expect(sidebar.activeDownloadCount, 0);
      expect(sidebar.hasAnyItems, isTrue);
    });
  });

  group('Dismissable Koharu progress dialog', () {
    KoharuTransferTask seedActiveTransfer(KoharuController koharu) {
      final task = KoharuTransferTask(
        id: 'send_1',
        kind: KoharuTransferKind.sendToKoharu,
        mangaTitle: 'Legion (TSUJI Yamori)',
        mediaId: 'legion_1',
        projectName: 'Legion - Ch 1',
        subtitle: 'Chapter 1',
        statusText: 'Downloading page 27/48...',
        completedUnits: 27,
        totalUnits: 48,
        progress: 27 / 48,
      );
      koharu.transfers.add(task);
      return task;
    }

    testWidgets('Background button dismisses dialog while keeping download running',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      Get.put(DownloadsSidebarController());
      final task = seedActiveTransfer(koharu);
      KoharuProgressDialogExit? exitResult;

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  exitResult = await showKoharuTransferProgressDialog(
                    context: context,
                    task: task,
                  );
                },
                child: const Text('Open Progress'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Progress'));
      await tester.pumpAndSettle();

      expect(find.text('Sending to Better Koharu'), findsOneWidget);
      expect(find.text('Downloading page 27/48...'), findsOneWidget);
      expect(find.text('Background'), findsOneWidget);

      await tester.tap(find.text('Background'));
      await tester.pumpAndSettle();

      expect(find.text('Sending to Better Koharu'), findsNothing);
      expect(exitResult, KoharuProgressDialogExit.backgrounded);
      expect(task.isActive, isTrue);
      expect(task.isBackgrounded, isTrue);
      expect(task.cancelToken.isCancelled, isFalse);
    });

    testWidgets('Tapping outside barrier dismisses dialog to background',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      Get.put(DownloadsSidebarController());
      final task = seedActiveTransfer(koharu);
      KoharuProgressDialogExit? exitResult;

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  exitResult = await showKoharuTransferProgressDialog(
                    context: context,
                    task: task,
                  );
                },
                child: const Text('Open Progress'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Progress'));
      await tester.pumpAndSettle();
      expect(find.text('Sending to Better Koharu'), findsOneWidget);

      // Tap the top-left corner outside the AlertDialog barrier.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(find.text('Sending to Better Koharu'), findsNothing);
      expect(exitResult, KoharuProgressDialogExit.backgrounded);
      expect(task.isActive, isTrue);
      expect(task.isBackgrounded, isTrue);
    });

    testWidgets('Downloads button dismisses dialog and opens Downloads sidebar',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      final sidebar = Get.put(DownloadsSidebarController());
      final task = seedActiveTransfer(koharu);
      KoharuProgressDialogExit? exitResult;

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  exitResult = await showKoharuTransferProgressDialog(
                    context: context,
                    task: task,
                  );
                },
                child: const Text('Open Progress'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Progress'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();

      expect(exitResult, KoharuProgressDialogExit.openSidebar);
      expect(sidebar.isOpen.value, isTrue);
      expect(task.isActive, isTrue);
      expect(task.isBackgrounded, isTrue);
    });

    testWidgets('Cancel button cancels the active transfer and closes dialog',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      Get.put(DownloadsSidebarController());
      final task = seedActiveTransfer(koharu);
      KoharuProgressDialogExit? exitResult;

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  exitResult = await showKoharuTransferProgressDialog(
                    context: context,
                    task: task,
                  );
                },
                child: const Text('Open Progress'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Progress'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(exitResult, KoharuProgressDialogExit.cancelled);
      expect(task.cancelToken.isCancelled, isTrue);
    });

    testWidgets('Auto-closes cleanly when transfer finishes while open',
        (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      Get.put(DownloadsSidebarController());
      final task = seedActiveTransfer(koharu);
      KoharuProgressDialogExit? exitResult;

      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  exitResult = await showKoharuTransferProgressDialog(
                    context: context,
                    task: task,
                  );
                },
                child: const Text('Open Progress'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Progress'));
      await tester.pumpAndSettle();
      expect(find.text('Sending to Better Koharu'), findsOneWidget);

      task.status = KoharuTransferStatus.completed;
      task.progress = 1.0;
      koharu.transfers.refresh();
      await tester.pumpAndSettle();

      expect(find.text('Sending to Better Koharu'), findsNothing);
      expect(exitResult, KoharuProgressDialogExit.finished);
    });
  });

  group('DownloadsSidebarOverlay', () {
    testWidgets(
        'renders safely inside MaterialApp.builder (above Navigator/Overlay), '
        'displays live Koharu transfers, and closes cleanly', (tester) async {
      final koharu = Get.put<KoharuController>(_TestKoharuController());
      final sidebar = Get.put(DownloadsSidebarController());

      var openedFullDownloads = false;
      final task = KoharuTransferTask(
        id: 'sidebar_send_1',
        kind: KoharuTransferKind.sendToKoharu,
        mangaTitle: 'Legion (TSUJI Yamori)',
        mediaId: 'legion_1',
        projectName: 'Legion - Ch 1',
        subtitle: 'Chapter 1',
        statusText: 'Downloading page 27/48...',
        progress: 27 / 48,
      );
      koharu.transfers.add(task);

      await tester.pumpWidget(
        GetMaterialApp(
          builder: (context, child) => Stack(
            children: [
              if (child != null) child,
              Positioned.fill(
                child: DownloadsSidebarOverlay(
                  onOpenFullDownloads: () => openedFullDownloads = true,
                ),
              ),
            ],
          ),
          home: const Scaffold(
            body: Center(child: Text('Main Screen')),
          ),
        ),
      );

      // Closed initially
      expect(find.text('Main Screen'), findsOneWidget);
      expect(find.text('Legion - Ch 1'), findsNothing);

      // Open sidebar
      sidebar.open();
      await tester.pumpAndSettle();

      expect(find.text('Better Koharu'), findsOneWidget);
      expect(find.text('Legion - Ch 1'), findsOneWidget);
      expect(find.text('Downloading page 27/48...'), findsOneWidget);
      expect(find.text('Open Downloads'), findsOneWidget);

      // Tap Open Downloads footer button
      await tester.tap(find.text('Open Downloads'));
      await tester.pumpAndSettle();

      expect(openedFullDownloads, isTrue);
      expect(sidebar.isOpen.value, isFalse);

      // Re-open and close via close button
      sidebar.open();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('downloads_sidebar_close_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('downloads_sidebar_close_btn')));
      await tester.pumpAndSettle();
      expect(sidebar.isOpen.value, isFalse);
    });
  });

  group('Navigation sidebar Downloads badge', () {
    testWidgets('renders badge on NavItem across navbar styles', (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 120,
              child: ResponsiveNavBar(
                isDesktop: true,
                currentIndex: 0,
                items: [
                  NavItem(
                    selectedIcon: Icons.home,
                    unselectedIcon: Icons.home_outlined,
                    label: 'Home',
                    onTap: (_) {},
                  ),
                  NavItem(
                    selectedIcon: Icons.download,
                    unselectedIcon: Icons.download_outlined,
                    label: 'Downloads',
                    badge: const Text('3', key: Key('nav_dl_badge')),
                    onTap: (_) {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('nav_dl_badge')), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
    });
  });
}
