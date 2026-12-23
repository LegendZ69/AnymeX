import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/native_browser_privacy_bridge.dart';
import 'package:anymex/services/browser/web_translator_service.dart';
import 'package:anymex/widgets/common/liquid_glass.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

/// Shows an anchored browser site & connection security info popover beneath
/// the omnibox lock icon. Clicking anywhere outside (left/right click, title
/// bar, or native WebView) immediately dismisses it.
Future<void> showBrowserSiteInfoPopover({
  required BuildContext context,
  required Rect? anchorRect,
  required String url,
  required String host,
  required bool isNewTabPage,
  required bool isPrivate,
  required bool isHttps,
  required int blockedCount,
  required int cookieCount,
  required bool isSiteProtected,
  required bool translateEnabled,
  required String translateTargetLang,
  required BrowserPrivacySettings settings,
  required NativeSecurityInfo? securityInfo,
  required VoidCallback onOpenShieldPanel,
  required VoidCallback onSyncCookies,
  required VoidCallback onClearSiteData,
  required VoidCallback onOpenTranslateSheet,
}) {
  final theme = Theme.of(context);
  return Navigator.of(context, rootNavigator: true).push<void>(
    _SiteInfoPopoverRoute(
      theme: theme,
      anchorRect: anchorRect,
      child: _SiteInfoCard(
        url: url,
        host: host,
        isNewTabPage: isNewTabPage,
        isPrivate: isPrivate,
        isHttps: isHttps,
        blockedCount: blockedCount,
        cookieCount: cookieCount,
        isSiteProtected: isSiteProtected,
        translateEnabled: translateEnabled,
        translateTargetLang: translateTargetLang,
        settings: settings,
        securityInfo: securityInfo,
        onOpenShieldPanel: onOpenShieldPanel,
        onSyncCookies: onSyncCookies,
        onClearSiteData: onClearSiteData,
        onOpenTranslateSheet: onOpenTranslateSheet,
      ),
    ),
  );
}

class _SiteInfoPopoverRoute extends PopupRoute<void> {
  _SiteInfoPopoverRoute({
    required this.theme,
    required this.anchorRect,
    required this.child,
  });

  final ThemeData theme;
  final Rect? anchorRect;
  final Widget child;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss site information';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 120);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final mq = MediaQuery.of(context);
    final screen = mq.size;
    final padding = mq.padding;
    const cardWidth = 352.0;
    final effectiveWidth = cardWidth.clamp(260.0, screen.width - 24.0);
    final maxHeight = (screen.height - padding.top - padding.bottom - 32.0)
        .clamp(220.0, 560.0);

    double left = 16.0;
    double top = padding.top + 84.0;
    if (anchorRect != null) {
      left = (anchorRect!.left - 8.0)
          .clamp(12.0, screen.width - effectiveWidth - 12.0);
      top = (anchorRect!.bottom + 8.0)
          .clamp(padding.top + 12.0, screen.height - padding.bottom - 180.0);
    }

    final fade = CurvedAnimation(parent: animation, curve: Curves.easeOut);
    final scale = Tween<double>(begin: 0.94, end: 1.0).animate(
      CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
    );

