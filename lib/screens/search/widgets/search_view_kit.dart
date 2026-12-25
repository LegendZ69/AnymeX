import 'dart:async';
import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/screens/search/search_view.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_border.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_popup_menu.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_tabbar.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/reusable_carousel.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:iconsax/iconsax.dart';

class SearchFloatingBar extends StatelessWidget {
  final ItemType itemType;
  final ServicesType serviceType;
  final ValueChanged<ServicesType> onServiceChanged;
  final ViewMode viewMode;
  final ValueChanged<ViewMode> onViewModeChanged;
  final bool showScrollToTop;
  final VoidCallback onScrollToTop;

  const SearchFloatingBar({
    super.key,
    required this.itemType,
    required this.serviceType,
    required this.onServiceChanged,
    required this.viewMode,
    required this.onViewModeChanged,
    required this.showScrollToTop,
    required this.onScrollToTop,
  });

  bool _isServiceAllowed(ServicesType type) {
    return switch (itemType) {
      ItemType.anime => true,
      ItemType.manga => type != ServicesType.simkl,
      ItemType.novel => type == ServicesType.extensions,
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bottomPadding = MediaQuery.paddingOf(context).bottom + 14;

    return Positioned(
      left: 16,
      right: 16,
      bottom: bottomPadding,
      child: Row(
        children: [
          AnymeXPopupMenuButton<ServicesType>(
            tooltip: _serviceLabel(serviceType),
            title: 'Search Service',
            onSelected: (nextService) {
              if (nextService != null && nextService != serviceType) {
                onServiceChanged(nextService);
              }
            },
            items: [
              AnymeXMenuItem<ServicesType>(
                value: ServicesType.anilist,
                title: 'AniList',
                enabled: _isServiceAllowed(ServicesType.anilist),
                leading: _buildServiceIcon(
                  ServicesType.anilist,
                  serviceType == ServicesType.anilist
                      ? colors.primary
                      : colors.onSurface,
                  size: 16,
                ),
                trailingIcon: serviceType == ServicesType.anilist
                    ? Icons.check_rounded
                    : null,
                color:
                    serviceType == ServicesType.anilist ? colors.primary : null,
              ),
              AnymeXMenuItem<ServicesType>(
                value: ServicesType.mal,
                title: 'MyAnimeList',
                enabled: _isServiceAllowed(ServicesType.mal),
                leading: _buildServiceIcon(
                  ServicesType.mal,
                  serviceType == ServicesType.mal
                      ? colors.primary
                      : colors.onSurface,
                  size: 16,
                ),
                trailingIcon: serviceType == ServicesType.mal
                    ? Icons.check_rounded
                    : null,
                color: serviceType == ServicesType.mal ? colors.primary : null,
              ),
              AnymeXMenuItem<ServicesType>(
                value: ServicesType.simkl,
                title: 'Simkl',
                enabled: _isServiceAllowed(ServicesType.simkl),
                leading: _buildServiceIcon(
                  ServicesType.simkl,
                  serviceType == ServicesType.simkl
                      ? colors.primary
                      : colors.onSurface,
                  size: 16,
                ),
                trailingIcon: serviceType == ServicesType.simkl
                    ? Icons.check_rounded
                    : null,
                color:
                    serviceType == ServicesType.simkl ? colors.primary : null,
              ),
              AnymeXMenuItem<ServicesType>(
                value: ServicesType.extensions,
                title: 'Extensions',
                enabled: _isServiceAllowed(ServicesType.extensions),
                leading: _buildServiceIcon(
                  ServicesType.extensions,
                  serviceType == ServicesType.extensions
                      ? colors.primary
                      : colors.onSurface,
                  size: 16,
                ),
                trailingIcon: serviceType == ServicesType.extensions
                    ? Icons.check_rounded
                    : null,
                color: serviceType == ServicesType.extensions
                    ? colors.primary
                    : null,
              ),
            ],
            child: AnymeXBorder(
              radius: 50,
              child: Material(
                color: colors.primary,
                borderRadius: BorderRadius.circular(50),
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: _buildServiceIcon(serviceType, colors.onPrimary),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AnymeXTabBar(
              selectTabs: const ['Grid', 'List'],
              icons: const [Iconsax.grid_1, Iconsax.menu_1],
              selectedIndex: viewMode == ViewMode.grid ? 0 : 1,
              height: 48,
              onTabSelected: (index) => onViewModeChanged(
                index == 0 ? ViewMode.grid : ViewMode.list,
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
            child: showScrollToTop
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(width: 10),
                      Tooltip(
                        message: 'Scroll to top',
                        child: AnymeXBorder(
                          radius: 50,
                          child: Material(
                            color: colors.primary,
                            borderRadius: BorderRadius.circular(50),
                            child: InkWell(
                              onTap: onScrollToTop,
                              borderRadius: BorderRadius.circular(50),
                              child: SizedBox(
                                width: 48,
                                height: 48,
                                child: Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 20,
                                  color: colors.onPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  String _serviceLabel(ServicesType type) {
    switch (type) {
      case ServicesType.anilist:
        return 'AniList';
      case ServicesType.mal:
        return 'MyAnimeList';
      case ServicesType.simkl:
        return 'Simkl';
      case ServicesType.extensions:
        return 'Extensions';
    }
  }

  Widget _buildServiceIcon(
    ServicesType type,
    Color color, {
    double size = 20,
  }) {
    final asset = switch (type) {
      ServicesType.anilist => 'assets/images/anilist-icon.png',
      ServicesType.mal => 'assets/images/mal-icon.png',
      ServicesType.simkl => 'assets/images/simkl-icon.png',
      ServicesType.extensions => null,
    };
    if (asset == null) {
      return Icon(Icons.extension_rounded, size: size, color: color);
    }
    return Image.asset(asset, width: size, height: size, color: color);
  }
}

Widget buildSearchCardSkeleton(BuildContext context, {bool isList = false}) {
  return _BlinkingSkeletonCard(isList: isList);
}

class _BlinkingSkeletonCard extends StatefulWidget {
  final bool isList;

  const _BlinkingSkeletonCard({required this.isList});

  @override
  State<_BlinkingSkeletonCard> createState() => _BlinkingSkeletonCardState();
}

class _BlinkingSkeletonCardState extends State<_BlinkingSkeletonCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final blockColor = colors.surfaceContainerHighest
        .opaque(isDark ? 0.34 : 0.45, iReallyMeanIt: true);

    return FadeTransition(
      opacity: Tween<double>(begin: 0.35, end: 0.85).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
      ),
      child: widget.isList
          ? Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: blockColor.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(
                children: [
                  Container(
                    width: 72,
                    height: double.infinity,
                    decoration: BoxDecoration(
                      color: blockColor,
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 28),
                          child: Container(
                            height: 12,
                            decoration: BoxDecoration(
                              color: blockColor,
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          height: 10,
                          width: 96,
                          decoration: BoxDecoration(
                            color: blockColor,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: blockColor,
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.only(right: 24),
                  child: Container(
                    height: 11,
                    decoration: BoxDecoration(
                      color: blockColor,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

enum SourceSearchErrorKind {
  cloudflare,
  unconfigured,
  regionRestricted,
  maintenance,
  offline,
  timeout,
  generic,
}

class SourceSearchErrorInfo {
  final SourceSearchErrorKind kind;
  final String badgeLabel;
  final String message;

  const SourceSearchErrorInfo({
    required this.kind,
    required this.badgeLabel,
    required this.message,
  });

  bool get isSoftWarning =>
      kind == SourceSearchErrorKind.cloudflare ||
      kind == SourceSearchErrorKind.unconfigured ||
      kind == SourceSearchErrorKind.regionRestricted ||
      kind == SourceSearchErrorKind.maintenance;
}

String _cleanSourceErrorText(Object error) {
  if (error is TimeoutException) {
    final secs = error.duration?.inSeconds;
    if (secs != null && secs > 0) {
      return 'Request timed out (${secs}s)';
    }
    return 'Request timed out';
  }
  var text = error.toString().trim();
  final prefixRe = RegExp(
    r'^(?:(?:java\.io\.|java\.net\.|javax\.net\.ssl\.|kotlin\.)?[A-Za-z0-9_.]*Exception:\s*)+',
  );
  text = text.replaceFirst(prefixRe, '').trim();
  text = text.replaceAll(RegExp(r'\s*\n+\s*'), ' · ');
  return text.isEmpty ? 'Request failed' : text;
}

SourceSearchErrorInfo classifySourceSearchError(Object error) {
  final raw = error.toString();
  final cleaned = _cleanSourceErrorText(error);
  final lower = cleaned.toLowerCase();
  final rawLower = raw.toLowerCase();

  // 1. Self-hosted / unconfigured extensions (Kavita, Suwayomi, Komga, etc.)
  if (lower.contains('opds url required') ||
      lower.contains('configure your kavita') ||
      lower.contains('set tachidesk server url') ||
      (lower.contains('server url') &&
          (lower.contains('settings') ||
              lower.contains('configure') ||
              lower.contains('required')))) {
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.unconfigured,
      badgeLabel: 'Not configured',
      message: cleaned,
    );
  }

  // 2. Geo-blocked / region-restricted publishers
  if (lower.contains('region restricted') ||
      lower.contains('japan ip required') ||
      lower.contains('geo-blocked') ||
      lower.contains('not available in your country') ||
      raw.contains('アクセスを制限しております')) {
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.regionRestricted,
      badgeLabel: 'Region locked',
      message: cleaned,
    );
  }

  // 3. Site maintenance
  if (lower.contains('under maintenance') || raw.contains('メンテナンス中')) {
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.maintenance,
      badgeLabel: 'Maintenance',
      message: cleaned,
    );
  }

  // 4. Cloudflare / browser verification challenges
  if (lower.contains('cloudflare') ||
      lower.contains('cf-mitigated') ||
      lower.contains('http error 403') ||
      lower.contains('status code 403') ||
      lower.contains('403 forbidden')) {
    final msg = (lower == 'http error 403' || lower == 'status code 403')
        ? 'Cloudflare or site verification required (HTTP 403)'
        : cleaned;
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.cloudflare,
      badgeLabel: 'Verification',
      message: msg,
    );
  }

  // 5. Timeouts
  if (error is TimeoutException ||
      rawLower.contains('timeoutexception') ||
      lower.contains('timed out')) {
    final secsMatch = RegExp(r'0:00:(\d+)\.').firstMatch(raw);
    final msg = error is TimeoutException
        ? cleaned
        : (secsMatch != null
            ? 'Request timed out (${secsMatch.group(1)}s)'
            : cleaned);
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.timeout,
      badgeLabel: 'Timed out',
      message: msg,
    );
  }

  // 6. Unreachable / dead upstream hosts & endpoints
  if (lower.contains('nodename nor servname') ||
      lower.contains('unknownhost') ||
      lower.contains('failed host lookup') ||
      RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$').hasMatch(lower)) {
    final hostMatch = RegExp(r'^([a-zA-Z0-9.-]+\.[a-zA-Z]{2,})(?::|$)').firstMatch(cleaned);
    final msg = hostMatch != null
        ? 'Site domain unreachable (${hostMatch.group(1)})'
        : 'Site domain unreachable';
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.offline,
      badgeLabel: 'Unavailable',
      message: msg,
    );
  }
  if (lower.contains('http error 530') ||
      lower.contains('http error 521') ||
      lower.contains('http error 522') ||
      lower.contains('http error 523') ||
      lower.contains('http error 525') ||
      lower.contains('http error 526')) {
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.offline,
      badgeLabel: 'Unavailable',
      message: 'Site host offline ($cleaned)',
    );
  }
  if (lower.contains('http error 404')) {
    return const SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.offline,
      badgeLabel: 'Unavailable',
      message: 'Search endpoint not found (HTTP 404)',
    );
  }
  if (lower.contains('sslhandshake') ||
      lower.contains('certpathvalidator') ||
      lower.contains('not verified') ||
      lower.contains('connection refused') ||
      lower.contains('failed to connect')) {
    return SourceSearchErrorInfo(
      kind: SourceSearchErrorKind.offline,
      badgeLabel: 'Unavailable',
      message: cleaned,
    );
  }

  return SourceSearchErrorInfo(
    kind: SourceSearchErrorKind.generic,
    badgeLabel: 'Failed',
    message: cleaned,
  );
}

class SourceSearchCarousel extends StatefulWidget {
  final ExtensionSearchItem? item;
  final Source source;
  final Future<List<dynamic>> future;
  final ItemType type;
  final Future<List<dynamic>> Function()? onRetry;
  final VoidCallback? onVerify;
  final VoidCallback? onOpenSettings;

  const SourceSearchCarousel({
    super.key,
    this.item,
    required this.source,
    required this.future,
    required this.type,
    this.onRetry,
    this.onVerify,
    this.onOpenSettings,
  });

  @override
  State<SourceSearchCarousel> createState() => _SourceSearchCarouselState();
}

class _SourceSearchCarouselState extends State<SourceSearchCarousel> {
  late Future<List<dynamic>> _future;
  bool _isWaiting = true;
  Object? _error;
  List<dynamic> _data = const [];

  @override
  void initState() {
    super.initState();
    _bindFuture(widget.future, item: widget.item);
  }

  @override
  void didUpdateWidget(covariant SourceSearchCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.future != widget.future ||
        !identical(oldWidget.item, widget.item)) {
      _bindFuture(widget.future, item: widget.item);
    }
  }

  void _bindFuture(
    Future<List<dynamic>> target, {
    ExtensionSearchItem? item,
  }) {
    _future = target;
    if (item != null && item.isCompleted && identical(item.future, target)) {
      _isWaiting = false;
      _error = item.error;
      _data = item.resolvedData ?? const [];
      return;
    }

    _isWaiting = true;
    _error = null;
    _data = const [];

    target.then((data) {
      if (!mounted || !identical(_future, target)) return;
      setState(() {
        _isWaiting = false;
        _error = null;
        _data = data;
      });
    }).catchError((Object e) {
      if (!mounted || !identical(_future, target)) return;
      setState(() {
        _isWaiting = false;
        _error = e;
        _data = const [];
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isWaiting = _isWaiting;
    final hasError = _error != null;
    final errorInfo = hasError ? classifySourceSearchError(_error!) : null;
    final data = _data;
    final Color errorToneColor = switch (errorInfo?.kind) {
      SourceSearchErrorKind.cloudflare ||
      SourceSearchErrorKind.unconfigured =>
        colors.tertiary,
      SourceSearchErrorKind.regionRestricted ||
      SourceSearchErrorKind.maintenance =>
        colors.onSurfaceVariant,
      _ => colors.error,
    };
    final IconData errorIcon = switch (errorInfo?.kind) {
      SourceSearchErrorKind.cloudflare => Icons.verified_user_outlined,
      SourceSearchErrorKind.unconfigured => Icons.settings_outlined,
      SourceSearchErrorKind.regionRestricted => Icons.public_off_rounded,
      SourceSearchErrorKind.maintenance => Icons.construction_rounded,
      SourceSearchErrorKind.timeout => Icons.timer_off_outlined,
      SourceSearchErrorKind.offline => Icons.cloud_off_rounded,
      _ => Icons.error_outline_rounded,
    };
    final canVerify = errorInfo?.kind == SourceSearchErrorKind.cloudflare &&
        widget.onVerify != null &&
        (widget.source.baseUrl?.trim().isNotEmpty ?? false);
    final canOpenSettings =
        (errorInfo?.kind == SourceSearchErrorKind.unconfigured ||
                errorInfo?.kind == SourceSearchErrorKind.offline) &&
            widget.onOpenSettings != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Row(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(7),
                    child: (widget.source.iconUrl?.isNotEmpty ?? false)
                        ? AnymeXImage(
                            imageUrl: widget.source.iconUrl!,
                            width: 26,
                            height: 26,
                            fit: BoxFit.cover,
                          )
                        : Container(
                            width: 26,
                            height: 26,
                            color: colors.surfaceContainerHighest,
                            child: Icon(
                              Icons.extension_rounded,
                              size: 15,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                  ),
                  if (widget.source.managerIcon.isNotEmpty)
                    Positioned(
                      bottom: -3,
                      right: -3,
                      child: Container(
                        padding: const EdgeInsets.all(1.5),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          shape: BoxShape.circle,
                        ),
                        child: ClipOval(
                          child: AnymeXImage(
                            imageUrl: widget.source.managerIcon,
                            width: 11,
                            height: 11,
                            radius: 5.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: AnymeXText.bold(
                        widget.source.name ?? 'Unknown',
                        size: 15.5,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if ((widget.source.lang?.trim().isNotEmpty ?? false)) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest
                              .opaque(0.55, iReallyMeanIt: true),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: AnymeXText.semiBold(
                          widget.source.lang!.trim().toUpperCase(),
                          size: 10,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (isWaiting)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 11,
                      height: 11,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 6),
                    AnymeXText.regular(
                      'Searching...',
                      size: 11.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                )
              else if (hasError)
                AnymeXText.semiBold(
                  errorInfo!.badgeLabel,
                  size: 11.5,
                  color: errorToneColor,
                )
              else
                AnymeXText.regular(
                  '${data.length} results',
                  size: 11.5,
                  color: colors.onSurfaceVariant,
                ),
            ],
          ),
        ),
        if (isWaiting)
          SizedBox(
            height: 188,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: 4,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (context, _) => SizedBox(
                width: 112,
                child: buildSearchCardSkeleton(context),
              ),
            ),
          )
        else if (hasError)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: (errorInfo!.isSoftWarning
                        ? errorToneColor.opaque(0.10, iReallyMeanIt: true)
                        : colors.errorContainer
                            .opaque(0.22, iReallyMeanIt: true)),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: errorToneColor.opaque(0.3, iReallyMeanIt: true),
                  width: 0.6,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    errorIcon,
                    size: 18,
                    color: errorToneColor,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AnymeXText.regular(
                      errorInfo.message,
                      size: 12,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      color: colors.onSurface.opaque(0.82, iReallyMeanIt: true),
                    ),
                  ),
                  if (canVerify) ...[
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: widget.onVerify,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary.opaque(0.18, iReallyMeanIt: true),
                          borderRadius: BorderRadius.circular(50),
                        ),
                        child: AnymeXText.semiBold(
                          'Verify',
                          size: 11,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  ],
                  if (canOpenSettings) ...[
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: widget.onOpenSettings,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: colors.primary.opaque(0.18, iReallyMeanIt: true),
                          borderRadius: BorderRadius.circular(50),
                        ),
                        child: AnymeXText.semiBold(
                          'Settings',
                          size: 11,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  ],
                  if (widget.onRetry != null) ...[
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () {
                        final nextFuture = widget.onRetry!();
                        if (widget.item != null &&
                            !identical(widget.item!.future, nextFuture)) {
                          widget.item!.retry(nextFuture);
                        }
                        setState(() {
                          _bindFuture(nextFuture, item: widget.item);
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: errorToneColor.opaque(0.16, iReallyMeanIt: true),
                          borderRadius: BorderRadius.circular(50),
                        ),
                        child: AnymeXText.semiBold(
                          'Retry',
                          size: 11,
                          color: errorToneColor,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          )
        else if (data.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: AnymeXText.regular(
              'No results found',
              size: 12,
              color: colors.onSurfaceVariant,
            ),
          )
        else
          ReusableCarousel(
            data: data,
            title: '',
            type: widget.type,
            variant: DataVariant.extension,
            isLoading: false,
            source: widget.source,
          ),
      ],
    );
  }
}
