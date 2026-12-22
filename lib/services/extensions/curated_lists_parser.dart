import 'dart:convert';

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

bool _isMetaSiteIndexLine(String rawText) {
  final lower = rawText.toLowerCase();
  return rawText.contains('🌐') ||
      lower.contains('list of raw manga sites') ||
      lower.contains('list of manga sites');
}

/// Parses an FMHY markdown section matching [targetHeading] (normalized after
/// stripping `#` markers and `▷`, case-insensitive). When [starredOnly] is
/// false, all bulleted site entries in that section are included (skipping
/// meta-index lines such as "List of Raw Manga Sites").
List<CuratedSiteEntry> parseFmhySectionMarkdown({
  required String markdown,
  required String targetHeading,
  required CuratedSourceId sourceId,
  bool starredOnly = false,
}) {
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  final expected = _cleanDisplayText(targetHeading).toLowerCase();
  bool inSection = false;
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
      if (headingText == expected) {
        inSection = true;
        continue;
      } else if (inSection) {
        break;
      }
    }

    if (!inSection) continue;
    if (!trimmed.startsWith('*') && !trimmed.startsWith('-')) continue;
    if (starredOnly && !trimmed.contains('⭐')) continue;
    if (_isMetaSiteIndexLine(trimmed)) continue;

    final matches = linkPattern.allMatches(trimmed).toList();
    if (matches.isEmpty) continue;

    final first = matches.first;
    final primaryName = _cleanDisplayText(first.group(1) ?? '');
    final primaryUrl = (first.group(2) ?? '').trim();
    if (primaryName.isEmpty || primaryUrl.isEmpty) continue;

    final baseSlug = _slugify(primaryName);
    var slug = baseSlug;
    var id = '${sourceId.id}:$slug';
    if (!seenIds.add(id)) {
      final hostSlug = _slugify(Uri.tryParse(primaryUrl)?.host ?? primaryUrl);
      slug = '${baseSlug}_$hostSlug';
      id = '${sourceId.id}:$slug';
      if (!seenIds.add(id)) continue;
    }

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
        sourceId: sourceId,
        slug: slug,
        name: primaryName,
        primaryUrl: primaryUrl,
        rank: rank,
        isStarred: trimmed.contains('⭐'),
        note: note,
        mirrors: mirrors,
      ),
    );
  }

  return entries;
}

