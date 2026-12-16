import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/services/koharu/koharu_models.dart';

String koharuMediaKey(String mediaId, String title) {
  final cleanId = mediaId.trim();
  if (cleanId.isNotEmpty) return 'media:$cleanId';
  return 'title:${title.trim()}';
}

String koharuOfflineMediaKey(OfflineMedia media) {
  final id = (media.mediaId ?? '').trim();
  if (id.isNotEmpty) return 'media:$id';
  return 'title:${media.displayTitle.trim()}';
}

String koharuChapterKey(String mangaTitle, Chapter chapter) {
  final link = (chapter.link ?? chapter.localPath ?? '').trim();
  if (link.isNotEmpty) return 'chap:$link';
  return 'chap_name:${mangaTitle.trim()}::${(chapter.title ?? chapter.formattedNumber).trim()}';
}

class KoharuMatcher {
  const KoharuMatcher();

  static final RegExp _galleryIdRegex = RegExp(
    r'\b(nhentai|eh|exhentai|hitomi|pixiv)[-_ ]?(\d{4,})\b',
    caseSensitive: false,
  );

  KoharuProjectInfo? matchProjectForMedia(
    Media media,
    List<KoharuProjectInfo> projects,
    KoharuSettings settings,
  ) {
    if (projects.isEmpty) return null;

    final key = koharuMediaKey(media.id, media.title);
    final explicit = settings.mangaProjectLinks[key];
    if (explicit != null && explicit.isNotEmpty) {
      final linked = _findByExactOrFoldedName(projects, explicit);
      if (linked != null) return linked;
    }

    for (final candidate in [media.title, media.romajiTitle]) {
      final trimmed = candidate.trim();
      if (trimmed.isEmpty || trimmed == '?') continue;
      final matched = matchProjectByTitle(trimmed, projects);
      if (matched != null) return matched;
    }
    return null;
  }

  KoharuProjectInfo? matchProjectForOfflineMedia(
    OfflineMedia media,
    List<KoharuProjectInfo> projects,
    KoharuSettings settings,
  ) {
    if (projects.isEmpty) return null;

    final key = koharuOfflineMediaKey(media);
    final explicit = settings.mangaProjectLinks[key];
    if (explicit != null && explicit.isNotEmpty) {
      final linked = _findByExactOrFoldedName(projects, explicit);
      if (linked != null) return linked;
    }

    for (final candidate in [
      media.displayTitle,
      media.name ?? '',
      media.english ?? '',
      media.jname ?? '',
      media.japanese ?? '',
    ]) {
      final trimmed = candidate.trim();
      if (trimmed.isEmpty || trimmed == '?') continue;
      final matched = matchProjectByTitle(trimmed, projects);
      if (matched != null) return matched;
    }
    return null;
  }

  KoharuProjectInfo? matchProjectForChapter(
    String mangaTitle,
    Chapter chapter,
    List<KoharuProjectInfo> projects,
    KoharuSettings settings,
  ) {
    if (projects.isEmpty) return null;

    final explicit =
        settings.chapterProjectLinks[koharuChapterKey(mangaTitle, chapter)];
    if (explicit != null && explicit.isNotEmpty) {
      final linked = _findByExactOrFoldedName(projects, explicit);
      if (linked != null) return linked;
    }

    final chapName = (chapter.title ?? '').trim();
    final base = mangaTitle.trim();
    if (base.isEmpty || chapName.isEmpty) return null;

    final combined = '$base - $chapName';
    final exactCombined = _findByExactOrFoldedName(projects, combined);
    if (exactCombined != null) return exactCombined;

    final normCombined = normalizeTitle(combined);
    if (normCombined.length >= 6) {
      for (final proj in projects) {
        if (normalizeTitle(proj.name) == normCombined) return proj;
      }
    }
    return null;
  }

