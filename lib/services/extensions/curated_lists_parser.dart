import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:html/parser.dart' as html_parser;

const Set<String> _communityHosts = {
  't.me',
  'telegram.me',
  'discord.gg',
  'discord.com',
  'discordapp.com',
  'reddit.com',
  'old.reddit.com',
  'twitter.com',
  'x.com',
  'bsky.app',
  'github.com',
  'matrix.to',
  'fuckdm.ca',
  'rentry.org',
  'rentry.co',
};

const Set<String> _communityLabelTokens = {
  'telegram',
  'discord',
  'reddit',
  'subreddit',
  'matrix',
  'wiki',
  'downloader',
  'note',
  'domain index',
  'domains',
  'twitter',
  'bluesky',
};

bool isCommunityOrIndexLink(String label, String url) {
  final lowerLabel = label.trim().toLowerCase();
  if (_communityLabelTokens.any(
    (token) => lowerLabel == token || lowerLabel.contains(token),
  )) {
    return true;
  }
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  if (_communityHosts.contains(host)) return true;
  for (final communityHost in _communityHosts) {
    if (host.endsWith('.$communityHost')) return true;
  }
  return false;
}

String _cleanDisplayText(String raw) {
  return raw
      .replaceAll('\u2060', '')
      .replaceAll('\u200B', '')
      .replaceAll('\uFEFF', '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

String _slugify(String raw) {
  final cleaned = _cleanDisplayText(raw)
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  return cleaned.isEmpty ? 'site' : cleaned;
}

List<CuratedMirrorLink> _parseEverythingMoeAltLinks(
  String? raw, {
  required bool retired,
}) {
  if (raw == null || raw.trim().isEmpty) return const [];
  final results = <CuratedMirrorLink>[];
  final seenUrls = <String>{};
  for (final chunk in raw.split('#')) {
    final trimmed = chunk.trim();
    if (trimmed.isEmpty) continue;
    final parts = trimmed.split('<<');
    if (parts.length < 2) continue;
    final label = _cleanDisplayText(parts[0]);
    final url = parts.sublist(1).join('<<').trim();
    if (url.isEmpty || (!url.startsWith('http://') && !url.startsWith('https://'))) {
      continue;
    }
    final normUrl = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    if (!seenUrls.add(normUrl)) continue;
    results.add(
      CuratedMirrorLink(
        label: label.isEmpty ? Uri.tryParse(url)?.host ?? url : label,
        url: url,
        retired: retired,
        isCommunity: isCommunityOrIndexLink(label, url),
      ),
    );
  }
  return results;
}

/// Parses `https://everythingmoe.com/section/{manga|manhwa}` HTML together with
/// `https://everythingmoe.com/data/cache/main.json` and extracts entries matching
/// [filterTag] (default `'Raws'`), including active (`altlink`) and retired
/// (`ex-altlink`) mirrors.
List<CuratedSiteEntry> parseEverythingMoeSection({
  required String html,
  required Map<String, dynamic> mainJson,
  required CuratedSourceId sourceId,
  String filterTag = 'Raws',
}) {
  final document = html_parser.parse(html);
  final items = document.querySelectorAll('div.section-item');
  final targetFilter = filterTag.trim().toLowerCase();
  final results = <CuratedSiteEntry>[];
  final seenSlugs = <String>{};

  for (final item in items) {
    final rawFilter = item.attributes['data-filter'] ?? '';
    final filterTokens = rawFilter
        .split(',')
        .map((t) => t.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    if (targetFilter.isNotEmpty && !filterTokens.contains(targetFilter)) {
      continue;
    }

    final anchor = item.querySelector('a[data-link]') ?? item.querySelector('a');
    if (anchor == null) continue;
    final primaryUrl = (anchor.attributes['data-link'] ?? anchor.attributes['href'] ?? '').trim();
    if (primaryUrl.isEmpty ||
        (!primaryUrl.startsWith('http://') && !primaryUrl.startsWith('https://'))) {
      continue;
    }

    final href = anchor.attributes['href'] ?? '';
    final slugMatch = RegExp(r'/s/([^/?#]+)').firstMatch(href);
    final name = _cleanDisplayText(anchor.text);
    final slug = (slugMatch?.group(1) ?? _slugify(name)).trim();
    if (slug.isEmpty || !seenSlugs.add(slug)) continue;

    final iconUrl = anchor.querySelector('img')?.attributes['src']?.trim();
    final rank = int.tryParse(item.attributes['data-rank']?.trim() ?? '');
    final isNew = item.querySelector('.newtag') != null;

    final rawMeta = mainJson[slug];
    final meta = rawMeta is Map ? Map<String, dynamic>.from(rawMeta) : const <String, dynamic>{};

    final positives = (meta['positive']?.toString() ?? '')
        .split('#')
        .map(_cleanDisplayText)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final negatives = (meta['negative']?.toString() ?? '')
        .split('#')
        .map(_cleanDisplayText)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    final note = _cleanDisplayText(meta['info']?.toString() ?? '');

    final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    final activeMirrors = _parseEverythingMoeAltLinks(
      meta['altlink']?.toString(),
      retired: false,
    );
    final retiredMirrors = _parseEverythingMoeAltLinks(
      meta['ex-altlink']?.toString(),
      retired: true,
    );

    final mirrors = <CuratedMirrorLink>[];
    final seenUrls = <String>{primaryNorm};
    for (final m in [...activeMirrors, ...retiredMirrors]) {
      final norm = m.url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      if (seenUrls.add(norm)) {
        mirrors.add(m);
      }
    }

    results.add(
      CuratedSiteEntry(
        id: '${sourceId.id}:$slug',
        sourceId: sourceId,
        slug: slug,
        name: name.isEmpty ? slug : name,
        primaryUrl: primaryUrl,
        iconUrl: (iconUrl != null && iconUrl.isNotEmpty) ? iconUrl : null,
        rank: rank,
        isNew: isNew,
        note: note.isEmpty ? null : note,
        positives: positives,
        negatives: negatives,
        mirrors: mirrors,
      ),
    );
  }

  return results;
}

/// Parses the `# Manga` section from FMHY's `docs/reading.md`, keeping ONLY
/// starred (`⭐`) entries along with their numbered mirrors and Mirrors links.
List<CuratedSiteEntry> parseFmhyMangaMarkdown(String markdown) {
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  bool inMangaSection = false;
  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  final linkPattern = RegExp(r'\[([^\]]+)\]\((https?://[^)\s]+)\)');

  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (RegExp(r'^#{1,4}\s+').hasMatch(trimmed)) {
      final headingText = _cleanDisplayText(
        trimmed.replaceFirst(RegExp(r'^#{1,4}\s+'), '').replaceAll('▷', ''),
      ).toLowerCase();
      if (headingText == 'manga') {
        inMangaSection = true;
        continue;
      } else if (inMangaSection) {
        break;
      }
    }

    if (!inMangaSection) continue;
    if (!trimmed.startsWith('*') && !trimmed.startsWith('-')) continue;
    if (!trimmed.contains('⭐')) continue;

    final matches = linkPattern.allMatches(trimmed).toList();
    if (matches.isEmpty) continue;

    final first = matches.first;
    final primaryName = _cleanDisplayText(first.group(1) ?? '');
    final primaryUrl = (first.group(2) ?? '').trim();
    if (primaryName.isEmpty || primaryUrl.isEmpty) continue;

    final slug = _slugify(primaryName);
    final id = '${CuratedSourceId.fmhyMangaStars.id}:$slug';
    if (!seenIds.add(id)) continue;

    rank++;
    final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    final mirrors = <CuratedMirrorLink>[];
    final seenUrls = <String>{primaryNorm};

    for (final m in matches.skip(1)) {
      final label = _cleanDisplayText(m.group(1) ?? '');
      final url = (m.group(2) ?? '').trim();
      final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      if (url.isEmpty || !seenUrls.add(norm)) continue;
      final isMirrorPage = label.toLowerCase() == 'mirrors';
      final isCommunity = !isMirrorPage && isCommunityOrIndexLink(label, url);
      mirrors.add(
        CuratedMirrorLink(
          label: label.isEmpty ? (Uri.tryParse(url)?.host ?? url) : label,
          url: url,
          retired: false,
          isCommunity: isCommunity,
        ),
      );
    }

    // Extract inline note after " - " outside markdown links.
    final withoutLinks = trimmed.replaceAll(linkPattern, '');
    final dashIdx = withoutLinks.indexOf(' - ');
    String? note;
    if (dashIdx != -1) {
      final rawNote = _cleanDisplayText(
        withoutLinks
            .substring(dashIdx + 3)
            .replaceAll(RegExp(r'[/,*]+'), ' ')
            .trim(),
      );
      if (rawNote.isNotEmpty) note = rawNote;
    }

    entries.add(
      CuratedSiteEntry(
        id: id,
        sourceId: CuratedSourceId.fmhyMangaStars,
        slug: slug,
        name: primaryName,
        primaryUrl: primaryUrl,
        rank: rank,
        isStarred: true,
        note: note,
        mirrors: mirrors,
      ),
    );
  }

  return entries;
}

/// Fallback HTML parser for `https://fmhy.pages.dev/reading` (`#manga` section,
/// ONLY `<li class="starred">` entries).
List<CuratedSiteEntry> parseFmhyMangaHtml(String html) {
  final document = html_parser.parse(html);
  final heading = document.querySelector('#manga');
  if (heading == null) return const [];

  var cursor = heading.nextElementSibling;
  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  while (cursor != null) {
    final tag = cursor.localName?.toLowerCase() ?? '';
    if (tag == 'h1' || tag == 'h2' || tag == 'h3') {
      break;
    }
    if (tag == 'ul') {
      for (final li in cursor.querySelectorAll('li.starred')) {
        final anchors = li
            .querySelectorAll('a[href]')
            .where((a) {
              final href = a.attributes['href']?.trim() ?? '';
              return href.startsWith('http://') || href.startsWith('https://');
            })
            .toList();
        if (anchors.isEmpty) continue;

        final primaryAnchor = anchors.first;
        final primaryName = _cleanDisplayText(primaryAnchor.text);
        final primaryUrl = primaryAnchor.attributes['href']!.trim();
        if (primaryName.isEmpty) continue;

        final slug = _slugify(primaryName);
        final id = '${CuratedSourceId.fmhyMangaStars.id}:$slug';
        if (!seenIds.add(id)) continue;

        rank++;
        final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
        final mirrors = <CuratedMirrorLink>[];
        final seenUrls = <String>{primaryNorm};

        for (final a in anchors.skip(1)) {
          final url = a.attributes['href']!.trim();
          final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
          if (!seenUrls.add(norm)) continue;
          var label = _cleanDisplayText(a.text);
          if (label.isEmpty) {
            label = _cleanDisplayText(
              a.querySelector('[alt]')?.attributes['alt'] ??
                  Uri.tryParse(url)?.host ??
                  url,
            );
          }
          final isMirrorPage = label.toLowerCase() == 'mirrors';
          final isCommunity = !isMirrorPage && isCommunityOrIndexLink(label, url);
          mirrors.add(
            CuratedMirrorLink(
              label: label,
              url: url,
              retired: false,
              isCommunity: isCommunity,
            ),
          );
        }

        entries.add(
          CuratedSiteEntry(
            id: id,
            sourceId: CuratedSourceId.fmhyMangaStars,
            slug: slug,
            name: primaryName,
            primaryUrl: primaryUrl,
            rank: rank,
            isStarred: true,
            mirrors: mirrors,
          ),
        );
      }
    }
    cursor = cursor.nextElementSibling;
  }

  return entries;
}