/// Fallback HTML parser for FMHY `non-english` sections (`#manga` and
/// `#reading-読書` / `#reading-%E8%AA%AD%E6%9B%B8`).
List<CuratedSiteEntry> parseFmhySectionHtml({
  required String html,
  required List<String> headingIds,
  required CuratedSourceId sourceId,
  bool starredOnly = false,
}) {
  final document = html_parser.parse(html);
  dynamic heading;
  for (final rawId in headingIds) {
    final decoded = Uri.decodeComponent(rawId);
    for (final candidate in document.querySelectorAll('h1, h2, h3, h4')) {
      final attrId = (candidate.attributes['id'] ?? '').trim();
      if (attrId == rawId ||
          attrId == decoded ||
          attrId.toLowerCase() == rawId.toLowerCase() ||
          attrId.toLowerCase() == decoded.toLowerCase()) {
        heading = candidate;
        break;
      }
    }
    if (heading != null) break;
  }
  if (heading == null) return const [];

  var cursor = heading.nextElementSibling;
  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  while (cursor != null) {
    final tag = (cursor.localName ?? '').toLowerCase();
    if (tag == 'h1' || tag == 'h2' || tag == 'h3') {
      break;
    }
    if (tag == 'ul') {
      final listItems = starredOnly
          ? cursor.querySelectorAll('li.starred')
          : cursor.querySelectorAll('li');
      for (final li in listItems) {
        final fullText = _cleanDisplayText(li.text ?? '');
        if (_isMetaSiteIndexLine(fullText)) continue;
        final anchors = (li.querySelectorAll('a[href]') as List)
            .where((a) {
              final href = (a.attributes['href'] ?? '').trim();
              return href.startsWith('http://') || href.startsWith('https://');
            })
            .toList();
        if (anchors.isEmpty) continue;

        final primaryAnchor = anchors.first;
        final primaryName = _cleanDisplayText(primaryAnchor.text ?? '');
        final primaryUrl = (primaryAnchor.attributes['href'] ?? '').trim();
        if (primaryName.isEmpty || primaryUrl.isEmpty) continue;

        final baseSlug = _slugify(primaryName);
        var slug = baseSlug;
        var id = '${sourceId.id}:$slug';
        if (!seenIds.add(id)) {
          final hostSlug = _slugify(Uri.tryParse(primaryUrl)?.host ?? primaryUrl);
          slug = '${baseSlug}_$hostSlug';
          id = '${sourceId.id}:$slug';
          if (!seenIds.add(id)) continue;
        }

        rank++;
        final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
        final mirrors = <CuratedMirrorLink>[];
        final seenUrls = <String>{primaryNorm};

        for (final a in anchors.skip(1)) {
          final url = (a.attributes['href'] ?? '').trim();
          final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
          if (url.isEmpty || !seenUrls.add(norm)) continue;
          var label = _cleanDisplayText(a.text ?? '');
          if (label.isEmpty) {
            label = Uri.tryParse(url)?.host ?? url;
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

        final dashIdx = fullText.indexOf(' - ');
        final note = dashIdx != -1 ? _cleanDisplayText(fullText.substring(dashIdx + 3)) : null;

        entries.add(
          CuratedSiteEntry(
            id: id,
            sourceId: sourceId,
            slug: slug,
            name: primaryName,
            primaryUrl: primaryUrl,
            rank: rank,
            isStarred: li.classes.contains('starred'),
            note: (note != null && note.isNotEmpty) ? note : null,
            mirrors: mirrors,
          ),
        );
      }
    }
    cursor = cursor.nextElementSibling;
  }

  return entries;
}

/// Parses `https://clarasguide.valeena.workers.dev/Guides/rawmangaz/` HTML.
/// Groups the `Manga-Zip Family` list into one primary entry with mirrors, and
/// emits all other site items prior to the `#credits` heading.
List<CuratedSiteEntry> parseClarasGuideRawMangazHtml(String html) {
  final document = html_parser.parse(html);
  final container = document.querySelector('main') ?? document.body;
  if (container == null) return const [];

  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;
  String? currentHeadingId;
  String? currentHeadingTitle;

  for (final child in container.children) {
    final tag = (child.localName ?? '').toLowerCase();
    if (tag == 'h2') {
      final idAttr = (child.attributes['id'] ?? '').toLowerCase();
      final text = _cleanDisplayText(child.text).toLowerCase();
      if (idAttr == 'credits' || text.contains('credits')) {
        break;
      }
      currentHeadingId = idAttr;
      currentHeadingTitle = _cleanDisplayText(child.text);
      continue;
    }
    if (tag == 'h3') {
      currentHeadingId = (child.attributes['id'] ?? '').toLowerCase();
      currentHeadingTitle = _cleanDisplayText(child.text);
      continue;
    }
    if (tag != 'ul') continue;

    final listItems = child.querySelectorAll('li');
    final isMangaZipFamily =
        currentHeadingId == 'manga-zip-family' ||
        (currentHeadingTitle?.toLowerCase().contains('manga-zip') ?? false);

    if (isMangaZipFamily && listItems.isNotEmpty) {
      final familyLinks = <({String name, String url})>[];
      final seenUrls = <String>{};
      for (final li in listItems) {
        final a = li.querySelector('a[href]');
        final url = a?.attributes['href']?.trim() ?? '';
        if (!url.startsWith('http://') && !url.startsWith('https://')) continue;
        final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
        if (!seenUrls.add(norm)) continue;
        final name = _cleanDisplayText(a?.text ?? '');
        familyLinks.add((name: name.isEmpty ? (Uri.tryParse(url)?.host ?? url) : name, url: url));
      }
      if (familyLinks.isNotEmpty) {
        final primary = familyLinks.first;
        const slug = 'manga_zip';
        final id = '${CuratedSourceId.clarasGuideRawMangaz.id}:$slug';
        if (seenIds.add(id)) {
          rank++;
          entries.add(
            CuratedSiteEntry(
              id: id,
              sourceId: CuratedSourceId.clarasGuideRawMangaz,
              slug: slug,
              name: 'Manga-Zip',
              primaryUrl: primary.url,
              rank: rank,
              note: currentHeadingTitle,
              mirrors: [
                for (final alt in familyLinks.skip(1))
                  CuratedMirrorLink(
                    label: alt.name,
                    url: alt.url,
                    retired: false,
                    isCommunity: isCommunityOrIndexLink(alt.name, alt.url),
                  ),
              ],
            ),
          );
        }
      }
      continue;
    }

    for (final li in listItems) {
      final anchors = li
          .querySelectorAll('a[href]')
          .where((a) {
            final href = a.attributes['href']?.trim() ?? '';
            return href.startsWith('http://') || href.startsWith('https://');
          })
          .toList();
      if (anchors.isEmpty) continue;

      final primaryAnchor = anchors.first;
      final primaryUrl = primaryAnchor.attributes['href']!.trim();
      var primaryName = _cleanDisplayText(primaryAnchor.text);
      if (primaryName.isEmpty) {
        primaryName = Uri.tryParse(primaryUrl)?.host ?? primaryUrl;
      }

      final baseSlug = _slugify(primaryName);
      var slug = baseSlug;
      var id = '${CuratedSourceId.clarasGuideRawMangaz.id}:$slug';
      if (!seenIds.add(id)) {
        final hostSlug = _slugify(Uri.tryParse(primaryUrl)?.host ?? primaryUrl);
        slug = '${baseSlug}_$hostSlug';
        id = '${CuratedSourceId.clarasGuideRawMangaz.id}:$slug';
        if (!seenIds.add(id)) continue;
      }

      rank++;
      final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      final seenUrls = <String>{primaryNorm};
      final mirrors = <CuratedMirrorLink>[];
      for (final a in anchors.skip(1)) {
        final url = a.attributes['href']!.trim();
        final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
        if (!seenUrls.add(norm)) continue;
        final label = _cleanDisplayText(a.text);
        mirrors.add(
          CuratedMirrorLink(
            label: label.isEmpty ? (Uri.tryParse(url)?.host ?? url) : label,
            url: url,
            retired: false,
            isCommunity: isCommunityOrIndexLink(label, url),
          ),
        );
      }

      entries.add(
        CuratedSiteEntry(
          id: id,
          sourceId: CuratedSourceId.clarasGuideRawMangaz,
          slug: slug,
          name: primaryName,
          primaryUrl: primaryUrl,
          rank: rank,
          note: currentHeadingTitle,
          mirrors: mirrors,
        ),
      );
    }
  }

  return entries;
}

/// Parses the `## Manga` section of `wotakumoe/Wotaku` `src/content/websites.md`,
/// collecting both `== Online` reader sites (with `[:alt:](url)` and
/// `==m:https://...==` mirrors) and `== Legal` manga/manhwa sites.
List<CuratedSiteEntry> parseWotakuMangaMarkdown(String markdown) {
  final lines = markdown.replaceAll('\r\n', '\n').split('\n');
  bool inMangaSection = false;
  String activeTab = '';
  bool inCollapsibleManhwa = false;
  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  final linkPattern = RegExp(r'\[([^\]]+)\]\((https?://[^)\s]+)\)');
  final mirrorTagPattern = RegExp(r'==m:(https?://[^\s=]+)==');

  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.startsWith('## ')) {
      final heading = _cleanDisplayText(trimmed.substring(3)).toLowerCase();
      if (heading == 'manga') {
        inMangaSection = true;
        activeTab = '';
        inCollapsibleManhwa = false;
        continue;
      } else if (inMangaSection) {
        break;
      }
    }
    if (!inMangaSection) continue;

    if (trimmed.startsWith('== ')) {
      activeTab = _cleanDisplayText(trimmed.substring(3)).toLowerCase();
      inCollapsibleManhwa = false;
      continue;
    }
    if (trimmed.startsWith('<collapsible')) {
      inCollapsibleManhwa = trimmed.toLowerCase().contains('manhwa');
      continue;
    }
    if (trimmed.startsWith('</collapsible>')) {
      inCollapsibleManhwa = false;
      continue;
    }

    if (activeTab != 'online' && activeTab != 'legal') continue;
    if (!trimmed.startsWith('|')) continue;
    if (trimmed.contains('|---') || trimmed.contains('| :---')) continue;

    final cells = trimmed
        .split('|')
        .map((c) => c.trim())
        .where((c) => c.isNotEmpty)
        .toList();
    if (cells.isEmpty) continue;

    // Locate the first table cell containing a markdown hyperlink.
    String? siteCell;
    for (final cell in cells) {
      if (linkPattern.hasMatch(cell)) {
        siteCell = cell;
        break;
      }
    }
    if (siteCell == null) continue;

    final matches = linkPattern.allMatches(siteCell).toList();
    if (matches.isEmpty) continue;

    final first = matches.first;
    final primaryName = _cleanDisplayText(
      (first.group(1) ?? '').replaceAll('**', ''),
    );
    final primaryUrl = (first.group(2) ?? '').trim();
    if (primaryName.isEmpty || primaryUrl.isEmpty) continue;

    final baseSlug = _slugify(primaryName);
    var slug = baseSlug;
    var id = '${CuratedSourceId.wotakuManga.id}:$slug';
    if (!seenIds.add(id)) {
      final hostSlug = _slugify(Uri.tryParse(primaryUrl)?.host ?? primaryUrl);
      slug = '${baseSlug}_$hostSlug';
      id = '${CuratedSourceId.wotakuManga.id}:$slug';
      if (!seenIds.add(id)) continue;
    }

    rank++;
    final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    final seenUrls = <String>{primaryNorm};
    final mirrors = <CuratedMirrorLink>[];

    for (final m in matches.skip(1)) {
      final rawLabel = _cleanDisplayText(m.group(1) ?? '');
      final url = (m.group(2) ?? '').trim();
      final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      if (url.isEmpty || !seenUrls.add(norm)) continue;
      final label = (rawLabel.isEmpty || rawLabel == ':alt:')
          ? 'Alternative'
          : rawLabel;
      mirrors.add(
        CuratedMirrorLink(
          label: label,
          url: url,
          retired: false,
          isCommunity: isCommunityOrIndexLink(label, url),
        ),
      );
    }

    for (final m in mirrorTagPattern.allMatches(siteCell)) {
      final url = (m.group(1) ?? '').trim();
      final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      if (url.isEmpty || !seenUrls.add(norm)) continue;
      mirrors.add(
        CuratedMirrorLink(
          label: 'Mirror',
          url: url,
          retired: false,
          isCommunity: isCommunityOrIndexLink('Mirror', url),
        ),
      );
    }

    String? note;
    if (activeTab == 'legal') {
      note = inCollapsibleManhwa ? 'Legal · Manhwa/hua' : 'Legal';
    }

    entries.add(
      CuratedSiteEntry(
        id: id,
        sourceId: CuratedSourceId.wotakuManga,
        slug: slug,
        name: primaryName,
        primaryUrl: primaryUrl,
        rank: rank,
        note: note,
        mirrors: mirrors,
      ),
    );
  }

  return entries;
}

