/// Resolves the best built-in browser URL for a matched series on an extension
/// source, falling back to the extension's homepage ([baseUrl]) when no series
/// match is available or the matched identifier is non-browsable.
String? resolveSeriesBrowserUrl({
  String? webUrl,
  String? seriesUrl,
  String? baseUrl,
}) {
  final normalizedWeb = _normalizeAbsoluteWebUrl(webUrl);
  if (normalizedWeb != null) return normalizedWeb;

  final normalizedBase = _normalizeBaseUrl(baseUrl);
  final rawSeries = seriesUrl?.trim() ?? '';
  if (rawSeries.isNotEmpty && !_isNonBrowsableSeriesId(rawSeries)) {
    final directSeries = _normalizeAbsoluteWebUrl(rawSeries);
    if (directSeries != null) return directSeries;

    if (rawSeries.startsWith('//')) {
      final protoRelative = _normalizeAbsoluteWebUrl('https:$rawSeries');
      if (protoRelative != null) return protoRelative;
    }

    if (normalizedBase != null) {
      final baseUri = Uri.tryParse(normalizedBase);
      if (baseUri != null && baseUri.hasScheme && baseUri.host.isNotEmpty) {
        try {
          final effectiveBase = (!rawSeries.startsWith('/') &&
                  baseUri.path.isNotEmpty &&
                  !baseUri.path.endsWith('/'))
              ? baseUri.replace(path: '${baseUri.path}/')
              : baseUri;
          final resolved = effectiveBase.resolve(rawSeries);
          if ((resolved.scheme == 'http' || resolved.scheme == 'https') &&
              resolved.host.isNotEmpty) {
            return resolved.toString();
          }
        } catch (_) {}
      }
    }
  }

  return normalizedBase;
}

/// Returns `true` when [resolvedUrl] points to a specific series page rather
/// than the extension's bare homepage ([baseUrl]).
bool isSeriesSpecificBrowserUrl(String? resolvedUrl, String? baseUrl) {
  final r = Uri.tryParse(resolvedUrl?.trim() ?? '');
  if (r == null || !r.hasScheme || r.host.isEmpty) return false;
  final normalizedBase = _normalizeBaseUrl(baseUrl);
  if (normalizedBase == null) {
    return (r.path.isNotEmpty && r.path != '/') ||
        r.hasQuery ||
        r.hasFragment;
  }
  final b = Uri.tryParse(normalizedBase);
  if (b == null) return false;
  final rPath = r.path.replaceAll(RegExp(r'/+$'), '');
  final bPath = b.path.replaceAll(RegExp(r'/+$'), '');
  return r.host.toLowerCase() != b.host.toLowerCase() ||
      rPath != bPath ||
      r.query != b.query ||
      r.fragment != b.fragment;
}

String? _normalizeAbsoluteWebUrl(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri.toString();
}

String? _normalizeBaseUrl(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return _normalizeAbsoluteWebUrl(trimmed);
  }
  if (trimmed.startsWith('//')) {
    return _normalizeAbsoluteWebUrl('https:$trimmed');
  }
  if (!trimmed.contains(' ') && trimmed.contains('.')) {
    return _normalizeAbsoluteWebUrl('https://$trimmed');
  }
  return null;
}

bool _isNonBrowsableSeriesId(String raw) {
  final lower = raw.toLowerCase();
  if (lower == '0' || lower == '?' || lower == '??') return true;
  if (lower.startsWith('local:') || lower.startsWith('local/')) return true;
  if (raw.startsWith('{') || raw.startsWith('[')) return true;
  if (lower.startsWith('javascript:') ||
      lower.startsWith('data:') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('anymex:')) {
    return true;
  }
  return false;
}