  KoharuProjectInfo? matchProjectByTitle(
    String title,
    List<KoharuProjectInfo> projects,
  ) {
    final cleanedTitle = stripTranslatedSuffix(title);
    final exact = _findByExactOrFoldedName(projects, title) ??
        _findByExactOrFoldedName(projects, cleanedTitle);
    if (exact != null) return exact;

    final targetGalleryId = extractGalleryId(title);
    if (targetGalleryId != null) {
      for (final proj in projects) {
        if (extractGalleryId(proj.name) == targetGalleryId) {
          return proj;
        }
      }
    }

    final normTitle = normalizeTitle(cleanedTitle);
    if (normTitle.length < 3) return null;

    KoharuProjectInfo? bestPrefix;
    var bestScore = 0;

    for (final proj in projects) {
      final normProj = normalizeTitle(proj.name);
      if (normProj.isEmpty) continue;
      if (normProj == normTitle) return proj;

      final shorter =
          normTitle.length < normProj.length ? normTitle : normProj;
      final longer = normTitle.length < normProj.length ? normProj : normTitle;
      if (shorter.length >= 18 && longer.startsWith(shorter)) {
        if (shorter.length > bestScore) {
          bestScore = shorter.length;
          bestPrefix = proj;
        }
      }
    }

    return bestPrefix;
  }

  List<OfflineMedia> matchOfflineMangasForProject(
    KoharuProjectInfo project,
    List<OfflineMedia> mangas,
    KoharuSettings settings,
  ) {
    final matches = <OfflineMedia>[];
    final seenIds = <String>{};

    for (final manga in mangas) {
      final key = koharuOfflineMediaKey(manga);
      final explicit = settings.mangaProjectLinks[key];
      if (explicit != null && fold(explicit) == fold(project.name)) {
        if (seenIds.add(key)) matches.add(manga);
      }
    }

    for (final manga in mangas) {
      final key = koharuOfflineMediaKey(manga);
      if (seenIds.contains(key)) continue;
      final matched = matchProjectForOfflineMedia(manga, [project], settings);
      if (matched != null && matched.path == project.path) {
        if (seenIds.add(key)) matches.add(manga);
      }
    }

    return matches;
  }

  String suggestProjectName(String mangaTitle, {Chapter? chapter}) {
    final base = mangaTitle.trim().isEmpty ? 'Untitled' : mangaTitle.trim();
    final chapTitle = (chapter?.title ?? '').trim();
    final raw = chapTitle.isEmpty ? base : '$base - $chapTitle';
    return sanitizeKoharuProjectName(raw);
  }

  static String sanitizeKoharuProjectName(String raw) {
    var s = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    s = s.replaceAll(RegExp(r'[.\s]+$'), '');
    if (s.length > 120) {
      s = s.substring(0, 120).trimRight().replaceAll(RegExp(r'[.\s]+$'), '');
    }
    return s.isEmpty ? 'Untitled' : s;
  }

  static String? extractGalleryId(String text) {
    final match = _galleryIdRegex.firstMatch(text);
    if (match == null) return null;
    return '${match.group(1)!.toLowerCase()}-${match.group(2)!}';
  }

  static String stripTranslatedSuffix(String title) {
    return title
        .replaceAll(
          RegExp(r'\s*[\(\[](koharu|translated|en)[\)\]]\s*$',
              caseSensitive: false),
          '',
        )
        .trim();
  }

  static String normalizeTitle(String input) {
    return fold(input)
        .replaceAll(
          RegExp(r'[\s_\-–—~～・:：;；!！?？,，.。/／\\|｜"“”‘’' "'" r']'),
          '',
        )
        .replaceAll(RegExp(r'[\(\)（）\[\]【】『』「」]'), '');
  }

  static String fold(String s) {
    return s
        .replaceAll(
          RegExp(r'[\u0300-\u036f\u3099\u309a\u200b\u200c\u200d\ufeff]'),
          '',
        )
        .toLowerCase()
        .trim();
  }

  static KoharuProjectInfo? _findByExactOrFoldedName(
    List<KoharuProjectInfo> projects,
    String targetName,
  ) {
    final folded = fold(targetName);
    for (final p in projects) {
      if (p.name == targetName || fold(p.name) == folded) {
        return p;
      }
    }
    return null;
  }
}