/// Fallback HTML parser for `https://wotaku.wiki/websites#manga`.
List<CuratedSiteEntry> parseWotakuMangaHtml(String html) {
  final document = html_parser.parse(html);
  final heading = document.querySelector('#manga');
  if (heading == null) return const [];

  var cursor = heading.nextElementSibling;
  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  while (cursor != null) {
    final tag = (cursor.localName ?? '').toLowerCase();
    if (tag == 'h1' || tag == 'h2') break;

    for (final row in cursor.querySelectorAll('tbody tr')) {
      final firstCell = row.querySelector('td');
      if (firstCell == null) continue;
      final anchors = firstCell
          .querySelectorAll('a[href]')
          .where((a) {
            final href = a.attributes['href']?.trim() ?? '';
            return href.startsWith('http://') || href.startsWith('https://');
          })
          .toList();
      if (anchors.isEmpty) continue;

      final primaryAnchor = anchors.first;
      final primaryUrl = primaryAnchor.attributes['href']!.trim();
      var primaryName = _cleanDisplayText(primaryAnchor.text);
      if (primaryName.isEmpty) {
        primaryName = Uri.tryParse(primaryUrl)?.host ?? primaryUrl;
      }

      final baseSlug = _slugify(primaryName);
      var slug = baseSlug;
      var id = '${CuratedSourceId.wotakuManga.id}:$slug';
      if (!seenIds.add(id)) {
        final hostSlug = _slugify(Uri.tryParse(primaryUrl)?.host ?? primaryUrl);
        slug = '${baseSlug}_$hostSlug';
        id = '${CuratedSourceId.wotakuManga.id}:$slug';
        if (!seenIds.add(id)) continue;
      }

      rank++;
      final primaryNorm = primaryUrl.toLowerCase().replaceAll(RegExp(r'/+$'), '');
      final seenUrls = <String>{primaryNorm};
      final mirrors = <CuratedMirrorLink>[];
      for (final a in anchors.skip(1)) {
        final url = a.attributes['href']!.trim();
        final norm = url.toLowerCase().replaceAll(RegExp(r'/+$'), '');
        if (!seenUrls.add(norm)) continue;
        final tip = a.querySelector('[data-tip]')?.attributes['data-tip'] ??
            a.querySelector('[aria-label]')?.attributes['aria-label'];
        final label = _cleanDisplayText(a.text.isNotEmpty ? a.text : (tip ?? 'Alternative'));
        mirrors.add(
          CuratedMirrorLink(
            label: label.isEmpty ? 'Alternative' : label,
            url: url,
            retired: false,
            isCommunity: isCommunityOrIndexLink(label, url),
          ),
        );
      }

      entries.add(
        CuratedSiteEntry(
          id: id,
          sourceId: CuratedSourceId.wotakuManga,
          slug: slug,
          name: primaryName,
          primaryUrl: primaryUrl,
          rank: rank,
          mirrors: mirrors,
        ),
      );
    }

    cursor = cursor.nextElementSibling;
  }

  return entries;
}

