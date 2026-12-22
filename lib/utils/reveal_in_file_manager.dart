import 'dart:io';

import 'package:anymex/controllers/local_library/local_library_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/episode.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/model/download_models.dart';
import 'package:anymex/screens/downloads/services/download_paths.dart';
import 'package:anymex/services/local_library/local_library_paths.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart'
    show ItemType;
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

/// Whether the host platform can reveal files/folders in a desktop file manager.
bool get canRevealInFileManager =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

/// Platform-idiomatic action label for revealing a file or folder.
String get revealInFileManagerLabel => switch (Platform.operatingSystem) {
      'macos' => 'Show in Finder',
      'windows' => 'Show in File Explorer',
      _ => 'Show in File Manager',
    };

/// Returns the executable and arguments used to reveal [targetPath] without
/// going through a shell (preserving spaces, brackets, CJK, and quotes).
({String executable, List<String> arguments}) revealCommandForOs(
  String targetPath, {
  String? os,
}) {
  final platform = os ?? Platform.operatingSystem;
  return switch (platform) {
    'macos' => (executable: '/usr/bin/open', arguments: ['-R', targetPath]),
    'windows' => (
        executable: 'explorer.exe',
        arguments: ['/select,', p.windows.normalize(targetPath)],
      ),
    _ => (
        executable: 'xdg-open',
        arguments: [
          Directory(targetPath).existsSync()
              ? targetPath
              : p.dirname(targetPath),
        ],
      ),
  };
}

/// Reveals [targetPath] in Finder / File Explorer / the desktop file manager.
Future<bool> revealInFileManager(
  String targetPath, {
  bool showErrorToast = true,
}) async {
  if (!canRevealInFileManager) return false;
  final trimmed = targetPath.trim();
  if (trimmed.isEmpty) {
    if (showErrorToast) errorSnackBar('No local path available to reveal.');
    return false;
  }

  final type = FileSystemEntity.typeSync(trimmed);
  if (type == FileSystemEntityType.notFound) {
    if (showErrorToast) {
      errorSnackBar('File or folder no longer exists on disk.');
    }
    return false;
  }

  final os = Platform.operatingSystem;
  final cmd = revealCommandForOs(trimmed, os: os);
  try {
    final result = await Process.run(
      cmd.executable,
      cmd.arguments,
      environment: os == 'linux'
          ? const {'LD_LIBRARY_PATH': '', 'LD_PRELOAD': ''}
          : null,
    );
    final ok = os == 'windows' || result.exitCode == 0;
    if (!ok && showErrorToast) {
      errorSnackBar('Could not open $revealInFileManagerLabel.');
    }
    return ok;
  } catch (e) {
    if (showErrorToast) {
      errorSnackBar('Could not open $revealInFileManagerLabel: $e');
    }
    return false;
  }
}

bool _existsOnDisk(String? rawPath) {
  if (rawPath == null || rawPath.trim().isEmpty) return false;
  try {
    return FileSystemEntity.typeSync(rawPath.trim()) !=
        FileSystemEntityType.notFound;
  } catch (_) {
    return false;
  }
}

/// Resolves an existing local path on disk for [chapter], checking its
/// [Chapter.localPath] first and falling back to any downloaded chapter folder
/// managed by [DownloadController].
String? resolveChapterLocalPathSync({
  required Chapter chapter,
  String? extName,
  String? mediaTitle,
  String? mediaId,
  DownloadController? downloadController,
}) {
  if (_existsOnDisk(chapter.localPath)) {
    return chapter.localPath!.trim();
  }
  if (_existsOnDisk(chapter.link) &&
      (chapter.sourceName == 'local' ||
          chapter.link!.startsWith('/') ||
          RegExp(r'^[A-Za-z]:[\\/]').hasMatch(chapter.link!))) {
    return chapter.link!.trim();
  }

  final dl = downloadController ??
      (Get.isRegistered<DownloadController>()
          ? Get.find<DownloadController>()
          : null);
  if (dl == null) return null;

  final title = (mediaTitle ?? '').trim();
  if (title.isEmpty) return null;
  final source = (extName ?? chapter.sourceName ?? '').trim();
  final downloaded = dl.getDownloadedChapters(source, title, mediaId: mediaId);
  for (final meta in downloaded) {
    if (DownloadController.chaptersMatch(
      meta.chapter,
      number: chapter.number,
      link: chapter.link,
      title: chapter.title,
    )) {
      if (_existsOnDisk(meta.imageDir)) {
        return meta.imageDir.trim();
      }
      if (_existsOnDisk(meta.chapter.localPath)) {
        return meta.chapter.localPath!.trim();
      }
    }
  }
  return null;
}

