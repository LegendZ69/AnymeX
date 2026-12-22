import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:anymex/controllers/network/network_manager.dart';
import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_native_reader_service.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/services/local_library/local_archive_service.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex/utils/image_header_inspector.dart';
import 'package:anymex/utils/logger.dart';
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

  static Future<Directory> _resolveTempRoot() async {
    try {
      return await getTemporaryDirectory();
    } catch (_) {
      return Directory.systemTemp;
    }
  }

  Future<KoharuSendResult> sendChaptersToKoharu({
    required String mangaTitle,
    required List<Chapter> chapters,
    required String projectName,
    required KoharuSettings settings,
    required bool skipDuplicates,
    bool appendIfExists = true,
    Source? remoteSource,
    String? mediaId,
    Future<List<String>?> Function({
      required Chapter chapter,
      required List<String> downloadedPageFiles,
    })? onChapterDownloaded,
    void Function(int done, int total, String status)? onProgress,
    void Function(int deltaBytes)? onBytesDelta,
    KoharuTransferCancellationToken? cancelToken,
    int? parallelPages,
    http.Client Function()? clientFactory,
  }) async {
    cancelToken?.throwIfCancelled();

    final projectsDir = settings.resolvedProjectsDirectory;
    if (projectsDir.isEmpty) {
      throw const KoharuFfiException(
        'Better Koharu projects directory is not configured.',
      );
    }
    await Directory(projectsDir).create(recursive: true);

    // Warm DownloadController metadata cache so already-downloaded chapters are
    // reused directly from disk without re-downloading.
    if (Get.isRegistered<DownloadController>() && mangaTitle.trim().isNotEmpty) {
      try {
        await Get.find<DownloadController>().ensureMangaMetaLoaded(
          remoteSource?.name ?? 'AnymeX',
          mangaTitle,
          mediaId: mediaId,
        );
      } catch (_) {}
    }

    final sanitized = KoharuMatcher.sanitizeKoharuProjectName(projectName);
    final projectPath = p.join(projectsDir, '$sanitized.khr');
    final multiChapter = chapters.length > 1;
    final pages = <({String label, String filePath})>[];
    final tempDirs = <Directory>[];

    final configuredParallel = parallelPages ??
        (Get.isRegistered<Settings>()
            ? Get.find<Settings>().parallelPages.value
            : 6);
    final maxWorkers = configuredParallel.clamp(1, 8);

    try {
      for (var cIdx = 0; cIdx < chapters.length; cIdx++) {
        cancelToken?.throwIfCancelled();

        final chapter = chapters[cIdx];
        final chapLabel =
            (chapter.title ?? 'Ch ${chapter.formattedNumber}').trim();
        onProgress?.call(
          multiChapter ? cIdx * 1000 : 0,
          multiChapter ? chapters.length * 1000 : 0,
          multiChapter
              ? 'Ch ${cIdx + 1}/${chapters.length} · Gathering $chapLabel...'
              : 'Gathering $chapLabel...',
        );

        final localPath = (chapter.localPath != null &&
                chapter.localPath!.trim().isNotEmpty)
            ? chapter.localPath!.trim()
            : file_reveal.resolveChapterLocalPathSync(
                chapter: chapter,
                extName: remoteSource?.name ?? chapter.sourceName,
                mediaTitle: mangaTitle,
                mediaId: mediaId,
              );
        if (localPath != null && localPath.isNotEmpty) {
          if (Directory(localPath).existsSync()) {
            final files =
                LocalArchiveService.listSortedImagesInDirectory(localPath);
            if (files.isNotEmpty) {
              for (var i = 0; i < files.length; i++) {
                cancelToken?.throwIfCancelled();
                final f = files[i];
                final label = multiChapter
                    ? '$chapLabel - ${p.basename(f)}'
                    : p.basename(f);
                pages.add((label: label, filePath: f));
              }
              continue;
            }
          }
          if (File(localPath).existsSync() &&
              LocalArchiveService.isMangaArchive(localPath)) {
            final extracted =
                await LocalArchiveService.extractMangaArchiveToTemp(localPath);
            cancelToken?.throwIfCancelled();
            if (extracted.isNotEmpty) {
              for (final f in extracted) {
                final label = multiChapter
                    ? '$chapLabel - ${p.basename(f)}'
                    : p.basename(f);
                pages.add((label: label, filePath: f));
              }
              continue;
            }
          }
        }

        // Remote chapter: fetch page URLs and download in parallel to staging dir,
        // then persist into AnymeX Downloads via onChapterDownloaded when provided.
        if (chapter.link != null &&
            chapter.link!.isNotEmpty &&
            remoteSource != null) {
          if (Get.isRegistered<NetworkManager>()) {
            await Get.find<NetworkManager>()
                .syncWebViewCookiesForUrl(remoteSource.baseUrl);
          }
          cancelToken?.throwIfCancelled();

          final remotePages = await remoteSource.methods.getPageList(
            DEpisode(
              episodeNumber: chapter.number?.toString() ?? '1',
              name: chapter.title,
              url: chapter.link!,
            ),
          );
          cancelToken?.throwIfCancelled();

          if (remotePages.isNotEmpty) {
            final tmpRoot = await _resolveTempRoot();
            final dlDir = await Directory(
              p.join(
                tmpRoot.path,
                'anymex_koharu_send_${DateTime.now().millisecondsSinceEpoch}_$cIdx',
              ),
            ).create(recursive: true);
            tempDirs.add(dlDir);

            final client = (clientFactory ?? http.Client.new)();
            void abortClient() {
              try {
                client.close();
              } catch (_) {}
            }

            cancelToken?.addListener(abortClient);
            try {
              final padWidth = remotePages.length >= 1000 ? 4 : 3;
              final orderedFiles = List<String?>.filled(
                remotePages.length,
                null,
              );
              var nextIndex = 0;
              var finishedCount = 0;

              void emitPageProgress() {
                if (cancelToken?.isCancelled ?? false) return;
                if (multiChapter) {
                  final scaledDone = cIdx * 1000 +
                      ((finishedCount * 1000) ~/ remotePages.length);
                  onProgress?.call(
                    scaledDone,
                    chapters.length * 1000,
                    'Ch ${cIdx + 1}/${chapters.length} · Downloading page $finishedCount/${remotePages.length}...',
                  );
                } else {
                  onProgress?.call(
                    finishedCount,
                    remotePages.length,
                    'Downloading page $finishedCount/${remotePages.length}...',
                  );
                }
              }

              emitPageProgress();

              Future<void> runWorker() async {
                while (true) {
                  cancelToken?.throwIfCancelled();
                  final i = nextIndex++;
                  if (i >= remotePages.length) return;

                  final pageUrl = remotePages[i];
                  try {
                    for (var attempt = 0; attempt < 2; attempt++) {
                      cancelToken?.throwIfCancelled();
                      try {
                        final request =
                            http.Request('GET', Uri.parse(pageUrl.url));
                        request.headers.addAll(
                          getPageImageHeaders(
                            pageUrl.headers,
                            remoteSource.baseUrl,
                            pageUrl.url,
                          ),
                        );
                        final streamed = await client
                            .send(request)
                            .timeout(const Duration(seconds: 60));
                        cancelToken?.throwIfCancelled();

                        if (streamed.statusCode == 200) {
                          final builder = BytesBuilder(copy: false);
                          await for (final chunk in streamed.stream
                              .timeout(const Duration(seconds: 60))) {
                            cancelToken?.throwIfCancelled();
                            if (chunk.isNotEmpty) {
                              builder.add(chunk);
                              onBytesDelta?.call(chunk.length);
                            }
                          }
                          final bytes = builder.takeBytes();
                          if (bytes.isNotEmpty &&
                              !ImageHeaderInspector.looksLikeNonImagePayload(
                                bytes,
                                contentType: streamed.headers['content-type'],
                              )) {
                            final ext =
                                KoharuNativeReaderService.detectImageExtension(
                              bytes,
                            );
                            final num = (i + 1).toString().padLeft(padWidth, '0');
                            final fileName = 'page_$num$ext';
                            cancelToken?.throwIfCancelled();
                            final file = File(p.join(dlDir.path, fileName));
                            await file.writeAsBytes(bytes, flush: true);
                            orderedFiles[i] = file.path;
                            break;
                          }
                        }
                      } on KoharuTransferCancelledException {
                        rethrow;
                      } catch (_) {
                        if (cancelToken?.isCancelled ?? false) {
                          throw const KoharuTransferCancelledException();
                        }
                        if (attempt == 0) {
                          await Future<void>.delayed(
                            const Duration(milliseconds: 250),
                          );
                        }
                      }
                    }
                  } on KoharuTransferCancelledException {
                    rethrow;
                  } finally {
                    finishedCount++;
                    emitPageProgress();
                  }
                }
              }

              final workerCount = math.min(maxWorkers, remotePages.length);
              await Future.wait(
                List.generate(workerCount, (_) => runWorker()),
              );
              cancelToken?.throwIfCancelled();

              var chapterFiles = <String>[
                for (final filePath in orderedFiles)
                  if (filePath != null) filePath,
              ];

              if (chapterFiles.isNotEmpty && onChapterDownloaded != null) {
                try {
                  final persisted = await onChapterDownloaded(
                    chapter: chapter,
                    downloadedPageFiles: chapterFiles,
                  );
                  if (persisted != null && persisted.isNotEmpty) {
                    chapterFiles = persisted;
                  }
                } catch (e) {
                  Logger.w(
                    'Failed to persist Koharu-downloaded chapter "$chapLabel" to AnymeX Downloads: $e',
                    'KOHARU',
                  );
                }
              }

              for (final filePath in chapterFiles) {
                final fileName = p.basename(filePath);
                final label = multiChapter ? '$chapLabel - $fileName' : fileName;
                pages.add((label: label, filePath: filePath));
              }
            } finally {
              cancelToken?.removeListener(abortClient);
              abortClient();
            }
          }
        }
      }

      cancelToken?.throwIfCancelled();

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

    final tmpRoot = await _resolveTempRoot();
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