/// Parses `https://justindex.cc/section/manga` Next.js RSC payload and extracts
/// active (non-graveyard) manga entries with their host and icon URLs.
List<CuratedSiteEntry> parseJustIndexMangaHtml(String html) {
  final pushPattern = RegExp(r'self\.__next_f\.push\(\[1,"((?:[^"\\]|\\.)*)"\]\)');
  final buffer = StringBuffer();
  for (final m in pushPattern.allMatches(html)) {
    final encoded = m.group(1);
    if (encoded == null) continue;
    try {
      buffer.write(jsonDecode('"$encoded"') as String);
    } catch (_) {
      buffer.write(encoded.replaceAll(r'\"', '"').replaceAll(r'\\', r'\'));
    }
  }
  final payload = buffer.isNotEmpty ? buffer.toString() : html;

  final entries = <CuratedSiteEntry>[];
  final seenIds = <String>{};
  int rank = 0;

  void addItem(Map<String, dynamic> item) {
    if (item['graveyard'] != null) return;
    final category = item['category_slug']?.toString().toLowerCase();
    if (category != null && category.isNotEmpty && category != 'manga') return;

    final name = _cleanDisplayText(item['name']?.toString() ?? '');
    final rawHost = (item['host']?.toString() ?? '').trim();
    if (name.isEmpty || rawHost.isEmpty) return;

    final primaryUrl = (rawHost.startsWith('http://') || rawHost.startsWith('https://'))
        ? rawHost
        : 'https://$rawHost';
    final slug = _slugify(item['slug']?.toString() ?? name);
    final id = '${CuratedSourceId.justIndexManga.id}:$slug';
    if (!seenIds.add(id)) return;

    rank++;
    final rawSlug = (item['slug']?.toString() ?? '').trim();
    final stamp = item['stamp']?.toString().trim();
    final iconUrl = rawSlug.isNotEmpty
        ? 'https://justindex.cc/api/icon/$rawSlug${(stamp != null && stamp.isNotEmpty) ? '?v=$stamp' : ''}'
        : null;
    final isOfficial = item['official'] == true;

    entries.add(
      CuratedSiteEntry(
        id: id,
        sourceId: CuratedSourceId.justIndexManga,
        slug: slug,
        name: name,
        primaryUrl: primaryUrl,
        iconUrl: iconUrl,
        rank: rank,
        note: isOfficial ? 'Official' : null,
      ),
    );
  }

  final keyPattern = RegExp(r'"entries":\[\{"id":');
  for (final match in keyPattern.allMatches(payload)) {
    final arrayStart = payload.indexOf('[', match.start);
    if (arrayStart < 0) continue;
    int depth = 0;
    bool inString = false;
    bool escaped = false;
    int arrayEnd = -1;
    for (int i = arrayStart; i < payload.length; i++) {
      final ch = payload.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x5B) {
        depth++;
      } else if (ch == 0x5D) {
        depth--;
        if (depth == 0) {
          arrayEnd = i;
          break;
        }
      }
    }
    if (arrayEnd <= arrayStart) continue;
    try {
      final decoded = jsonDecode(payload.substring(arrayStart, arrayEnd + 1));
      if (decoded is List) {
        for (final item in decoded.whereType<Map>()) {
          addItem(Map<String, dynamic>.from(item));
        }
      }
    } catch (_) {}
  }

  return entries;
}