    return Theme(
      data: theme,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => Navigator.of(context).pop(),
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: AnimatedBuilder(
              animation: animation,
              builder: (ctx, _) {
                final isAnimating =
                    animation.status == AnimationStatus.forward ||
                        animation.status == AnimationStatus.reverse;
                return FadeTransition(
                  opacity: fade,
                  child: ScaleTransition(
                    scale: scale,
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: effectiveWidth,
                        maxHeight: maxHeight,
                      ),
                      child: _SiteInfoAnimationScope(
                        isAnimating: isAnimating,
                        child: child,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SiteInfoAnimationScope extends InheritedWidget {
  const _SiteInfoAnimationScope({
    required this.isAnimating,
    required super.child,
  });

  final bool isAnimating;

  static bool isAnimatingOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_SiteInfoAnimationScope>()
            ?.isAnimating ??
        false;
  }

  @override
  bool updateShouldNotify(_SiteInfoAnimationScope oldWidget) =>
      oldWidget.isAnimating != isAnimating;
}

class _SiteInfoCard extends StatefulWidget {
  const _SiteInfoCard({
    required this.url,
    required this.host,
    required this.isNewTabPage,
    required this.isPrivate,
    required this.isHttps,
    required this.blockedCount,
    required this.cookieCount,
    required this.isSiteProtected,
    required this.translateEnabled,
    required this.translateTargetLang,
    required this.settings,
    required this.securityInfo,
    required this.onOpenShieldPanel,
    required this.onSyncCookies,
    required this.onClearSiteData,
    required this.onOpenTranslateSheet,
  });

  final String url;
  final String host;
  final bool isNewTabPage;
  final bool isPrivate;
  final bool isHttps;
  final int blockedCount;
  final int cookieCount;
  final bool isSiteProtected;
  final bool translateEnabled;
  final String translateTargetLang;
  final BrowserPrivacySettings settings;
  final NativeSecurityInfo? securityInfo;
  final VoidCallback onOpenShieldPanel;
  final VoidCallback onSyncCookies;
  final VoidCallback onClearSiteData;
  final VoidCallback onOpenTranslateSheet;

  @override
  State<_SiteInfoCard> createState() => _SiteInfoCardState();
}

class _SiteInfoCardState extends State<_SiteInfoCard> {
  bool _showCertChain = false;

  String _formatDate(int? epochMs) {
    if (epochMs == null) return 'Unknown';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    return DateFormat('MMM d, y').format(dt);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final oled = widget.settings.pureOledBlack;
    final bg = oled ? const Color(0xFF07070A) : cs.surface;
    final cardBg = oled
        ? const Color(0xFF101015)
        : cs.surfaceContainerHighest.withValues(alpha: 0.45);
    final borderColor = oled
        ? Colors.white.withValues(alpha: 0.16)
        : cs.outlineVariant.withValues(alpha: 0.4);
    final fg = oled ? Colors.white : cs.onSurface;
    final subFg = oled ? Colors.white70 : cs.onSurfaceVariant;

    final sec = widget.securityInfo;
    final hasMixedContent =
        widget.isHttps && sec != null && !sec.hasOnlySecureContent;
    final uri = widget.url.isEmpty ? null : Uri.tryParse(widget.url);
    final schemeLabel = widget.isNewTabPage
        ? 'INTERNAL'
        : (uri?.scheme.toUpperCase() ?? (widget.isHttps ? 'HTTPS' : 'HTTP'));

    final IconData statusIcon;
    final Color statusColor;
    final String statusTitle;
    final String statusSubtitle;

    if (widget.isNewTabPage) {
      statusIcon = widget.isPrivate
          ? Icons.visibility_off_rounded
          : Icons.shield_rounded;
      statusColor = widget.isPrivate
          ? Colors.deepPurpleAccent
          : Colors.green.shade400;
      statusTitle = widget.isPrivate
          ? 'Private Start Page'
          : 'AnymeX Privacy Browser';
      statusSubtitle =
          'Local internal page with uBlock Origin and Max Privacy shields ready.';
    } else if (widget.isHttps && !hasMixedContent) {
      statusIcon = Icons.lock_rounded;
      statusColor = Colors.green.shade400;
      statusTitle = 'Connection is secure';
      statusSubtitle =
          'Your information (such as passwords or cookies) is encrypted over HTTPS when sent to this site.';
    } else if (widget.isHttps && hasMixedContent) {
      statusIcon = Icons.gpp_maybe_rounded;
      statusColor = Colors.amber.shade400;
      statusTitle = 'Connection is partially secure';
      statusSubtitle =
          'The page uses HTTPS, but some embedded resources were loaded over insecure HTTP.';
    } else {
      statusIcon = Icons.lock_open_rounded;
      statusColor = Colors.orangeAccent;
      statusTitle = 'Connection is not secure';
      statusSubtitle =
          'Data sent to or from this site is unencrypted over HTTP. Avoid entering sensitive information.';
    }

    final issuedTo = (sec?.commonName?.trim().isNotEmpty ?? false)
        ? sec!.commonName!
        : (sec?.subject?.trim().isNotEmpty ?? false ? sec!.subject! : null);
    final issuedBy =
        (sec?.issuer?.trim().isNotEmpty ?? false) ? sec!.issuer! : null;

    final useGlass = !oled && isLiquidGlassEnabled();
    final isAnimating = _SiteInfoAnimationScope.isAnimatingOf(context);

    final scrollBody = SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
            // Security status header
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: statusColor.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(statusIcon, size: 18, color: statusColor),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                statusTitle,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: fg,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusColor.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                schemeLabel,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: statusColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          statusSubtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.35,
                            color: subFg,
                          ),
                        ),
                        if (widget.isPrivate) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.deepPurpleAccent
                                  .withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: Colors.deepPurpleAccent
                                    .withValues(alpha: 0.4),
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.visibility_off_rounded,
                                  size: 12,
                                  color: Colors.deepPurpleAccent,
                                ),
                                SizedBox(width: 5),
                                Text(
                                  'Private Ephemeral Session',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.deepPurpleAccent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 17, color: subFg),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            if (!widget.isNewTabPage && widget.url.isNotEmpty) ...[
              Divider(height: 1, color: borderColor),
              // Site host & copy URL
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                child: Row(
                  children: [
                    Icon(Icons.public_rounded, size: 15, color: subFg),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.host.isNotEmpty ? widget.host : widget.url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                          Text(
                            widget.url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: subFg),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Copy URL',
                      icon: Icon(Icons.copy_rounded, size: 15, color: subFg),
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: widget.url),
                        );
                        if (context.mounted) Navigator.of(context).pop();
                        snackBar('Copied URL to clipboard.');
                      },
                    ),
                  ],
                ),
              ),
            ],

            // TLS Certificate Details (when available on macOS WKWebView)
            if (!widget.isNewTabPage &&
                widget.isHttps &&
                sec != null &&
                sec.hasServerTrust) ...[
              Divider(height: 1, color: borderColor),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: borderColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            sec.isTrusted
                                ? Icons.verified_user_rounded
                                : Icons.gpp_bad_rounded,
                            size: 14,
                            color: sec.isTrusted
                                ? Colors.green.shade400
                                : Colors.orangeAccent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            sec.isTrusted
                                ? 'Certificate is valid'
                                : 'Certificate status unverified',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: fg,
                            ),
                          ),
                        ],
                      ),
                      if (issuedTo != null) ...[
                        const SizedBox(height: 6),
                        _kvRow('Issued to', issuedTo, fg, subFg),
                      ],
                      if (issuedBy != null) ...[
                        const SizedBox(height: 3),
                        _kvRow('Issued by', issuedBy, fg, subFg),
                      ],
                      if (sec.validUntilMs != null) ...[
                        const SizedBox(height: 3),
                        _kvRow(
                          'Expires',
                          _formatDate(sec.validUntilMs),
                          fg,
                          subFg,
                        ),
                      ],
                      if (sec.chainSummaries.length > 1) ...[
                        const SizedBox(height: 4),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () =>
                              setState(() => _showCertChain = !_showCertChain),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                Text(
                                  'Certificate chain (${sec.chainSummaries.length})',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                                Icon(
                                  _showCertChain
                                      ? Icons.expand_less_rounded
                                      : Icons.expand_more_rounded,
                                  size: 15,
                                  color: cs.primary,
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_showCertChain)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var i = 0;
                                    i < sec.chainSummaries.length;
                                    i++)
                                  Padding(
                                    padding: EdgeInsets.only(
                                      left: i * 8.0,
                                      bottom: 2,
                                    ),
                                    child: Text(
                                      '${i == 0 ? '•' : '↳'} ${sec.chainSummaries[i]}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: subFg,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],

            Divider(height: 1, color: borderColor),

            // Site shields, cookies & translation summary
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _actionTile(
                    icon: Icons.shield_rounded,
                    iconColor: widget.isSiteProtected
                        ? const Color(0xFFE53935)
                        : subFg,
                    title: widget.isSiteProtected
                        ? 'uBlock Origin Active'
                        : 'uBlock Origin Paused',
                    subtitle:
                        '${widget.blockedCount} blocked on this page · tap to configure',
                    fg: fg,
                    subFg: subFg,
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onOpenShieldPanel();
                    },
                  ),
                  if (!widget.isNewTabPage) ...[
                    _actionTile(
                      icon: Icons.cookie_outlined,
                      iconColor: cs.primary,
                      title: 'Cookies & Site Data',
                      subtitle: widget.cookieCount == 1
                          ? '1 cookie in use · tap to sync to AnymeX'
                          : '${widget.cookieCount} cookies in use · tap to sync to AnymeX',
                      fg: fg,
                      subFg: subFg,
                      trailing: TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: cs.error,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onClearSiteData();
                        },
                        child: const Text('Clear', style: TextStyle(fontSize: 11.5)),
                      ),
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onSyncCookies();
                      },
                    ),
                    _actionTile(
                      icon: Icons.translate_rounded,
                      iconColor: widget.translateEnabled ? cs.primary : subFg,
                      title: widget.translateEnabled
                          ? 'Auto-Translate ON (${WebTranslateLanguage.fromCode(widget.translateTargetLang).name})'
                          : 'Web Page Translation',
                      subtitle: widget.translateEnabled
                          ? 'Stays on across pages until manually turned off'
                          : 'Tap to translate this page or change language',
                      fg: fg,
                      subFg: subFg,
                      onTap: () {
                        Navigator.of(context).pop();
                        widget.onOpenTranslateSheet();
                      },
                    ),
                  ],
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _pill(
                          'HTTPS-Only',
                          widget.settings.httpsOnlyUpgrade,
                          cs,
                          borderColor,
                          subFg,
                        ),
                        _pill(
                          'Anti-FP',
                          widget.settings.antiFingerprinting,
                          cs,
                          borderColor,
                          subFg,
                        ),
                        _pill(
                          'WebRTC Guard',
                          widget.settings.blockWebRtcLeak,
                          cs,
                          borderColor,
                          subFg,
                        ),
                        _pill(
                          'Strict Referrer',
                          widget.settings.strictReferrer,
                          cs,
                          borderColor,
                          subFg,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

    if (useGlass) {
      return Material(
        color: Colors.transparent,
        elevation: 0,
        child: LiquidGlassSurface(
          tier: LiquidGlassTier.native,
          borderRadius: BorderRadius.circular(18),
          suspendNative: isAnimating,
          fallbackBlurSigma: 22,
          child: ColoredBox(
            color: const Color(0x01000000),
            child: scrollBody,
          ),
        ),
      );
    }

    return Material(
      color: bg,
      elevation: 16,
      shadowColor: Colors.black.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: scrollBody,
    );
  }

  Widget _kvRow(String label, String value, Color fg, Color subFg) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 66,
          child: Text(
            label,
            style: TextStyle(fontSize: 11, color: subFg),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ),
      ],
    );
  }

  Widget _actionTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required Color fg,
    required Color subFg,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        child: Row(
          children: [
            Icon(icon, size: 17, color: iconColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 10.5, color: subFg),
                  ),
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else
              Icon(Icons.chevron_right_rounded, size: 16, color: subFg),
          ],
        ),
      ),
    );
  }

  Widget _pill(
    String label,
    bool active,
    ColorScheme cs,
    Color borderColor,
    Color subFg,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: active
            ? cs.primary.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active ? cs.primary.withValues(alpha: 0.45) : borderColor,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: active ? cs.primary : subFg,
        ),
      ),
    );
  }
}
