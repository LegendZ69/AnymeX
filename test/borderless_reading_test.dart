import 'dart:io';

import 'package:anymex/controllers/theme.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_titlebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

class _StubThemeController extends GetxController implements ThemeController {
  @override
  bool get isOled => false;

  @override
  String get appFontFamily => 'System';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const controlsChannel = MethodChannel('anymex/window_controls');
  final recordedVisibility = <bool>[];

  setUp(() {
    recordedVisibility.clear();
    AnymeXTitleBar.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(controlsChannel, (call) async {
      if (call.method == 'setVisible') {
        final args = call.arguments as Map?;
        recordedVisibility.add(args?['visible'] as bool? ?? true);
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    AnymeXTitleBar.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(controlsChannel, null);
    Get.reset();
  });

  group('AnymeXTitleBar borderless reading & native fullscreen', () {
    test('hides window controls on enter, reveals on top hover, restores on exit',
        () async {
      final owner = Object();
      expect(AnymeXTitleBar.isBorderlessReading.value, isFalse);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isTrue);
      expect(AnymeXTitleBar.activeTopOverlayInset, 0.0);

      AnymeXTitleBar.setBorderlessReading(true, owner: owner);
      expect(AnymeXTitleBar.isBorderlessReading.value, isTrue);
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isFalse);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isFalse);
      expect(AnymeXTitleBar.activeTopOverlayInset, 0.0);
      if (Platform.isMacOS) {
        expect(recordedVisibility, [false]);
      }

      // Hover near top edge reveals floating titlebar & native controls.
      AnymeXTitleBar.handleBorderlessPointerHover(const Offset(240, 8));
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isTrue);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isTrue);
      expect(AnymeXTitleBar.activeTopOverlayInset, 40.0);
      if (Platform.isMacOS) {
        expect(recordedVisibility, [false, true]);
      }

      // Hovering within the titlebar band keeps it visible.
      AnymeXTitleBar.handleBorderlessPointerHover(const Offset(240, 32));
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isTrue);

      // Moving below threshold hides it again.
      AnymeXTitleBar.handleBorderlessPointerHover(const Offset(240, 120));
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isFalse);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isFalse);
      expect(AnymeXTitleBar.activeTopOverlayInset, 0.0);
      if (Platform.isMacOS) {
        expect(recordedVisibility, [false, true, false]);
      }

      // Exiting borderless reading restores native controls.
      AnymeXTitleBar.setBorderlessReading(false, owner: owner);
      expect(AnymeXTitleBar.isBorderlessReading.value, isFalse);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isTrue);
      if (Platform.isMacOS) {
        expect(recordedVisibility, [false, true, false, true]);
      }
    });

    test('ref-counts multiple borderless reader owners safely', () {
      final firstReader = Object();
      final secondReader = Object();

      AnymeXTitleBar.setBorderlessReading(true, owner: firstReader);
      AnymeXTitleBar.setBorderlessReading(true, owner: secondReader);
      AnymeXTitleBar.setBorderlessReading(false, owner: firstReader);
      expect(AnymeXTitleBar.isBorderlessReading.value, isTrue);

      AnymeXTitleBar.setBorderlessReading(false, owner: secondReader);
      expect(AnymeXTitleBar.isBorderlessReading.value, isFalse);
    });

    test('native fullscreen hides titlebar and restores borderless state on exit',
        () {
      final owner = Object();
      AnymeXTitleBar.setBorderlessReading(true, owner: owner);
      AnymeXTitleBar.handleBorderlessPointerHover(const Offset(200, 6));
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isTrue);

      AnymeXTitleBar.handleNativeFullScreenChanged(true);
      expect(AnymeXTitleBar.isFullScreen.value, isTrue);
      expect(AnymeXTitleBar.isTitleBarRevealed.value, isFalse);
      expect(AnymeXTitleBar.activeTopOverlayInset, 0.0);
      // In macOS native fullscreen, AppKit manages traffic lights itself.
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isTrue);

      // Leaving fullscreen while still in borderless reading re-hides controls.
      AnymeXTitleBar.handleNativeFullScreenChanged(false);
      expect(AnymeXTitleBar.isFullScreen.value, isFalse);
      expect(AnymeXTitleBar.isBorderlessReading.value, isTrue);
      expect(AnymeXTitleBar.shouldShowNativeWindowControls, isFalse);
    });

    testWidgets('titleBar widget animates hidden in borderless and hides in fullscreen',
        (tester) async {
      Get.put<ThemeController>(_StubThemeController());
      Get.put<DownloadsSidebarController>(DownloadsSidebarController());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AnymeXTitleBar.titleBar(),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Normal windowed mode shows titlebar directly (not wrapped in AnimatedOpacity 0).
      expect(find.text('AnymeX'), findsOneWidget);
      expect(find.byType(AnimatedOpacity), findsNothing);

      // Enter borderless reading: titlebar slides away with opacity 0 and IgnorePointer.
      final owner = Object();
      AnymeXTitleBar.setBorderlessReading(true, owner: owner);
      await tester.pumpAndSettle();

      final hiddenOpacity = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity).first,
      );
      expect(hiddenOpacity.opacity, 0.0);

      // Hovering top edge brings opacity back to 1.0.
      AnymeXTitleBar.handleBorderlessPointerHover(const Offset(100, 4));
      await tester.pumpAndSettle();
      final revealedOpacity = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity).first,
      );
      expect(revealedOpacity.opacity, 1.0);

      // Native macOS fullscreen removes the custom titlebar completely.
      AnymeXTitleBar.handleNativeFullScreenChanged(true);
      await tester.pumpAndSettle();
      expect(find.text('AnymeX'), findsNothing);

      AnymeXTitleBar.handleNativeFullScreenChanged(false);
      AnymeXTitleBar.setBorderlessReading(false, owner: owner);
      await tester.pumpAndSettle();
      expect(find.text('AnymeX'), findsOneWidget);
    });
  });
}
