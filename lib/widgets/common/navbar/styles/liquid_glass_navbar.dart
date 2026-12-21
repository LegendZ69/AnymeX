import 'package:anymex/controllers/settings/methods.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_border.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/liquid_glass.dart';
import 'package:anymex/widgets/common/navbar.dart';
import 'package:anymex/widgets/common/navbar/navbar_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class LiquidGlassNavBarStyle extends NavBarStyleDef {
  @override
  String get id => 'liquidGlass';

  @override
  String get displayName => 'Liquid Glass';

  @override
  String get description =>
      'Native Apple Liquid Glass navigation capsule with specular rim lighting and fluid spring transitions.';

  @override
  Widget buildNavBar(BuildContext context, NavBarProps props) {
    return _LiquidGlassNavBar(
      items: props.items,
      currentIndex: props.currentIndex,
      isDesktop: props.isDesktop,
      margin: props.margin,
      borderRadius: props.borderRadius,
    );
  }
}

class _LiquidGlassNavBar extends StatefulWidget {
  final List<dynamic> items;
  final int currentIndex;
  final bool isDesktop;
  final EdgeInsets? margin;
  final BorderRadius? borderRadius;

  const _LiquidGlassNavBar({
    required this.items,
    required this.currentIndex,
    required this.isDesktop,
    this.margin,
    this.borderRadius,
  });

  @override
  State<_LiquidGlassNavBar> createState() => _LiquidGlassNavBarState();
}

