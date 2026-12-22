import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/native_browser_privacy_bridge.dart';
import 'package:anymex/screens/browser/widgets/site_info_popover.dart';
import 'package:anymex/utils/popup_dismiss_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('PopupDismissManager dismisses all open popups and custom overlays',
      (tester) async {
    final manager = PopupDismissManager.instance;
    var overlayDismissed = false;
    var sidebarDismissed = false;

    final unregisterOverlay = manager.registerOverlay(() {
      overlayDismissed = true;
    });
    final unregisterSidebar = manager.registerOverlay(
      () {
        sidebarDismissed = true;
      },
      isDownloadsSidebar: true,
    );
    addTearDown(() {
      unregisterOverlay();
      unregisterSidebar();
    });

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [manager.navigatorObserver],
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () {
                showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(title: Text('Test Dialog')),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Test Dialog'), findsOneWidget);
    expect(manager.hasOpenPopup, isTrue);

    // Dismissing without downloads sidebar closes dialog & regular overlay,
    // leaving downloads sidebar intact.
    manager.dismissAll(includeDownloadsSidebar: false);
    await tester.pumpAndSettle();

    expect(find.text('Test Dialog'), findsNothing);
    expect(overlayDismissed, isTrue);
    expect(sidebarDismissed, isFalse);

    // Dismissing all closes downloads sidebar too.
    manager.dismissAll();
    expect(sidebarDismissed, isTrue);
  });

  testWidgets('Site info popover renders TLS details and closes on outside click',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Align(
              alignment: Alignment.topLeft,
              child: ElevatedButton(
                onPressed: () {
                  showBrowserSiteInfoPopover(
                    context: context,
                    anchorRect: const Rect.fromLTWH(20, 20, 24, 24),
                    url: 'https://mangafire.to/title/x1l93-kyou-no-hon',
                    host: 'mangafire.to',
                    isNewTabPage: false,
                    isPrivate: false,
                    isHttps: true,
                    blockedCount: 5,
                    cookieCount: 3,
                    isSiteProtected: true,
                    translateEnabled: true,
                    translateTargetLang: 'en',
                    settings: const BrowserPrivacySettings(translateEnabled: true),
                    securityInfo: NativeSecurityInfo(
                      url: 'https://mangafire.to/title/x1l93-kyou-no-hon',
                      hasOnlySecureContent: true,
                      hasServerTrust: true,
                      isTrusted: true,
                      subject: 'mangafire.to',
                      commonName: 'mangafire.to',
                      issuer: 'WE1 (Google Trust Services)',
                      validUntilMs: DateTime(2027, 6, 1).millisecondsSinceEpoch,
                      chainSummaries: const ['mangafire.to', 'WE1', 'GTS Root R4'],
                    ),
                    onOpenShieldPanel: () {},
                    onSyncCookies: () {},
                    onClearSiteData: () {},
                    onOpenTranslateSheet: () {},
                  );
                },
                child: const Text('Lock'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Lock'));
    await tester.pumpAndSettle();

    expect(find.text('Connection is secure'), findsOneWidget);
    expect(find.text('Certificate is valid'), findsOneWidget);
    expect(find.text('WE1 (Google Trust Services)'), findsOneWidget);
    expect(find.text('Auto-Translate ON (English)'), findsOneWidget);

    // Click outside popover at bottom-right corner -> closes immediately.
    await tester.tapAt(const Offset(760, 560));
    await tester.pumpAndSettle();
    expect(find.text('Connection is secure'), findsNothing);
  });
}
