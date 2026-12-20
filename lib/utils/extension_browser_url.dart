import 'package:anymex_extension_runtime_bridge/Services/Aniyomi/Models/Source.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';

const Set<String> _nonBrowsablePackageExtensions = {
  '.apk',
  '.jar',
  '.cs3',
  '.zip',
  '.aix',
  '.lua',
  '.dex',
  '.so',
  '.pb',
  '.gz',
};

/// Normalizes a raw source base URL (including bare domains like Kotatsu's
/// `mangadex.org` or comma/semicolon-separated mirror lists) into a valid
/// HTTP(S) URL suitable for opening in a browser. Returns `null` for empty,
/// invalid, non-HTTP(S), or binary package download URLs.
String? normalizeExtensionBrowserUrl(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final candidates = trimmed
      .split(RegExp(r'[,;\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty);

  for (final candidate in candidates) {
    final token = candidate.split(RegExp(r'\s+')).first.trim();
    if (token.isEmpty) continue;

    String normalized;
    final lower = token.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      normalized = token;
    } else if (token.startsWith('//')) {
      normalized = 'https:$token';
    } else if (token.contains('://')) {
      // Reject non-HTTP(S) schemes such as javascript:, file:, magnet:, etc.
      continue;
    } else if (_looksLikeDomainOrHost(token)) {
      normalized = 'https://$token';
    } else {
      continue;
    }

    final uri = Uri.tryParse(normalized);
    if (uri == null) continue;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') continue;
    final host = uri.host.trim();
    if (host.isEmpty) continue;
    if (!host.contains('.') && host.toLowerCase() != 'localhost') continue;

    final lowerPath = uri.path.toLowerCase();
    if (_nonBrowsablePackageExtensions.any(lowerPath.endsWith)) {
      continue;
    }

    return uri.toString();
  }

  return null;
}

bool _looksLikeDomainOrHost(String value) {
  if (value.startsWith('/') || value.startsWith('.')) return false;
  final hostPart = value.split('/').first.split('?').first.split('#').first;
  if (hostPart.isEmpty || hostPart.contains('@')) return false;
  final withoutPort = hostPart.split(':').first;
  if (withoutPort.toLowerCase() == 'localhost') return true;
  return RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$').hasMatch(withoutPort);
}

/// Resolves the best browsable HTTP(S) website URL for an installed or
/// available extension, falling back to multi-language sub-sources or a
/// repo-catalog lookup URL when the source itself has no direct `baseUrl`.
String? resolveExtensionBrowserUrl(
  Source source, {
  String? fallbackBaseUrl,
}) {
  final direct = normalizeExtensionBrowserUrl(source.baseUrl);
  if (direct != null) return direct;

  if (source is ASource && source.langs != null) {
    for (final sub in source.langs!) {
      final subUrl = normalizeExtensionBrowserUrl(sub.baseUrl);
      if (subUrl != null) return subUrl;
    }
  }

  return normalizeExtensionBrowserUrl(fallbackBaseUrl);
}