class _LiquidGlassNavBarState extends State<_LiquidGlassNavBar>
    with SingleTickerProviderStateMixin {
  late AnimationController _subWidgetController;
  late CurvedAnimation _subWidgetCurve;
  int _lastPillIndex = 0;
  int? _hoveredIndex;

  bool get _hasStandalone => !widget.isDesktop && widget.items.length >= 4;
  int get _pillItemCount =>
      _hasStandalone ? widget.items.length - 1 : widget.items.length;
  int get _standaloneIndex => widget.items.length - 1;

  bool _hasSubWidget(int index) {
    if (index < 0 || index >= widget.items.length) return false;
    final item = widget.items[index];
    return item.subWidget != null ||
        (item.subItems != null && item.subItems!.isNotEmpty);
  }

  @override
  void initState() {
    super.initState();
    if (_pillItemCount > 0 && widget.currentIndex < _pillItemCount) {
      _lastPillIndex = widget.currentIndex.clamp(0, _pillItemCount - 1);
    }
    _subWidgetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
      value: _hasSubWidget(widget.currentIndex) ? 1.0 : 0.0,
    );
    _subWidgetCurve = CurvedAnimation(
      parent: _subWidgetController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  @override
  void didUpdateWidget(_LiquidGlassNavBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pillItemCount > 0 && widget.currentIndex < _pillItemCount) {
      _lastPillIndex = widget.currentIndex.clamp(0, _pillItemCount - 1);
    }
    if (oldWidget.currentIndex != widget.currentIndex ||
        oldWidget.items.length != widget.items.length) {
      if (_hasSubWidget(widget.currentIndex)) {
        _subWidgetController.forward();
      } else {
        _subWidgetController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _subWidgetCurve.dispose();
    _subWidgetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (widget.isDesktop) {
      return _buildDesktopRail(context, theme, isDark);
    }
    return _buildMobileBar(context, theme, isDark);
  }

  Widget _buildDesktopRail(
    BuildContext context,
    ThemeData theme,
    bool isDark,
  ) {
    final itemCount = widget.items.length;
    final currentItem =
        (widget.currentIndex >= 0 && widget.currentIndex < itemCount)
            ? widget.items[widget.currentIndex]
            : null;
    final hasSubWidget = _hasSubWidget(widget.currentIndex);

    final finalMargin = widget.margin ?? const EdgeInsets.fromLTRB(12, 18, 12, 10);
    final railRadius = BorderRadius.circular(30.multiplyRadius());
    final activeColor = theme.colorScheme.primary;
    final inactiveColor = theme.colorScheme.onSurface.withValues(alpha: 0.68);

    return Padding(
      padding: finalMargin,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidGlassSurface(
            tier: LiquidGlassTier.native,
            forceGlass: true,
            isInteractive: true,
            borderRadius: railRadius,
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.30 : 0.12),
                blurRadius: 28,
                spreadRadius: -4,
                offset: const Offset(0, 10),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(itemCount, (index) {
                final item = widget.items[index];
                final isSelected = widget.currentIndex == index;
                final isHovered = _hoveredIndex == index;
                final isAvatar = item.altIcon != null;
                final color = isSelected
                    ? activeColor
                    : (isHovered
                        ? theme.colorScheme.onSurface
                        : inactiveColor);

                return Padding(
                  padding: EdgeInsets.only(
                    bottom: index < itemCount - 1 ? 6.0 : 0.0,
                  ),
                  child: Tooltip(
                    message: item.label,
                    waitDuration: const Duration(milliseconds: 500),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      onEnter: (_) => setState(() => _hoveredIndex = index),
                      onExit: (_) {
                        if (_hoveredIndex == index) {
                          setState(() => _hoveredIndex = null);
                        }
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (!isSelected) {
                            HapticFeedback.lightImpact();
                          }
                          item.onTap(index);
                        },
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          width: double.infinity,
                          padding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: isAvatar ? 6 : 9,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            color: isSelected
                                ? activeColor.withValues(
                                    alpha: isDark ? 0.24 : 0.18,
                                  )
                                : isHovered
                                    ? theme.colorScheme.onSurface.withValues(
                                        alpha: isDark ? 0.10 : 0.07,
                                      )
                                    : Colors.transparent,
                            border: isSelected
                                ? AnymeXBorder.boxBorder(
                                    context,
                                    width: 0.85,
                                    specularColor: activeColor.withValues(
                                      alpha: isDark ? 0.72 : 0.55,
                                    ),
                                  )
                                : null,
                            boxShadow: isSelected
                                ? [
                                    BoxShadow(
                                      color: activeColor.withValues(
                                        alpha: isDark ? 0.22 : 0.14,
                                      ),
                                      blurRadius: 16,
                                      spreadRadius: -2,
                                    ),
                                  ]
                                : null,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _wrapWithBadge(
                                item.altIcon ??
                                    AnimatedScale(
                                      scale: isSelected ? 1.08 : 1.0,
                                      duration:
                                          const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                      child: Icon(
                                        isSelected
                                            ? item.selectedIcon
                                            : item.unselectedIcon,
                                        color: color,
                                        size: item.iconSize ?? 22,
                                      ),
                                    ),
                                item.badge,
                              ),
                              if (!isAvatar) ...[
                                const SizedBox(height: 3),
                                AnymeXText(
                                  item.label,
                                  size: 10.5,
                                  variant: isSelected
                                      ? TextVariant.bold
                                      : TextVariant.regular,
                                  color: color,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
          AnimatedBuilder(
            animation: _subWidgetCurve,
            builder: (context, child) {
              if (_subWidgetCurve.value <= 0.01) {
                return const SizedBox.shrink();
              }
              return ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: _subWidgetCurve.value,
                  child: Opacity(
                    opacity: _subWidgetCurve.value.clamp(0.0, 1.0),
                    child: child,
                  ),
                ),
              );
            },
            child: hasSubWidget && currentItem != null
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: LiquidGlassSurface(
                      tier: LiquidGlassTier.native,
                      forceGlass: true,
                      borderRadius: BorderRadius.circular(22),
                      padding: const EdgeInsets.all(4),
                      child: currentItem.subWidget != null
                          ? currentItem.subWidget!
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final sub in currentItem.subItems!)
                                  Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 2),
                                    child: _buildSubNavItem(
                                      context,
                                      theme,
                                      isDark,
                                      sub,
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileBar(
    BuildContext context,
    ThemeData theme,
    bool isDark,
  ) {
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    const horizontalMargin = 16.0;
    final bottomMargin = widget.margin != null
        ? (widget.margin!.bottom + bottomPadding)
        : (bottomPadding + 10.0);

    final currentItem =
        (widget.currentIndex >= 0 && widget.currentIndex < widget.items.length)
            ? widget.items[widget.currentIndex]
            : null;
    final hasSubWidget = _hasSubWidget(widget.currentIndex);

    final activeColor = theme.colorScheme.primary;
    final inactiveColor = theme.colorScheme.onSurface.withValues(alpha: 0.65);

    final isStandaloneActive =
        _hasStandalone && widget.currentIndex == _standaloneIndex;
    final activePillIndex = _pillItemCount > 0
        ? (isStandaloneActive ? _lastPillIndex : widget.currentIndex)
            .clamp(0, _pillItemCount - 1)
        : 0;

    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalMargin,
          6,
          horizontalMargin,
          bottomMargin,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedBuilder(
              animation: _subWidgetCurve,
              builder: (context, child) {
                if (_subWidgetCurve.value <= 0.01) {
                  return const SizedBox.shrink();
                }
                return ClipRect(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    heightFactor: _subWidgetCurve.value,
                    child: Opacity(
                      opacity: _subWidgetCurve.value.clamp(0.0, 1.0),
                      child: child,
                    ),
                  ),
                );
              },
              child: hasSubWidget && currentItem != null
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: LiquidGlassSurface(
                        tier: LiquidGlassTier.native,
                        forceGlass: true,
                        borderRadius: BorderRadius.circular(26),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: currentItem.subWidget != null
                            ? currentItem.subWidget!
                            : SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (final sub in currentItem.subItems!)
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                        ),
                                        child: _buildSubNavItem(
                                          context,
                                          theme,
                                          isDark,
                                          sub,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Row(
              mainAxisSize: MainAxisSize.max,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: LiquidGlassSurface(
                    tier: LiquidGlassTier.native,
                    forceGlass: true,
                    isInteractive: true,
                    height: 64,
                    borderRadius: BorderRadius.circular(32),
                    padding: const EdgeInsets.all(5),
                    boxShadow: [
                      BoxShadow(
                        color:
                            Colors.black.withValues(alpha: isDark ? 0.34 : 0.14),
                        blurRadius: 28,
                        spreadRadius: -4,
                        offset: const Offset(0, 10),
                      ),
                    ],
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final slotWidth = _pillItemCount > 0
                            ? constraints.maxWidth / _pillItemCount
                            : constraints.maxWidth;
                        return Stack(
                          children: [
                            if (!isStandaloneActive && _pillItemCount > 0)
                              AnimatedPositioned(
                                duration: const Duration(milliseconds: 340),
                                curve: const Cubic(0.28, 1.22, 0.44, 1.0),
                                left: activePillIndex * slotWidth,
                                top: 0,
                                bottom: 0,
                                width: slotWidth,
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(27),
                                    color: activeColor.withValues(
                                      alpha: isDark ? 0.24 : 0.18,
                                    ),
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Color.alphaBlend(
                                          Colors.white.withValues(
                                            alpha: isDark ? 0.16 : 0.45,
                                          ),
                                          activeColor.withValues(
                                            alpha: isDark ? 0.24 : 0.18,
                                          ),
                                        ),
                                        activeColor.withValues(
                                          alpha: isDark ? 0.18 : 0.12,
                                        ),
                                      ],
                                    ),
                                    border: AnymeXBorder.boxBorder(
                                      context,
                                      width: 0.85,
                                      specularColor: activeColor.withValues(
                                        alpha: isDark ? 0.72 : 0.55,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            Row(
                              children: List.generate(_pillItemCount, (index) {
                                final item = widget.items[index];
                                final selected = !isStandaloneActive &&
                                    activePillIndex == index;
                                final color =
                                    selected ? activeColor : inactiveColor;
                                return Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      _lastPillIndex = index;
                                      if (widget.currentIndex != index) {
                                        HapticFeedback.lightImpact();
                                      }
                                      item.onTap(index);
                                    },
                                    child: Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          _wrapWithBadge(
                                            item.altIcon ??
                                                AnimatedScale(
                                                  scale: selected ? 1.08 : 1.0,
                                                  duration: const Duration(
                                                    milliseconds: 220,
                                                  ),
                                                  curve: Curves.easeOutCubic,
                                                  child: Icon(
                                                    selected
                                                        ? item.selectedIcon
                                                        : item.unselectedIcon,
                                                    size: item.iconSize ?? 22,
                                                    color: color,
                                                  ),
                                                ),
                                            item.badge,
                                          ),
                                          const SizedBox(height: 2),
                                          AnymeXText(
                                            item.label,
                                            size: 10.5,
                                            variant: selected
                                                ? TextVariant.bold
                                                : TextVariant.regular,
                                            color: color,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              }),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                if (_hasStandalone) ...[
                  const SizedBox(width: 10),
                  Tooltip(
                    message: widget.items[_standaloneIndex].label,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (!isStandaloneActive) {
                          HapticFeedback.lightImpact();
                        }
                        widget.items[_standaloneIndex].onTap(_standaloneIndex);
                      },
                      child: LiquidGlassCircle(
                        size: 64,
                        tier: LiquidGlassTier.native,
                        forceGlass: true,
                        isInteractive: true,
                        tintColor: isStandaloneActive
                            ? activeColor.withValues(
                                alpha: isDark ? 0.28 : 0.22,
                              )
                            : null,
                        specularColor: isStandaloneActive
                            ? activeColor.withValues(
                                alpha: isDark ? 0.78 : 0.60,
                              )
                            : null,
                        child: _wrapWithBadge(
                          widget.items[_standaloneIndex].altIcon ??
                              Icon(
                                isStandaloneActive
                                    ? widget
                                        .items[_standaloneIndex].selectedIcon
                                    : widget
                                        .items[_standaloneIndex].unselectedIcon,
                                size:
                                    widget.items[_standaloneIndex].iconSize ??
                                        23,
                                color: isStandaloneActive
                                    ? activeColor
                                    : inactiveColor,
                              ),
                          widget.items[_standaloneIndex].badge,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _wrapWithBadge(Widget icon, Widget? badge) {
    if (badge == null) return icon;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        icon,
        Positioned(top: -5, right: -9, child: badge),
      ],
    );
  }

  Widget _buildSubNavItem(
    BuildContext context,
    ThemeData theme,
    bool isDark,
    NavItem sub,
  ) {
    final active = sub.isSelected;
    final activeColor = theme.colorScheme.primary;
    final inactiveColor = theme.colorScheme.onSurface.withValues(alpha: 0.68);
    final color = active ? activeColor : inactiveColor;

    return Tooltip(
      message: sub.label,
      child: InkWell(
        onTap: () => sub.onTap(0),
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: active
                ? activeColor.withValues(alpha: isDark ? 0.24 : 0.16)
                : theme.colorScheme.onSurface.withValues(
                    alpha: isDark ? 0.06 : 0.05,
                  ),
            borderRadius: BorderRadius.circular(16),
            border: active
                ? AnymeXBorder.boxBorder(
                    context,
                    width: 0.75,
                    specularColor: activeColor.withValues(alpha: 0.6),
                  )
                : Border.all(
                    color: Colors.white.withValues(alpha: isDark ? 0.10 : 0.18),
                    width: 0.6,
                  ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                active ? sub.selectedIcon : sub.unselectedIcon,
                color: color,
                size: 16,
              ),
              const SizedBox(width: 5),
              AnymeXText(
                sub.label,
                size: 11,
                variant: active ? TextVariant.semiBold : TextVariant.regular,
                color: color,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
