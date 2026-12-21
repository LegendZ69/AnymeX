import 'dart:io';

import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_native_reader_service.dart';
import 'package:anymex/services/koharu/koharu_settings_store.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/services/local_library/local_archive_service.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:archive/archive_io.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class KoharuSyncResult {
  const KoharuSyncResult({
    required this.outputPath,
    required this.pageCount,
    required this.asCbz,
  });

  final String outputPath;
  final int pageCount;
  final bool asCbz;
}

class KoharuImportResult {
  const KoharuImportResult({
    required this.importedCount,
    required this.skippedCount,
    required this.targetDirectory,
  });

  final int importedCount;
  final int skippedCount;
  final String targetDirectory;
}

/// Syncs translated Better Koharu `.khr` projects into AnymeX's local manga
/// library (`.cbz` or image directory) and imports external/watched exports.
class KoharuSyncService {
  const KoharuSyncService({
    this.reader = const KoharuNativeReaderService(),
  });

  final KoharuNativeReaderService reader;

  Future<String> resolveOutputDirectory(KoharuSettings settings) async {
    switch (settings.outputDestination) {
      case KoharuOutputDestination.defaultLocalLibrary:
        return LocalLibraryPaths.resolveTypeSubfolder(ItemType.manga);
      case KoharuOutputDestination.dedicatedLocalFolder:
        final root = await KoharuSettingsStore.resolveAnymexRootDir();
        final dir = p.join(root.path, 'koharu_translated');
        await _ensureRegisteredCustomMangaFolder(dir);
        return dir;
      case KoharuOutputDestination.customFolder:
        final custom = settings.customOutputDirectory.trim();
        if (custom.isNotEmpty) {
          await _ensureRegisteredCustomMangaFolder(custom);
          return custom;
        }
        return LocalLibraryPaths.resolveTypeSubfolder(ItemType.manga);
    }
  }

  Future<void> _ensureRegisteredCustomMangaFolder(String folderPath) async {
    await Directory(folderPath).create(recursive: true);
    final norm = p.normalize(folderPath);
    final existing = LocalLibraryPaths.getCustomFolders(ItemType.manga);
    if (!existing.map(p.normalize).contains(norm)) {
      LocalLibraryPaths.setCustomFolders(ItemType.manga, [...existing, norm]);
      if (Get.isRegistered<LocalLibraryController>()) {
        final ctrl = LocalLibraryController.to;
        if (!ctrl.customMangaFolders.map(p.normalize).contains(norm)) {
          ctrl.customMangaFolders.add(norm);
        }
      }
    }
  }

