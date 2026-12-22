import 'dart:async';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/models/custom_card_style.dart';
import 'package:anymex/models/ui/ui_adaptor.dart';
import 'package:anymex/screens/search/search_view.dart';
import 'package:anymex/screens/search/widgets/search_view_kit.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/widgets/common/reusable_carousel.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_staggered_animations/flutter_staggered_animations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _TestSettings extends Settings {
  _TestSettings() {
    uiSettings = UISettings().obs;
    customCardStyleRx = const CardCustomization().obs;
  }

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  bool get enableAnimation => false;

  @override
  int get cardStyle => 0;
}

class _FakeExtension extends Extension {
  @override
  String get id => 'mangayomi';

  @override
  String get name => 'Fake';

  @override
  String get icon => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestExtensionManager extends ExtensionManager {
  final _fake = _FakeExtension();

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  Extension? findById(String id) => _fake;
}

class _TestSourceController extends SourceController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

void main() {
  setUp(() {
    Get.reset();
    Get.put<Settings>(_TestSettings());
    Get.put<ExtensionManager>(_TestExtensionManager());
    Get.put<SourceController>(_TestSourceController());
  });

  tearDown(() {
    Get.reset();
  });

  group('ExtensionSearchItem', () {
    test('caches resolved data synchronously after completion', () async {
      final completer = Completer<List<dynamic>>();
      final item = ExtensionSearchItem(
        source: Source(id: 'src-1', name: 'Source 1', itemType: ItemType.manga),
        future: completer.future,
      );

      expect(item.isCompleted, isFalse);
      completer.complete(['a', 'b']);
      await Future<void>.delayed(Duration.zero);

      expect(item.isCompleted, isTrue);
      expect(item.error, isNull);
      expect(item.resolvedData, ['a', 'b']);
      expect(item.status, 2);
    });

    test('captures errors eagerly without unhandled exceptions and supports retry',
        () async {
      final firstCompleter = Completer<List<dynamic>>();
      final item = ExtensionSearchItem(
        source: Source(id: 'src-2', name: 'Source 2', itemType: ItemType.manga),
        future: firstCompleter.future,
      );

      firstCompleter.completeError(Exception('boom'));
      await Future<void>.delayed(Duration.zero);

      expect(item.isCompleted, isTrue);
      expect(item.error, isNotNull);
      expect(item.status, -1);

      final retryCompleter = Completer<List<dynamic>>();
      item.retry(retryCompleter.future);
      expect(item.isCompleted, isFalse);
      expect(item.error, isNull);

      retryCompleter.complete(['recovered']);
      await Future<void>.delayed(Duration.zero);

      expect(item.isCompleted, isTrue);
      expect(item.error, isNull);
      expect(item.resolvedData, ['recovered']);
      expect(item.status, 2);
    });

    test('ignores stale future completion after retry', () async {
      final staleCompleter = Completer<List<dynamic>>();
      final item = ExtensionSearchItem(
        source: Source(id: 'src-3', name: 'Source 3', itemType: ItemType.manga),
        future: staleCompleter.future,
      );

      final retryCompleter = Completer<List<dynamic>>();
      item.retry(retryCompleter.future);
      retryCompleter.complete(['fresh']);
      await Future<void>.delayed(Duration.zero);

      staleCompleter.complete(['stale']);
      await Future<void>.delayed(Duration.zero);

      expect(item.resolvedData, ['fresh']);
    });

    test('sortExtensionSearchItems places results first, then searching, failed, empty',
        () async {
      final emptyCompleter = Completer<List<dynamic>>();
      final failedCompleter = Completer<List<dynamic>>();
      final pendingCompleter = Completer<List<dynamic>>();
      final resultsCompleterA = Completer<List<dynamic>>();
      final resultsCompleterB = Completer<List<dynamic>>();

      int notifications = 0;
      final emptyItem = ExtensionSearchItem(
        source: Source(id: 'empty', name: 'Empty', itemType: ItemType.manga),
        future: emptyCompleter.future,
        onStatusChanged: () => notifications++,
      );
      final failedItem = ExtensionSearchItem(
        source: Source(id: 'failed', name: 'Failed', itemType: ItemType.manga),
        future: failedCompleter.future,
        onStatusChanged: () => notifications++,
      );
      final pendingItem = ExtensionSearchItem(
        source: Source(id: 'pending', name: 'Pending', itemType: ItemType.manga),
        future: pendingCompleter.future,
        onStatusChanged: () => notifications++,
      );
      final resultsItemA = ExtensionSearchItem(
        source: Source(id: 'res-a', name: 'Res A', itemType: ItemType.manga),
        future: resultsCompleterA.future,
        onStatusChanged: () => notifications++,
      );
      final resultsItemB = ExtensionSearchItem(
        source: Source(id: 'res-b', name: 'Res B', itemType: ItemType.manga),
        future: resultsCompleterB.future,
        onStatusChanged: () => notifications++,
      );

      emptyCompleter.complete(const []);
      failedCompleter.completeError(Exception('HTTP error 403'));
      resultsCompleterA.complete(['item1']);
      resultsCompleterB.complete(['item2']);
      await Future<void>.delayed(Duration.zero);

      expect(notifications, 4);
      final sorted = sortExtensionSearchItems([
        emptyItem,
        failedItem,
        pendingItem,
        resultsItemA,
        resultsItemB,
      ]);
      expect(
        sorted.map((e) => e.source.id).toList(),
        ['res-a', 'res-b', 'pending', 'failed', 'empty'],
      );
    });
  });

  group('SourceSearchCarousel scroll stability', () {
    testWidgets('renders language badge when source lang is provided',
        (tester) async {
      final source = Source(
        id: 'src-ja',
        name: 'Gaugau',
        lang: 'ja',
        itemType: ItemType.manga,
      );
      final item = ExtensionSearchItem(
        source: source,
        future: Future<List<dynamic>>.value(const []),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourceSearchCarousel(
              item: item,
              source: source,
              future: item.future,
              type: ItemType.manga,
            ),
          ),
        ),
      );

      expect(find.text('Gaugau'), findsOneWidget);
      expect(find.text('JA'), findsOneWidget);
    });
    testWidgets(
        'renders completed item synchronously on remount without skeleton flash',
        (tester) async {
      final source =
          Source(id: 'src-empty', name: 'Empty Source', itemType: ItemType.manga);
      final item = ExtensionSearchItem(
        source: source,
        future: Future<List<dynamic>>.value(const []),
      );

      // Let the item future resolve before mounting the widget (simulating
      // scrolling back to a previously completed offscreen source).
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(item.isCompleted, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourceSearchCarousel(
              item: item,
              source: source,
              future: item.future,
              type: ItemType.manga,
            ),
          ),
        ),
      );

      // On the very first frame (no extra pump!), it must already display the
      // resolved empty state rather than flashing "Searching..." skeletons.
      expect(find.text('Searching...'), findsNothing);
      expect(find.text('No results found'), findsOneWidget);
      expect(find.text('0 results'), findsOneWidget);
    });

    testWidgets('retry updates ExtensionSearchItem so remount keeps new state',
        (tester) async {
      final source =
          Source(id: 'src-retry', name: 'Flaky Source', itemType: ItemType.manga);
      final item = ExtensionSearchItem(
        source: source,
        future: Future<List<dynamic>>.error('network error'),
      );

      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      Widget buildTree() => MaterialApp(
            home: Scaffold(
              body: SourceSearchCarousel(
                item: item,
                source: source,
                future: item.future,
                type: ItemType.manga,
                onRetry: () => Future<List<dynamic>>.value(const []),
              ),
            ),
          );

      await tester.pumpWidget(buildTree());
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();

      expect(find.text('No results found'), findsOneWidget);
      expect(item.isCompleted, isTrue);
      expect(item.error, isNull);

      // Unmount (as if scrolled offscreen) and remount cleanly.
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpWidget(buildTree());

      expect(find.text('Failed'), findsNothing);
      expect(find.text('Searching...'), findsNothing);
      expect(find.text('No results found'), findsOneWidget);
    });

    testWidgets('shows Verify button for Cloudflare challenge errors',
        (tester) async {
      final source = Source(
        id: 'src-cf',
        name: 'Kagane',
        lang: 'en',
        baseUrl: 'https://kagane.moe',
        itemType: ItemType.manga,
      );
      final item = ExtensionSearchItem(
        source: source,
        future: Future<List<dynamic>>.error(
          Exception('Cloudflare verification required'),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      var verifyTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourceSearchCarousel(
              item: item,
              source: source,
              future: item.future,
              type: ItemType.manga,
              onVerify: () => verifyTapped = true,
              onRetry: () => Future<List<dynamic>>.value(const []),
            ),
          ),
        ),
      );

      expect(find.text('Verification'), findsOneWidget);
      expect(find.text('Cloudflare verification required'), findsOneWidget);
      expect(find.text('Verify'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Verify'));
      expect(verifyTapped, isTrue);
    });

    testWidgets('shows Settings button for unconfigured self-hosted sources',
        (tester) async {
      final source = Source(
        id: 'src-kavita',
        name: 'Kavita (1)',
        lang: 'all',
        itemType: ItemType.manga,
      );
      final item = ExtensionSearchItem(
        source: source,
        future: Future<List<dynamic>>.error(
          Exception('OPDS URL required\nPlease configure your Kavita server connection'),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));

      var settingsTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourceSearchCarousel(
              item: item,
              source: source,
              future: item.future,
              type: ItemType.manga,
              onOpenSettings: () => settingsTapped = true,
              onRetry: () => Future<List<dynamic>>.value(const []),
            ),
          ),
        ),
      );

      expect(find.text('Not configured'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      await tester.tap(find.text('Settings'));
      expect(settingsTapped, isTrue);
    });
  });

  group('classifySourceSearchError', () {
    test('classifies Cloudflare, geo-block, maintenance, config, timeout, offline',
        () {
      expect(
        classifySourceSearchError(Exception('Cloudflare verification required')).kind,
        SourceSearchErrorKind.cloudflare,
      );
      expect(
        classifySourceSearchError(Exception('HTTP error 403')).kind,
        SourceSearchErrorKind.cloudflare,
      );
      expect(
        classifySourceSearchError(Exception('Region restricted (Japan IP required)')).kind,
        SourceSearchErrorKind.regionRestricted,
      );
      expect(
        classifySourceSearchError(Exception('Site under maintenance')).kind,
        SourceSearchErrorKind.maintenance,
      );
      expect(
        classifySourceSearchError(
          Exception('Set Tachidesk server url in extension settings'),
        ).kind,
        SourceSearchErrorKind.unconfigured,
      );
      final timeoutInfo = classifySourceSearchError(
        TimeoutException('Future not completed', const Duration(seconds: 25)),
      );
      expect(timeoutInfo.kind, SourceSearchErrorKind.timeout);
      expect(timeoutInfo.message, 'Request timed out (25s)');

      final dnsInfo = classifySourceSearchError(
        Exception('blacktoon426.com: nodename nor servname provided, or not known'),
      );
      expect(dnsInfo.kind, SourceSearchErrorKind.offline);
      expect(dnsInfo.message, 'Site domain unreachable (blacktoon426.com)');

      expect(
        classifySourceSearchError(Exception('HTTP error 530')).kind,
        SourceSearchErrorKind.offline,
      );
    });
  });

  group('ReusableCarousel PageStorageKey isolation', () {
    testWidgets('uses distinct PageStorageKey per source when title is empty',
        (tester) async {
      final sourceA = Source(id: 'ext-a', name: 'Alpha', itemType: ItemType.manga);
      final sourceB = Source(id: 'ext-b', name: 'Beta', itemType: ItemType.manga);
      final items = List.generate(
        10,
        (i) => DMedia(
          title: 'Manga $i',
          url: 'https://example.com/$i',
          cover: '',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ReusableCarousel(
                  data: items,
                  title: '',
                  type: ItemType.manga,
                  variant: DataVariant.extension,
                  source: sourceA,
                ),
                ReusableCarousel(
                  data: items,
                  title: '',
                  type: ItemType.manga,
                  variant: DataVariant.extension,
                  source: sourceB,
                ),
              ],
            ),
          ),
        ),
      );

      final listViews = tester.widgetList<ListView>(
        find.descendant(
          of: find.byType(ReusableCarousel),
          matching: find.byType(ListView),
        ),
      ).toList();

      expect(listViews, hasLength(2));
      expect(listViews[0].key, isA<PageStorageKey<String>>());
      expect(listViews[1].key, isA<PageStorageKey<String>>());
      expect(listViews[0].key, isNot(equals(listViews[1].key)));
    });
  });

  group('AnimationLimiter scroll visibility', () {
    testWidgets('scrolled-into-view grid items appear immediately at scale 1.0',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnimationLimiter(
              child: CustomScrollView(
                controller: controller,
                slivers: [
                  SliverGrid(
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisExtent: 120,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => AnimationConfiguration.staggeredGrid(
                        position: index > 12 ? 12 : index,
                        columnCount: 3,
                        child: ScaleAnimation(
                          duration: const Duration(milliseconds: 100),
                          child: SizedBox(
                            key: ValueKey('item-$index'),
                            height: 120,
                            child: Text('Item $index'),
                          ),
                        ),
                      ),
                      childCount: 150,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Complete initial frame so AnimationLimiter disables scroll-time stagger.
      await tester.pumpAndSettle();

      // Jump far down the list (index ~120) and pump a single frame.
      controller.jumpTo(4800);
      await tester.pump();

      final target = find.byKey(const ValueKey('item-120'));
      expect(target, findsOneWidget);

      final transform = tester.widget<Transform>(
        find
            .ancestor(of: target, matching: find.byType(Transform))
            .first,
      );
      expect(transform.transform.getMaxScaleOnAxis(), closeTo(1.0, 0.001));
    });
  });
}
