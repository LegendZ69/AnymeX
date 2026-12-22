import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class _RegisteredOverlay {
  _RegisteredOverlay({
    required this.onDismiss,
    required this.isDownloadsSidebar,
  });

  final VoidCallback onDismiss;
  final bool isDownloadsSidebar;
}

/// Centralized manager ensuring that clicking anywhere outside menus, popups,
/// dropdowns, sheets, or dialogs (including on the desktop title bar or over
/// native macOS `WKWebView` platform views) reliably closes all open popups.
class PopupDismissManager {
  PopupDismissManager._();

  static final PopupDismissManager instance = PopupDismissManager._();

  static const MethodChannel _channel = MethodChannel('anymex/popup_dismiss');

  bool _initialized = false;
  bool _lastReportedOpen = false;

  final List<PopupRoute<dynamic>> _dismissibleRoutes = [];
  final List<_RegisteredOverlay> _overlays = [];

  late final NavigatorObserver navigatorObserver = _PopupDismissNavigatorObserver(
    onPush: _handleRoutePush,
    onRemove: _handleRouteRemove,
    onReplace: _handleRouteReplace,
  );

  void init() {
    if (_initialized) return;
    _initialized = true;
    if (Platform.isMacOS) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'dismissAll') {
          dismissAll();
        }
      });
    }
    _syncNativeState();
  }

  bool get hasOpenPopup =>
      _dismissibleRoutes.isNotEmpty || _overlays.isNotEmpty;

  /// Registers a custom overlay (e.g., dropdown, popover, or slide-over
  /// sidebar) so outside clicks on the title bar or native views dismiss it.
  VoidCallback registerOverlay(
    VoidCallback onDismiss, {
    bool isDownloadsSidebar = false,
  }) {
    final entry = _RegisteredOverlay(
      onDismiss: onDismiss,
      isDownloadsSidebar: isDownloadsSidebar,
    );
    _overlays.add(entry);
    _syncNativeState();
    return () {
      if (_overlays.remove(entry)) {
        _syncNativeState();
      }
    };
  }

  void _handleRoutePush(Route<dynamic> route) {
    if (route is PopupRoute<dynamic> && route.barrierDismissible) {
      if (!_dismissibleRoutes.contains(route)) {
        _dismissibleRoutes.add(route);
        _syncNativeState();
      }
    }
  }

  void _handleRouteRemove(Route<dynamic> route) {
    if (route is PopupRoute<dynamic>) {
      if (_dismissibleRoutes.remove(route)) {
        _syncNativeState();
      }
    }
  }

  void _handleRouteReplace(Route<dynamic>? oldRoute, Route<dynamic>? newRoute) {
    var changed = false;
    if (oldRoute is PopupRoute<dynamic> && _dismissibleRoutes.remove(oldRoute)) {
      changed = true;
    }
    if (newRoute is PopupRoute<dynamic> &&
        newRoute.barrierDismissible &&
        !_dismissibleRoutes.contains(newRoute)) {
      _dismissibleRoutes.add(newRoute);
      changed = true;
    }
    if (changed) _syncNativeState();
  }

  /// Closes all currently open dismissible menus, popups, dropdowns, dialogs,
  /// bottom sheets, and overlays.
  void dismissAll({bool includeDownloadsSidebar = true}) {
    final overlaysSnapshot = List<_RegisteredOverlay>.from(_overlays.reversed);
    for (final entry in overlaysSnapshot) {
      if (!includeDownloadsSidebar && entry.isDownloadsSidebar) continue;
      try {
        entry.onDismiss();
      } catch (_) {}
    }

    final routesSnapshot =
        List<PopupRoute<dynamic>>.from(_dismissibleRoutes.reversed);
    for (final route in routesSnapshot) {
      if (!route.isActive) {
        _dismissibleRoutes.remove(route);
        continue;
      }
      final nav = route.navigator;
      if (nav == null) continue;
      try {
        if (route.isCurrent) {
          nav.pop();
        } else {
          nav.removeRoute(route);
        }
      } catch (_) {}
    }

    _syncNativeState();
  }

  void _syncNativeState() {
    if (!Platform.isMacOS) return;
    final open = hasOpenPopup;
    if (open == _lastReportedOpen) return;
    _lastReportedOpen = open;
    unawaited(
      _channel
          .invokeMethod<bool>('setHasOpenPopup', {'open': open})
          .catchError((_) => false),
    );
  }
}

class _PopupDismissNavigatorObserver extends NavigatorObserver {
  _PopupDismissNavigatorObserver({
    required this.onPush,
    required this.onRemove,
    required this.onReplace,
  });

  final void Function(Route<dynamic> route) onPush;
  final void Function(Route<dynamic> route) onRemove;
  final void Function(Route<dynamic>? oldRoute, Route<dynamic>? newRoute)
      onReplace;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    onPush(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    onRemove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    onRemove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    onReplace(oldRoute, newRoute);
  }
}