  Future<KoharuSyncResult> syncProjectToLocalLibrary({
    required KoharuProjectInfo project,
    required KoharuSettings settings,
    required List<String> fallbackFonts,
    void Function(int done, int total)? onProgress,
    KoharuTransferCancellationToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final pagePaths = await reader.materializeProjectPages(
      projectPath: project.path,
      fallbackFonts: fallbackFonts,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    cancelToken?.throwIfCancelled();
    if (pagePaths.isEmpty) {
      throw StateError('No pages found in Koharu project "${project.name}".');
    }

    final targetRoot = await resolveOutputDirectory(settings);
    await Directory(targetRoot).create(recursive: true);
    final safeName = KoharuMatcher.sanitizeKoharuProjectName(project.name);

    String outputPath;
    if (settings.exportAsCbz) {
      outputPath = p.join(targetRoot, '$safeName.cbz');
      final tmpCbz = File('$outputPath.tmp');
      final archive = Archive();
      for (var i = 0; i < pagePaths.length; i++) {
        cancelToken?.throwIfCancelled();
        final srcFile = File(pagePaths[i]);
        var bytes = await srcFile.readAsBytes();
        var ext = p.extension(srcFile.path).toLowerCase();
        if (ext.isEmpty) ext = '.png';

        if (settings.exportImageFormat == KoharuExportImageFormat.jpeg &&
            ext != '.jpg' &&
            ext != '.jpeg') {
          final decoded = img.decodeImage(bytes);
          if (decoded != null) {
            bytes = img.encodeJpg(decoded, quality: 92);
            ext = '.jpg';
          }
        }
        final entryName = '${(i + 1).toString().padLeft(4, '0')}$ext';
        final entry = ArchiveFile.noCompress(entryName, bytes.length, bytes);
        archive.addFile(entry);
      }
      final encoded = ZipEncoder().encode(archive);
      cancelToken?.throwIfCancelled();
      await tmpCbz.writeAsBytes(encoded, flush: true);
      await tmpCbz.rename(outputPath);
    } else {
      final mangaDir = Directory(p.join(targetRoot, safeName));
      final chapDir = Directory(p.join(mangaDir.path, 'Chapter 1'));
      await chapDir.create(recursive: true);
      for (var i = 0; i < pagePaths.length; i++) {
        cancelToken?.throwIfCancelled();
        final srcFile = File(pagePaths[i]);
        var bytes = await srcFile.readAsBytes();
        var ext = p.extension(srcFile.path).toLowerCase();
        if (ext.isEmpty) ext = '.png';
        if (settings.exportImageFormat == KoharuExportImageFormat.jpeg &&
            ext != '.jpg' &&
            ext != '.jpeg') {
          final decoded = img.decodeImage(bytes);
          if (decoded != null) {
            bytes = img.encodeJpg(decoded, quality: 92);
            ext = '.jpg';
          }
        }
        final destFile = File(
          p.join(chapDir.path, '${(i + 1).toString().padLeft(4, '0')}$ext'),
        );
        await destFile.writeAsBytes(bytes, flush: true);
      }
      outputPath = mangaDir.path;
    }

    if (Get.isRegistered<LocalLibraryController>()) {
      await LocalLibraryController.to.scanType(ItemType.manga);
    }

    return KoharuSyncResult(
      outputPath: outputPath,
      pageCount: pagePaths.length,
      asCbz: settings.exportAsCbz,
    );
  }

  /// Imports a single `.cbz`/`.zip` archive or a folder of archives/image folders
  /// into AnymeX's configured local manga output directory.
  Future<KoharuImportResult> importExportsFromPath({
    required String sourcePath,
    required KoharuSettings settings,
  }) async {
    final targetRoot = await resolveOutputDirectory(settings);
    await Directory(targetRoot).create(recursive: true);

    var imported = 0;
    var skipped = 0;

    final file = File(sourcePath);
    if (await file.exists()) {
      if (LocalArchiveService.isMangaArchive(file.path)) {
        final copied = await _copyIfChanged(
          file,
          File(p.join(targetRoot, p.basename(file.path))),
        );
        if (copied) {
          imported++;
        } else {
          skipped++;
        }
      }
    } else {
      final dir = Directory(sourcePath);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          final base = p.basename(entity.path);
          if (base.startsWith('.')) continue;
          if (entity is File && LocalArchiveService.isMangaArchive(entity.path)) {
            final copied = await _copyIfChanged(
              entity,
              File(p.join(targetRoot, base)),
            );
            if (copied) {
              imported++;
            } else {
              skipped++;
            }
          } else if (entity is Directory) {
            final images =
                LocalArchiveService.listSortedImagesInDirectory(entity.path);
            if (images.isNotEmpty) {
              final destDir = Directory(p.join(targetRoot, base));
              await destDir.create(recursive: true);
              var anyChanged = false;
              for (final imgPath in images) {
                final copied = await _copyIfChanged(
                  File(imgPath),
                  File(p.join(destDir.path, p.basename(imgPath))),
                );
                if (copied) anyChanged = true;
              }
              if (anyChanged) {
                imported++;
              } else {
                skipped++;
              }
            }
          }
        }
      }
    }

    if (imported > 0 && Get.isRegistered<LocalLibraryController>()) {
      await LocalLibraryController.to.scanType(ItemType.manga);
    }

    return KoharuImportResult(
      importedCount: imported,
      skippedCount: skipped,
      targetDirectory: targetRoot,
    );
  }

  Future<bool> _copyIfChanged(File src, File dest) async {
    if (await dest.exists()) {
      final srcStat = await src.stat();
      final destStat = await dest.stat();
      if (srcStat.size == destStat.size &&
          !srcStat.modified.isAfter(destStat.modified)) {
        return false;
      }
    }
    await src.copy(dest.path);
    return true;
  }
}
