import 'dart:io';
import 'dart:typed_data';

import 'package:anymex/controllers/service_handler/service_handler.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_font_loader.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_page_renderer.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Materializes `.khr` / `.khrproj` pages into an epoch-cached temporary directory
/// so Better AnymeX's native manga reader can display Koharu translations (and
/// toggle live between Original and Translated) without exporting first.
class KoharuNativeReaderService {
  const KoharuNativeReaderService({
    this.native = const KoharuNativeBridge(),
    this.renderer = const KoharuPageRenderer(),
  });

  final KoharuNativeBridge native;
  final KoharuPageRenderer renderer;

  static const String koharuSourceName = 'koharu';
  static const String rendererCacheVersion = 'v3';

  static bool isKoharuProjectPath(String? path) {
    if (path == null || path.trim().isEmpty) return false;
    final lower = path.toLowerCase();
    return lower.endsWith('.khr') || lower.endsWith('.khrproj');
  }

  /// Auto-migrates missing legacy `.khrproj` paths to sibling `.khr` if present.
  static String resolveExistingProjectPath(String rawPath) {
    if (File(rawPath).existsSync() || Directory(rawPath).existsSync()) {
      return rawPath;
    }
    if (rawPath.toLowerCase().endsWith('.khrproj')) {
      final migrated = rawPath.substring(0, rawPath.length - 4);
      if (File(migrated).existsSync()) return migrated;
    }
    return rawPath;
  }

