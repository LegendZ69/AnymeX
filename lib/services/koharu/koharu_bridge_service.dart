import 'dart:io';
import 'dart:typed_data';

import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_native_reader_service.dart';
import 'package:anymex/services/local_library/local_archive_service.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex/utils/image_header_inspector.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart' as file_reveal;
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class KoharuSendResult {
  const KoharuSendResult({
    required this.projectPath,
    required this.projectName,
    required this.addedPages,
    required this.skippedDuplicates,
    required this.totalPages,
    required this.createdNew,
  });

  final String projectPath;
  final String projectName;
  final int addedPages;
  final int skippedDuplicates;
  final int totalPages;
  final bool createdNew;
}

class KoharuBridgeService {
  const KoharuBridgeService({
    this.native = const KoharuNativeBridge(),
  });

  final KoharuNativeBridge native;

  Future<KoharuSendResult> sendChaptersToKoharu({
    required String mangaTitle,
    required List<Chapter> chapters,
    required String projectName,
    required KoharuSettings settings,
    required bool skipDuplicates,
    bool appendIfExists = true,
    Source? remoteSource,
    void Function(int done, int total, String status)? onProgress,
  }) async {
    final projectsDir = settings.resolvedProjectsDirectory;
    if (projectsDir.isEmpty) {
      throw const KoharuFfiException(
        'Better Koharu projects directory is not configured.',
      );
    }
    await Directory(projectsDir).create(recursive: true);

    final sanitized = KoharuMatcher.sanitizeKoharuProjectName(projectName);
    final projectPath = p.join(projectsDir, '$sanitized.khr');
    final multiChapter = chapters.length > 1;
    final pages = <({String label, String filePath})>[];
    final tempDirs = <Directory>[];

    try {
      for (var cIdx = 0; cIdx < chapters.length; cIdx++) {
        final chapter = chapters[cIdx];
        final chapLabel =
            (chapter.title ?? 'Ch ${chapter.formattedNumber}').trim();
        onProgress?.call(cIdx, chapters.length, 'Gathering $chapLabel...');

        final localPath = (chapter.localPath != null &&
                chapter.localPath!.trim().isNotEmpty)
            ? chapter.localPath!.trim()
            : file_reveal.resolveChapterLocalPathSync(
                chapter: chapter,
                extName: remoteSource?.name ?? chapter.sourceName,
                mediaTitle: mangaTitle,
              );
        if (localPath != null && localPath.isNotEmpty) {
          if (Directory(localPath).existsSync()) {
            final files =
                LocalArchiveService.listSortedImagesInDirectory(localPath);
            for (var i = 0; i < files.length; i++) {
              final f = files[i];
              final label = multiChapter
                  ? '$chapLabel - ${p.basename(f)}'
                  : p.basename(f);
              pages.add((label: label, filePath: f));
            }
            continue;
          }
          if (File(localPath).existsSync() &&
              LocalArchiveService.isMangaArchive(localPath)) {
            final extracted =
                await LocalArchiveService.extractMangaArchiveToTemp(localPath);
            for (final f in extracted) {
              final label = multiChapter
                  ? '$chapLabel - ${p.basename(f)}'
                  : p.basename(f);
              pages.add((label: label, filePath: f));
            }
            continue;
          }
        }

        // Remote chapter: fetch page URLs and download to temp dir
        if (chapter.link != null &&
            chapter.link!.isNotEmpty &&
            remoteSource != null) {
          if (Get.isRegistered<NetworkManager>()) {
            await Get.find<NetworkManager>()
                .syncWebViewCookiesForUrl(remoteSource.baseUrl);
          }
          final remotePages = await remoteSource.methods.getPageList(
            DEpisode(
              episodeNumber: chapter.number?.toString() ?? '1',
              name: chapter.title,
              url: chapter.link!,
            ),
          );
          if (remotePages.isNotEmpty) {
            final tmpRoot = await getTemporaryDirectory();
            final dlDir = await Directory(
              p.join(
                tmpRoot.path,
                'anymex_koharu_send_${DateTime.now().millisecondsSinceEpoch}_$cIdx',
              ),
            ).create(recursive: true);
            tempDirs.add(dlDir);

            final client = http.Client();
            try {
              for (var i = 0; i < remotePages.length; i++) {
                final pageUrl = remotePages[i];
                onProgress?.call(
                  i + 1,
                  remotePages.length,
                  'Downloading page ${i + 1}/${remotePages.length}...',
                );
                final res = await client
                    .get(
                      Uri.parse(pageUrl.url),
                      headers: getPageImageHeaders(
                        pageUrl.headers,
                        remoteSource.baseUrl,
                        pageUrl.url,
                      ),
                    )
                    .timeout(const Duration(seconds: 60));
                if (res.statusCode != 200 ||
                    res.bodyBytes.isEmpty ||
                    ImageHeaderInspector.looksLikeNonImagePayload(
                      res.bodyBytes,
                      contentType: res.headers['content-type'],
                    )) {
                  continue;
                }
                final ext =
                    KoharuNativeReaderService.detectImageExtension(res.bodyBytes);
                final num = (i + 1).toString().padLeft(4, '0');
                final fileName = 'page_$num$ext';
                final file = File(p.join(dlDir.path, fileName));
                await file.writeAsBytes(res.bodyBytes, flush: true);
                final label = multiChapter ? '$chapLabel - $fileName' : fileName;
                pages.add((label: label, filePath: file.path));
              }
            } finally {
              client.close();
            }
          }
        }
      }

      if (pages.isEmpty) {
        throw const KoharuFfiException(
          'No readable manga pages were found in the selected chapter(s).',
        );
      }

      onProgress?.call(pages.length, pages.length, 'Writing .khr project...');
      final res = await native.createOrAppendProject(
        projectPath: projectPath,
        pages: pages,
        appendIfExists: appendIfExists,
        skipDuplicates: skipDuplicates,
      );

      return KoharuSendResult(
        projectPath: res.projectPath,
        projectName: sanitized,
        addedPages: res.addedPages,
        skippedDuplicates: res.skippedDuplicates,
        totalPages: res.totalPages,
        createdNew: res.created,
      );
    } finally {
      for (final d in tempDirs) {
        try {
          if (await d.exists()) await d.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Future<KoharuSendResult> sendSinglePageBytesToKoharu({
    required Uint8List imageBytes,
    required String pageLabel,
    required String projectName,
    required KoharuSettings settings,
    required bool skipDuplicates,
  }) async {
    final projectsDir = settings.resolvedProjectsDirectory;
    if (projectsDir.isEmpty) {
      throw const KoharuFfiException(
        'Better Koharu projects directory is not configured.',
      );
    }
    await Directory(projectsDir).create(recursive: true);

    final tmpRoot = await getTemporaryDirectory();
    final ext = KoharuNativeReaderService.detectImageExtension(imageBytes);
    final tmpFile = File(
      p.join(
        tmpRoot.path,
        'anymex_koharu_page_${DateTime.now().millisecondsSinceEpoch}$ext',
      ),
    );
    await tmpFile.writeAsBytes(imageBytes, flush: true);

    try {
      final sanitized = KoharuMatcher.sanitizeKoharuProjectName(projectName);
      final projectPath = p.join(projectsDir, '$sanitized.khr');
      final res = await native.createOrAppendProject(
        projectPath: projectPath,
        pages: [(label: pageLabel, filePath: tmpFile.path)],
        appendIfExists: true,
        skipDuplicates: skipDuplicates,
      );
      return KoharuSendResult(
        projectPath: res.projectPath,
        projectName: sanitized,
        addedPages: res.addedPages,
        skippedDuplicates: res.skippedDuplicates,
        totalPages: res.totalPages,
        createdNew: res.created,
      );
    } finally {
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (_) {}
    }
  }

  /// Launches or focuses Better Koharu, optionally opening a specific `.khr` project.
  Future<bool> launchKoharu(
    KoharuSettings settings, {
    String? projectPath,
  }) async {
    try {
      final appPath = settings.resolvedKoharuAppPath;
      if (Platform.isMacOS) {
        if (appPath.isNotEmpty && Directory(appPath).existsSync()) {
          final args = <String>[
            '-a',
            appPath,
            if (projectPath != null && projectPath.isNotEmpty) projectPath,
          ];
          final res = await Process.run('/usr/bin/open', args);
          return res.exitCode == 0;
        }
        if (projectPath != null && projectPath.isNotEmpty) {
          final res = await Process.run('/usr/bin/open', [projectPath]);
          return res.exitCode == 0;
        }
        return false;
      }
      if ((Platform.isWindows || Platform.isLinux) && appPath.isNotEmpty) {
        await Process.start(
          appPath,
          [if (projectPath != null && projectPath.isNotEmpty) projectPath],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Reveals a file or directory in Finder / Explorer / file manager.
  Future<void> revealInFileManager(String targetPath) async {
    await file_reveal.revealInFileManager(targetPath, showErrorToast: false);
  }

  Future<bool> isKoharuRunning() async {
    try {
      if (Platform.isMacOS) {
        final res = await Process.run('pgrep', ['-f', 'Koharu.app/Contents/MacOS/koharu']);
        if (res.exitCode == 0) return true;
        final res2 = await Process.run('pgrep', ['-f', 'Better Koharu.app/Contents/MacOS/koharu']);
        return res2.exitCode == 0;
      }
      if (Platform.isLinux) {
        final res = await Process.run('pgrep', ['-x', 'koharu']);
        return res.exitCode == 0;
      }
      if (Platform.isWindows) {
        final res = await Process.run('tasklist', ['/FI', 'IMAGENAME eq koharu.exe']);
        return res.stdout.toString().toLowerCase().contains('koharu.exe');
      }
    } catch (_) {}
    return false;
  }
}