/// Resolves an existing local path on disk for a local [OfflineMedia] series
/// (its series folder, or the standalone archive/file if stored directly inside
/// a scan root).
Future<String?> resolveOfflineMediaLocalPath(
  OfflineMedia entry,
  ItemType type,
) async {
  String? sampleItemPath;
  if (type == ItemType.anime) {
    for (final ep in entry.episodes ?? const <Episode>[]) {
      if (_existsOnDisk(ep.link)) {
        sampleItemPath = ep.link!.trim();
        break;
      }
    }
  } else {
    for (final ch in entry.chapters ?? const <Chapter>[]) {
      if (_existsOnDisk(ch.localPath)) {
        sampleItemPath = ch.localPath!.trim();
        break;
      }
      if (_existsOnDisk(ch.link)) {
        sampleItemPath = ch.link!.trim();
        break;
      }
    }
  }

  if (sampleItemPath != null) {
    return _seriesPathFromItemPath(sampleItemPath, type);
  }

  // Fallback: check scan folders for a folder matching entry name.
  final name = (entry.name ?? '').trim();
  if (name.isNotEmpty) {
    final scanFolders = await LocalLibraryPaths.getAllScanFolders(type);
    for (final root in scanFolders) {
      final candidate = p.join(root, name);
      if (_existsOnDisk(candidate)) return candidate;
    }
  }
  return null;
}

/// Resolves the series folder/file on disk for [media], checking:
/// 1. Local library folder/file (if local media)
/// 2. Downloaded title directory in AnymeX Downloads
/// 3. Any local chapter/episode path
Future<String?> resolveSeriesLocalPath({
  required Media media,
  List<Chapter>? chapters,
  List<Episode>? episodes,
  String? extensionName,
}) async {
  final isLocal = LocalLibraryPaths.isLocalMediaId(media.id);
  if (isLocal) {
    if (Get.isRegistered<LocalLibraryController>()) {
      final localEntry = LocalLibraryController.to.findById(media.id);
      if (localEntry != null) {
        final resolved =
            await resolveOfflineMediaLocalPath(localEntry, media.mediaType);
        if (resolved != null) return resolved;
      }
    }
    if (chapters != null) {
      for (final ch in chapters) {
        if (_existsOnDisk(ch.localPath)) {
          return _seriesPathFromItemPath(ch.localPath!.trim(), media.mediaType);
        }
      }
    }
    if (episodes != null) {
      for (final ep in episodes) {
        if (_existsOnDisk(ep.link)) {
          return _seriesPathFromItemPath(ep.link!.trim(), media.mediaType);
        }
      }
    }
  }

  // Check Downloads directory (works for downloaded online series as well).
  try {
    final root = await DownloadPaths.getRootDir();
    final mediaTypeStr =
        media.mediaType == ItemType.anime ? 'Anime' : 'Manga';
    final found = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: mediaTypeStr,
      title: media.title,
      extensionName: extensionName,
      mediaId: media.id.isNotEmpty ? media.id : null,
    );
    if (found != null && _existsOnDisk(found.dirPath)) {
      return found.dirPath;
    }
  } catch (_) {}

  // Fallback to any chapter's existing local path parent directory.
  if (chapters != null) {
    for (final ch in chapters) {
      final path = resolveChapterLocalPathSync(
        chapter: ch,
        extName: extensionName,
        mediaTitle: media.title,
      );
      if (path != null) {
        return _seriesPathFromItemPath(path, media.mediaType);
      }
    }
  }

  return null;
}

/// Resolves the downloaded series folder on disk for a [DownloadedMediaSummary].
Future<String?> resolveDownloadedSeriesPath(
  DownloadedMediaSummary summary,
) async {
  try {
    final root = await DownloadPaths.getRootDir();
    final found = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: summary.mediaType,
      title: summary.folderName.isNotEmpty ? summary.folderName : summary.title,
      extensionName: summary.extensionName,
    );
    if (found != null && _existsOnDisk(found.dirPath)) {
      return found.dirPath;
    }
    final byTitle = await DownloadPaths.findTitleDir(
      rootPath: root.path,
      mediaType: summary.mediaType,
      title: summary.title,
      extensionName: summary.extensionName,
    );
    if (byTitle != null && _existsOnDisk(byTitle.dirPath)) {
      return byTitle.dirPath;
    }
  } catch (_) {}
  return null;
}

Future<String> _seriesPathFromItemPath(String itemPath, ItemType type) async {
  final normalized = p.normalize(itemPath);
  final parent = p.dirname(normalized);
  try {
    final scanFolders = await LocalLibraryPaths.getAllScanFolders(type);
    final normalizedParent = p.normalize(parent);
    for (final root in scanFolders) {
      if (p.normalize(root) == normalizedParent) {
        // Standalone archive/video/ebook directly inside the scan root.
        return normalized;
      }
    }
    final downloadRoot = p.normalize((await DownloadPaths.getRootDir()).path);
    if (normalizedParent == p.join(downloadRoot, 'Manga') ||
        normalizedParent == p.join(downloadRoot, 'Anime') ||
        normalizedParent == downloadRoot) {
      return normalized;
    }
  } catch (_) {}
  return Directory(parent).existsSync() ? parent : normalized;
}