  static String detectImageExtension(Uint8List bytes) {
    if (bytes.length >= 4) {
      if (bytes[0] == 0x89 &&
          bytes[1] == 0x50 &&
          bytes[2] == 0x4E &&
          bytes[3] == 0x47) {
        return '.png';
      }
      if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
        return '.jpg';
      }
      if (bytes.length >= 12 &&
          bytes[0] == 0x52 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46 &&
          bytes[3] == 0x46 &&
          bytes[8] == 0x57 &&
          bytes[9] == 0x45 &&
          bytes[10] == 0x42 &&
          bytes[11] == 0x50) {
        return '.webp';
      }
    }
    return '.png';
  }

  Future<Directory> _projectCacheDir(String documentId, {bool original = false}) async {
    final temp = await getTemporaryDirectory();
    final safeDocId = documentId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return Directory(
      p.join(
        temp.path,
        original ? 'anymex_koharu_originals' : 'anymex_koharu_pages',
        safeDocId,
      ),
    );
  }

  static Future<String> _fontsKey(List<String> fonts) async {
    final joined =
        fonts.map((f) => f.trim()).where((f) => f.isNotEmpty).join(',');
    final fontFilesSig = await KoharuFontLoader.cachedFontFilesSignature(fonts);
    final payload = '$rendererCacheVersion|$joined|$fontFilesSig';
    var hash = 0x811c9dc5;
    for (final unit in payload.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return '${rendererCacheVersion}_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  static String _cachedPageFileName(
    KoharuPageOverview page,
    String fontsKey,
    String ext,
  ) {
    final idx = page.index.toString().padLeft(4, '0');
    final safeId = page.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return '${idx}_${safeId}_e${page.epoch}_$fontsKey$ext';
  }

  static bool _canUseRawBlob(KoharuPageOverview page) {
    return !page.hasInpainting &&
        !page.hasTranslation &&
        page.sourceBlobPath != null &&
        File(page.sourceBlobPath!).existsSync();
  }

  Future<List<String>> materializeProjectPages({
    required String projectPath,
    required List<String> fallbackFonts,
    bool showOriginal = false,
    void Function(int done, int total)? onProgress,
    KoharuTransferCancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final resolvedPath = resolveExistingProjectPath(projectPath);
    final project = await native.inspectProject(resolvedPath);
    cancelToken?.throwIfCancelled();
    if (project.pages.isEmpty) return const [];

    final cacheDir =
        await _projectCacheDir(project.documentId, original: showOriginal);
    await cacheDir.create(recursive: true);
    final fontsKey = showOriginal ? 'orig' : await _fontsKey(fallbackFonts);
    final total = project.pages.length;
    final paths = <String>[];

    for (var i = 0; i < total; i++) {
      cancelToken?.throwIfCancelled();
      final page = project.pages[i];
      if ((showOriginal || _canUseRawBlob(page)) &&
          page.sourceBlobPath != null &&
          File(page.sourceBlobPath!).existsSync()) {
        paths.add(page.sourceBlobPath!);
        onProgress?.call(i + 1, total);
        continue;
      }

      String? hitPath;
      for (final ext in const ['.png', '.jpg', '.webp']) {
        final candidate = File(
          p.join(cacheDir.path, _cachedPageFileName(page, fontsKey, ext)),
        );
        if (await candidate.exists() && await candidate.length() > 0) {
          hitPath = candidate.path;
          break;
        }
      }
      if (hitPath != null) {
        paths.add(hitPath);
        onProgress?.call(i + 1, total);
        continue;
      }

      if (showOriginal) {
        final rawBytes = await native.compositePageRaster(
          project.path,
          i,
          includeOverlays: false,
        );
        final ext = detectImageExtension(rawBytes);
        final outPath = p.join(
          cacheDir.path,
          _cachedPageFileName(page, fontsKey, ext),
        );
        final tmp = File('$outPath.tmp');
        await tmp.writeAsBytes(rawBytes, flush: true);
        await tmp.rename(outPath);
        paths.add(outPath);
        onProgress?.call(i + 1, total);
        continue;
      }

      final scene = await native.getPageScene(project.path, i);
      final rasterBytes = await native.compositePageRaster(
        project.path,
        i,
        includeOverlays: true,
      );
      final hasVisibleTranslatedText = scene.textLayers.any(
        (t) => t.visible && t.opacity > 0 && t.hasTranslation,
      );

      final pageBytes = hasVisibleTranslatedText
          ? await renderer.flattenPageToPngBytes(
              baseRasterBytes: rasterBytes,
              scene: scene,
              fallbackFonts: fallbackFonts,
            )
          : rasterBytes;

      final ext = hasVisibleTranslatedText
          ? '.png'
          : detectImageExtension(pageBytes);
      final outPath = p.join(
        cacheDir.path,
        _cachedPageFileName(page, fontsKey, ext),
      );
      final tmp = File('$outPath.tmp');
      await tmp.writeAsBytes(pageBytes, flush: true);
      await tmp.rename(outPath);
      paths.add(outPath);
      onProgress?.call(i + 1, total);
    }

    return paths;
  }

  /// Clears all cached rendered Koharu pages on disk.
  Future<void> clearRenderCache() async {
    final temp = await getTemporaryDirectory();
    for (final name in const ['anymex_koharu_pages', 'anymex_koharu_originals']) {
      final dir = Directory(p.join(temp.path, name));
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
  }

  /// Builds a lightweight AnymeX [Media] + [Chapter] pair pointing directly at
  /// [project] so `ReadingPage` can open it natively.
  ({Media media, Chapter chapter}) buildReaderTarget(
    KoharuProjectInfo project, {
    int? initialPage1Based,
  }) {
    final poster = project.coverBlobPath != null &&
            File(project.coverBlobPath!).existsSync()
        ? project.coverBlobPath!
        : '';
    final media = Media(
      id: 'koharu::${project.documentId}',
      title: project.name,
      romajiTitle: project.name,
      poster: poster,
      cover: poster,
      serviceType: ServicesType.extensions,
      mediaType: ItemType.manga,
    );
    final chapter = Chapter(
      link: 'koharu://${project.path}',
      title: '${project.name} (Koharu)',
      number: 1,
      pageNumber: initialPage1Based ?? 1,
      totalPages: project.pageCount,
      sourceName: koharuSourceName,
      localPath: project.path,
    );
    return (media: media, chapter: chapter);
  }
}
