import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

extension ExtensionCarousel on Future<List<DMedia>> {}

extension ItemTypeExts on ItemType {
  bool get isManga => this == ItemType.manga;
  bool get isAnime => this == ItemType.anime;
  bool get isNovel => this == ItemType.novel;

  List<Source> get extensions => switch (this) {
        ItemType.anime => sourceController.installedExtensions,
        ItemType.manga => sourceController.installedMangaExtensions,
        ItemType.novel => sourceController.installedNovelExtensions
      };
}

extension NavigatorExts on Widget {
  void go({BuildContext? context}) => Navigator.of(context ?? Get.context!)
      .push(MaterialPageRoute(builder: (context) => this));
}

String? _lookupSyncedUserAgent(String? host) {
  if (host == null || host.isEmpty) return null;
  final lower = host.toLowerCase();
  final parts = lower.split('.');
  for (var i = 0; i < parts.length; i++) {
    final candidate = parts.sublist(i).join('.');
    final ua = AnymeXRuntimeBridge.userAgentMap[candidate];
    if (ua != null && ua.isNotEmpty) return ua;
    if (parts.length - i <= 2) break;
  }
  final bare = lower.replaceFirst(RegExp(r'^www\.'), '');
  if (bare.isNotEmpty) {
    final wwwUa = AnymeXRuntimeBridge.userAgentMap['www.$bare'];
    if (wwwUa != null && wwwUa.isNotEmpty) return wwwUa;
  }
  return null;
}

bool _isSameSiteOrSubdomain(String host, String baseHost) {
  final h = host.toLowerCase();
  final b = baseHost.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  if (h.isEmpty || b.isEmpty) return false;
  return h == b || h.endsWith('.$b');
}

Map<String, String> getPageImageHeaders(
  Map<String, String>? headers, [
  String? baseUrl,
  String? imageUrl,
]) {
  final imageUri = imageUrl != null ? Uri.tryParse(imageUrl) : null;
  final isLocalProxy = imageUri != null &&
      (imageUri.host == '127.0.0.1' ||
          imageUri.host == 'localhost' ||
          imageUri.host == '::1');
  if (isLocalProxy) {
    return headers != null ? Map<String, String>.from(headers) : <String, String>{};
  }

  final effectiveBaseUrl = baseUrl ??
      (Get.isRegistered<SourceController>()
          ? sourceController.activeMangaSource.value?.baseUrl ?? ''
          : '');
  final baseUri =
      effectiveBaseUrl.isNotEmpty ? Uri.tryParse(effectiveBaseUrl) : null;
  final referer = effectiveBaseUrl.isNotEmpty
      ? (effectiveBaseUrl.endsWith('/') ? effectiveBaseUrl : '$effectiveBaseUrl/')
      : '';

  final syncedUa = _lookupSyncedUserAgent(imageUri?.host) ??
      _lookupSyncedUserAgent(baseUri?.host) ??
      AnymeXRuntimeBridge.userAgentMap['default'];

  final result = <String, String>{
    'User-Agent': syncedUa ??
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    if (referer.isNotEmpty) 'Referer': referer,
    'Accept': 'image/webp,image/apng,image/jpeg,image/png,image/*,*/*;q=0.8',
  };

  if (headers != null) {
    for (final entry in headers.entries) {
      result.removeWhere((k, _) => k.toLowerCase() == entry.key.toLowerCase());
      result[entry.key] = entry.value;
    }
  }

  final hasCookie = result.keys.any((k) => k.toLowerCase() == 'cookie');
  if (!hasCookie &&
      imageUri != null &&
      imageUri.hasScheme &&
      imageUri.host.isNotEmpty) {
    String cookieHeader = '';
    if (Get.isRegistered<NetworkManager>()) {
      cookieHeader =
          Get.find<NetworkManager>().cookieManager.getCookieHeaderForUri(imageUri);
    }
    if (cookieHeader.isEmpty) {
      final hostLower = imageUri.host.toLowerCase();
      cookieHeader = AnymeXRuntimeBridge.cookiesMap[hostLower] ?? '';
      if (cookieHeader.isEmpty &&
          baseUri != null &&
          baseUri.host.isNotEmpty &&
          _isSameSiteOrSubdomain(hostLower, baseUri.host)) {
        cookieHeader =
            AnymeXRuntimeBridge.cookiesMap[baseUri.host.toLowerCase()] ?? '';
      }
    }
    if (cookieHeader.isNotEmpty) {
      result['Cookie'] = cookieHeader;
    }
  }

  return result;
}
