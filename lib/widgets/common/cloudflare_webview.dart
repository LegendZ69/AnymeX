import 'package:anymex/screens/browser/privacy_browser_page.dart';
import 'package:anymex/utils/function.dart';
import 'package:flutter/material.dart';

/// Backwards-compatible entry point that opens AnymeX's full built-in
/// Privacy Browser (with uBlock Origin, Max Privacy shields, tabs, bookmarks,
/// find-in-page, and Cloudflare / extension cookie sync).
class CloudflareBypassWebView extends StatelessWidget {
  final String url;
  final bool autoCloseOnClearance;
  final bool startPrivate;

  const CloudflareBypassWebView({
    super.key,
    required this.url,
    this.autoCloseOnClearance = false,
    this.startPrivate = false,
  });

  @override
  Widget build(BuildContext context) {
    return PrivacyBrowserPage(
      initialUrl: url,
      autoCloseOnClearance: autoCloseOnClearance,
      startPrivate: startPrivate,
    );
  }
}

extension CloudflareBypassNavigation on BuildContext {
  Future<void> openCloudflareBypass(
    String url, {
    bool autoCloseOnClearance = false,
  }) async {
    navigate(
      () => PrivacyBrowserPage(
        initialUrl: url,
        autoCloseOnClearance: autoCloseOnClearance,
      ),
    );
  }

  Future<void> openPrivacyBrowser({
    String? url,
    bool startPrivate = false,
  }) async {
    navigate(
      () => PrivacyBrowserPage(
        initialUrl: url,
        startPrivate: startPrivate,
      ),
    );
  }
}
