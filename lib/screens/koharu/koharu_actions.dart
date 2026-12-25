import 'dart:io';

import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/database/isar_models/offline_media.dart';
import 'package:anymex/models/Media/media.dart';
import 'package:anymex/screens/downloads/controller/download_controller.dart';
import 'package:anymex/screens/downloads/controller/downloads_sidebar_controller.dart';
import 'package:anymex/screens/koharu/koharu_hub_page.dart';
import 'package:anymex/screens/manga/controller/reader_controller.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

enum _SendDialogAction { cancel, send, sendInBackground }

enum KoharuProgressDialogExit { finished, backgrounded, openSidebar, cancelled }

/// Sends [chapters] to Better Koharu immediately in the background without
/// showing confirmation or progress popups.
KoharuTransferTask? sendChaptersToKoharuDirectly({
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
}) {
  if (chapters.isEmpty) {
    errorSnackBar('No chapters selected.');
    return null;
  }
  final koharu = KoharuController.to;
  final existingMatch = chapters.length == 1
      ? koharu.matchForChapter(mangaTitle, chapters.first)
      : koharu.matcher.matchProjectByTitle(mangaTitle, koharu.projects);

  final suggested = existingMatch?.name ??
      koharu.matcher.suggestProjectName(
        mangaTitle,
        chapter: chapters.length == 1 ? chapters.first : null,
      );

  final existingByName = existingMatch ??
      koharu.projects.firstWhereOrNull(
        (p) => KoharuMatcher.fold(p.name) == KoharuMatcher.fold(suggested),
      );

  final task = koharu.startSendChaptersTransfer(
    mangaTitle: mangaTitle,
    mediaId: mediaId,
    chapters: chapters,
    projectName: suggested,
    appendIfExists: existingByName != null,
    skipDuplicates: koharu.settings.value.skipDuplicatePagesOnSend,
    openKoharuAfter: koharu.settings.value.autoOpenKoharuOnSend,
    remoteSource: remoteSource,
    poster: poster,
    media: media,
    startInBackground: true,
  );

  snackBar(
    'Sending "$suggested" to Better Koharu in background. Track progress in Downloads.',
  );
  return task;
}

/// Performs the direct quick-action for a chapter already linked or matched to
/// a Better Koharu project without opening a modal sheet.
Future<void> openMatchedKoharuProjectDirectly(
  KoharuController koharu,
  KoharuProjectInfo matched,
) async {
  if (matched.translatedPageCount > 0) {
    await koharu.openProjectInNativeReader(matched);
  } else {
    final launched = await koharu.bridge.launchKoharu(
      koharu.settings.value,
      projectPath: matched.path,
    );
    if (!launched) {
      errorSnackBar('Could not open "${matched.name}" in Better Koharu.');
    }
  }
}

Future<void> sendChaptersToKoharuWithUi({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
}) async {
  if (chapters.isEmpty) {
    errorSnackBar('No chapters selected.');
    return;
  }
  final koharu = KoharuController.to;
  final existingMatch = chapters.length == 1
      ? (koharu.matchForChapter(mangaTitle, chapters.first) ??
          koharu.matcher.matchProjectByTitle(mangaTitle, koharu.projects))
      : koharu.matcher.matchProjectByTitle(mangaTitle, koharu.projects);

  final suggested = existingMatch?.name ??
      koharu.matcher.suggestProjectName(
        mangaTitle,
        chapter: chapters.length == 1 ? chapters.first : null,
      );

  final nameController = TextEditingController(text: suggested);
  var appendIfExists = existingMatch != null;
  var skipDuplicates = koharu.settings.value.skipDuplicatePagesOnSend;
  var openKoharuAfter = koharu.settings.value.autoOpenKoharuOnSend;

  final action = await showDialog<_SendDialogAction>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final cs = Theme.of(ctx).colorScheme;
        final sanitized =
            KoharuMatcher.sanitizeKoharuProjectName(nameController.text);
        final existing = koharu.projects.firstWhereOrNull(
          (p) => p.name.toLowerCase() == sanitized.toLowerCase(),
        );
        return AlertDialog(
          title: const Text('Send to Better Koharu'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  chapters.length == 1
                      ? 'Chapter: ${chapters.first.title?.isNotEmpty == true ? chapters.first.title! : 'Ch ${chapters.first.formattedNumber}'}'
                      : '${chapters.length} chapters of "$mangaTitle"',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameController,
                  onChanged: (_) => setDlgState(() {}),
                  decoration: const InputDecoration(
                    labelText: 'Koharu project name',
                    suffixText: '.khr',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (existing != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: existing.isOpenInKoharu
                          ? Colors.amber.withValues(alpha: 0.14)
                          : cs.primaryContainer.withValues(alpha: 0.3),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          existing.isOpenInKoharu
                              ? Icons.lock_rounded
                              : Icons.info_outline_rounded,
                          size: 16,
                          color: existing.isOpenInKoharu
                              ? Colors.amber.shade700
                              : cs.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            existing.isOpenInKoharu
                                ? 'Project exists (${existing.pageCount} pages) and is open in Better Koharu. Choose a new name or close it in Koharu first.'
                                : 'Existing project (${existing.pageCount} pages, ${existing.translationPercent}% translated).',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Append to existing project if it exists'),
                  value: appendIfExists,
                  onChanged: (v) =>
                      setDlgState(() => appendIfExists = v ?? true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Skip duplicate pages already in project'),
                  value: skipDuplicates,
                  onChanged: (v) =>
                      setDlgState(() => skipDuplicates = v ?? true),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Open Better Koharu after sending'),
                  value: openKoharuAfter,
                  onChanged: (v) =>
                      setDlgState(() => openKoharuAfter = v ?? true),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(_SendDialogAction.cancel),
              child: const Text('Cancel'),
            ),
            OutlinedButton.icon(
              onPressed: () {
                if (nameController.text.trim().isEmpty) return;
                Navigator.of(ctx).pop(_SendDialogAction.sendInBackground);
              },
              icon: const Icon(Icons.download_for_offline_outlined, size: 16),
              label: const Text('Background'),
            ),
            FilledButton.icon(
              onPressed: () {
                if (nameController.text.trim().isEmpty) return;
                Navigator.of(ctx).pop(_SendDialogAction.send);
              },
              icon: const Icon(Icons.translate_rounded, size: 16),
              label: const Text('Send'),
            ),
          ],
        );
      },
    ),
  );
  final confirmedName = nameController.text.trim();
  nameController.dispose();
  if (action == null ||
      action == _SendDialogAction.cancel ||
      confirmedName.isEmpty ||
      !context.mounted) {
    return;
  }

  await _runSendChapters(
    context: context,
    mangaTitle: mangaTitle,
    mediaId: mediaId,
    chapters: chapters,
    projectName: confirmedName,
    appendIfExists: appendIfExists,
    skipDuplicates: skipDuplicates,
    openKoharuAfter: openKoharuAfter,
    remoteSource: remoteSource,
    poster: poster,
    media: media,
    startInBackground: action == _SendDialogAction.sendInBackground,
  );
}

Future<void> _runSendChapters({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  required String projectName,
  bool appendIfExists = true,
  bool? skipDuplicates,
  bool? openKoharuAfter,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
  bool startInBackground = false,
}) async {
  final koharu = KoharuController.to;
  final task = koharu.startSendChaptersTransfer(
    mangaTitle: mangaTitle,
    mediaId: mediaId,
    chapters: chapters,
    projectName: projectName,
    appendIfExists: appendIfExists,
    skipDuplicates: skipDuplicates,
    openKoharuAfter: openKoharuAfter,
    remoteSource: remoteSource,
    poster: poster,
    media: media,
    startInBackground: startInBackground,
  );

  if (startInBackground) {
    snackBar(
      'Sending "$projectName" to Better Koharu in background. Track progress in Downloads.',
    );
    return;
  }

  if (!context.mounted) return;
  final exit = await showKoharuTransferProgressDialog(
    context: context,
    task: task,
  );

  if (exit == KoharuProgressDialogExit.finished &&
      task.isProjectLockedError &&
      context.mounted) {
    final now = DateTime.now();
    final datedName = '$projectName (${now.month}-${now.day})';
    final createCopy = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Project Open in Better Koharu'),
        content: Text(
          '"$projectName" is currently open in Better Koharu and locked for writing.\n\n'
          'Create a separate copy "$datedName" instead?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Create Copy'),
          ),
        ],
      ),
    );
    if (createCopy == true && context.mounted) {
      koharu.dismissTransfer(task.id);
      await _runSendChapters(
        context: context,
        mangaTitle: mangaTitle,
        mediaId: mediaId,
        chapters: chapters,
        projectName: datedName,
        appendIfExists: true,
        skipDuplicates: skipDuplicates,
        openKoharuAfter: openKoharuAfter,
        remoteSource: remoteSource,
        poster: poster,
        media: media,
      );
    }
  }
}

/// Shows a dismissable, backgroundable progress dialog for an active
/// [KoharuTransferTask]. Tapping outside, pressing Escape, or clicking
/// Background closes the dialog while the download continues in the background
/// and remains visible in the Downloads sidebar and Active Downloads.
Future<KoharuProgressDialogExit> showKoharuTransferProgressDialog({
  required BuildContext context,
  required KoharuTransferTask task,
}) async {
  final koharu = KoharuController.to;
  final result = await showDialog<KoharuProgressDialogExit>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _KoharuTransferProgressDialog(
      koharu: koharu,
      taskId: task.id,
    ),
  );

  final effective = result ??
      (task.isFinished
          ? KoharuProgressDialogExit.finished
          : KoharuProgressDialogExit.backgrounded);

  if ((effective == KoharuProgressDialogExit.backgrounded ||
          effective == KoharuProgressDialogExit.openSidebar) &&
      task.isActive) {
    koharu.markBackgrounded(task.id);
    if (effective == KoharuProgressDialogExit.openSidebar) {
      DownloadsSidebarController.to.open();
    } else {
      snackBar('Continuing "${task.projectName}" in background.');
    }
  }
  return effective;
}

class _KoharuTransferProgressDialog extends StatefulWidget {
  const _KoharuTransferProgressDialog({
    required this.koharu,
    required this.taskId,
  });

  final KoharuController koharu;
  final String taskId;

  @override
  State<_KoharuTransferProgressDialog> createState() =>
      _KoharuTransferProgressDialogState();
}

class _KoharuTransferProgressDialogState
    extends State<_KoharuTransferProgressDialog> {
  Worker? _transfersWorker;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    _transfersWorker = ever(widget.koharu.transfers, (_) => _checkFinished());
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkFinished());
  }

  void _checkFinished() {
    if (!mounted || _popped) return;
    final task = widget.koharu.getTransfer(widget.taskId);
    if (task == null || task.isFinished) {
      _popped = true;
      Navigator.of(context).pop(KoharuProgressDialogExit.finished);
    }
  }

  @override
  void dispose() {
    _transfersWorker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Obx(() {
      // Subscribe to transfer list and live speed ticks.
      widget.koharu.transfers.length;
      final task = widget.koharu.getTransfer(widget.taskId);
      if (task == null) {
        return const SizedBox.shrink();
      }
      final speed = widget.koharu.getTransferSpeed(task.id);
      final progress = task.progress;
      final pctText =
          progress != null ? '${(progress * 100).round().clamp(0, 100)}%' : null;

      return AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(22, 18, 12, 6),
        contentPadding: const EdgeInsets.fromLTRB(22, 6, 22, 14),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                task.kind == KoharuTransferKind.sendToKoharu
                    ? Icons.translate_rounded
                    : Icons.download_done_rounded,
                size: 18,
                color: cs.primary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    task.titleLabel,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    task.subtitle != null && task.subtitle!.isNotEmpty
                        ? '${task.projectName} · ${task.subtitle}'
                        : task.projectName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Tooltip(
              message: 'Dismiss to background',
              child: IconButton(
                onPressed: () {
                  if (_popped) return;
                  _popped = true;
                  Navigator.of(context)
                      .pop(KoharuProgressDialogExit.backgrounded);
                },
                icon: Icon(
                  Icons.close_rounded,
                  size: 19,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      task.statusText,
                      style: const TextStyle(fontSize: 13),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (speed > 0) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        DownloadSpeedTracker.formatSpeed(speed),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                    ),
                  ],
                  if (pctText != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      pctText,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Tap outside or choose Background to keep downloading while browsing.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: cs.error),
            onPressed: () {
              if (_popped) return;
              _popped = true;
              widget.koharu.cancelTransfer(task.id);
              Navigator.of(context).pop(KoharuProgressDialogExit.cancelled);
            },
            child: const Text('Cancel'),
          ),
          TextButton.icon(
            onPressed: () {
              if (_popped) return;
              _popped = true;
              Navigator.of(context).pop(KoharuProgressDialogExit.openSidebar);
            },
            icon: const Icon(Icons.view_sidebar_outlined, size: 16),
            label: const Text('Downloads'),
          ),
          FilledButton.tonalIcon(
            onPressed: () {
              if (_popped) return;
              _popped = true;
              Navigator.of(context).pop(KoharuProgressDialogExit.backgrounded);
            },
            icon: const Icon(Icons.minimize_rounded, size: 16),
            label: const Text('Background'),
          ),
        ],
      );
    });
  }
}

/// Interactive chapter picker allowing the user to pick one or more chapters
/// of a series to send to Better Koharu.
Future<void> showPickChaptersForKoharuDialog({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
}) async {
  if (chapters.isEmpty) {
    errorSnackBar('No chapters available to send.');
    return;
  }
  if (chapters.length == 1) {
    await sendChaptersToKoharuWithUi(
      context: context,
      mangaTitle: mangaTitle,
      mediaId: mediaId,
      chapters: chapters,
      remoteSource: remoteSource,
      poster: poster,
      media: media,
    );
    return;
  }

  final selectedIndices = <int>{0};
  final picked = await showDialog<List<Chapter>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlgState) {
        final allSelected = selectedIndices.length == chapters.length;
        return AlertDialog(
          title: Row(
            children: [
              const Expanded(child: Text('Select Chapters for Koharu')),
              TextButton(
                onPressed: () {
                  setDlgState(() {
                    if (allSelected) {
                      selectedIndices.clear();
                    } else {
                      selectedIndices
                          .addAll(List.generate(chapters.length, (i) => i));
                    }
                  });
                },
                child: Text(allSelected ? 'Clear' : 'Select All'),
              ),
            ],
          ),
          content: SizedBox(
            width: 440,
            height: 360,
            child: ListView.builder(
              itemCount: chapters.length,
              itemBuilder: (_, idx) {
                final ch = chapters[idx];
                final title = (ch.title?.trim().isNotEmpty ?? false)
                    ? ch.title!.trim()
                    : 'Chapter ${ch.formattedNumber}';
                final isChecked = selectedIndices.contains(idx);
                return CheckboxListTile(
                  dense: true,
                  value: isChecked,
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: ch.scanlator?.isNotEmpty == true
                      ? Text(
                          ch.scanlator!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      : null,
                  onChanged: (v) {
                    setDlgState(() {
                      if (v == true) {
                        selectedIndices.add(idx);
                      } else {
                        selectedIndices.remove(idx);
                      }
                    });
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: selectedIndices.isEmpty
                  ? null
                  : () {
                      final sorted = selectedIndices.toList()..sort();
                      Navigator.of(ctx)
                          .pop(sorted.map((i) => chapters[i]).toList());
                    },
              icon: const Icon(Icons.translate_rounded, size: 16),
              label: Text('Continue (${selectedIndices.length})'),
            ),
          ],
        );
      },
    ),
  );
  if (picked == null || picked.isEmpty || !context.mounted) return;
  await sendChaptersToKoharuWithUi(
    context: context,
    mangaTitle: mangaTitle,
    mediaId: mediaId,
    chapters: picked,
    remoteSource: remoteSource,
    poster: poster,
    media: media,
  );
}

/// Series-level Finder & Better Koharu action sheet.
Future<void> showSeriesKoharuAndFinderSheet({
  required BuildContext context,
  required Media media,
  required List<Chapter> chapters,
  String? seriesLocalPath,
  String? extensionName,
  Source? remoteSource,
  VoidCallback? onDeleteDownload,
  String? deleteDownloadSubtitle,
}) async {
  final hasKoharu = Get.isRegistered<KoharuController>() &&
      KoharuController.to.settings.value.enabled;
  final koharu = hasKoharu ? KoharuController.to : null;
  final linked = koharu?.matchForMedia(media);

  final resolvedLocalPath = seriesLocalPath ??
      await resolveSeriesLocalPath(
        media: media,
        chapters: chapters,
        extensionName: extensionName ?? remoteSource?.name,
      );

  // Collect downloaded chapters for quick offline send.
  final downloadedChapters = <Chapter>[];
  if (Get.isRegistered<DownloadController>()) {
    final dl = Get.find<DownloadController>();
    final metas = dl.getDownloadedChapters(
      extensionName ?? remoteSource?.name ?? '',
      media.title,
    );
    for (final meta in metas) {
      final copy = Chapter(
        number: meta.chapter.number,
        title: meta.chapter.title,
        link: meta.chapter.link,
        localPath: meta.imageDir,
        sourceName: meta.chapter.sourceName,
        scanlator: meta.chapter.scanlator,
      );
      downloadedChapters.add(copy);
    }
  }

  if (!context.mounted) return;
  final isManga = media.mediaType == ItemType.manga;
  final hasOtherActions =
      (canRevealInFileManager && resolvedLocalPath != null) ||
      (isManga && koharu != null);

  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.folder_special_rounded),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          media.title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (linked != null)
                          Text(
                            'Koharu: ${linked.name} · ${linked.translatedPageCount}/${linked.pageCount} translated',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (canRevealInFileManager && resolvedLocalPath != null)
                ListTile(
                  leading: const Icon(Icons.folder_open_rounded),
                  title: Text(revealInFileManagerLabel),
                  subtitle: Text(
                    resolvedLocalPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    revealInFileManager(resolvedLocalPath);
                  },
                ),
              if (isManga && koharu != null) ...[
                if (linked != null) ...[
                  ListTile(
                    leading: const Icon(Icons.menu_book_rounded),
                    title: const Text('Read Koharu Translation'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.openProjectInNativeReader(linked);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.open_in_new_rounded),
                    title: const Text('Open Project in Better Koharu'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.bridge.launchKoharu(
                        koharu.settings.value,
                        projectPath: linked.path,
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.download_done_rounded),
                    title: const Text('Sync Translation to Local Library'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      syncProjectToLocalLibraryWithUi(context, linked);
                    },
                  ),
                  if (canRevealInFileManager)
                    ListTile(
                      leading: const Icon(Icons.description_outlined),
                      title: Text('Reveal .khr in ${Platform.isMacOS ? 'Finder' : 'File Manager'}'),
                      subtitle: Text(
                        linked.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        revealInFileManager(linked.path);
                      },
                    ),
                ],
                if (downloadedChapters.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.translate_rounded),
                    title: Text(
                      'Send Downloaded Chapters to Koharu (${downloadedChapters.length})',
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      sendChaptersToKoharuWithUi(
                        context: context,
                        mangaTitle: media.title,
                        mediaId: media.id,
                        chapters: downloadedChapters,
                        remoteSource: remoteSource,
                        poster: media.poster,
                        media: media.toOfflineMedia(),
                      );
                    },
                  ),
                if (chapters.isNotEmpty) ...[
                  ListTile(
                    leading: const Icon(Icons.checklist_rounded),
                    title: const Text('Pick Chapters to Send to Koharu'),
                    subtitle: Text('${chapters.length} chapter(s) available'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      showPickChaptersForKoharuDialog(
                        context: context,
                        mangaTitle: media.title,
                        mediaId: media.id,
                        chapters: chapters,
                        remoteSource: remoteSource,
                        poster: media.poster,
                        media: media.toOfflineMedia(),
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.send_rounded),
                    title: Text(
                      'Send All Chapters to Koharu (${chapters.length})',
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      sendChaptersToKoharuWithUi(
                        context: context,
                        mangaTitle: media.title,
                        mediaId: media.id,
                        chapters: chapters,
                        remoteSource: remoteSource,
                        poster: media.poster,
                        media: media.toOfflineMedia(),
                      );
                    },
                  ),
                ],
                ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: Text(
                    linked != null
                        ? 'Change Linked Koharu Project'
                        : 'Link Existing Koharu Project',
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showLinkKoharuProjectPicker(
                      context: context,
                      mediaId: media.id,
                      mangaTitle: media.title,
                    );
                  },
                ),
              ],
              if (onDeleteDownload != null) ...[
                if (hasOtherActions) const Divider(height: 16),
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: Theme.of(ctx).colorScheme.error,
                  ),
                  title: Text(
                    'Delete Download',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                  subtitle: deleteDownloadSubtitle != null
                      ? Text(deleteDownloadSubtitle)
                      : null,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onDeleteDownload();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Per-chapter Finder & Better Koharu action sheet.
Future<void> showChapterKoharuAndFinderSheet({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required Chapter chapter,
  required bool isManga,
  String? localPath,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
  VoidCallback? onDownload,
  VoidCallback? onDeleteDownload,
}) async {
  final hasKoharu = isManga &&
      Get.isRegistered<KoharuController>() &&
      KoharuController.to.settings.value.enabled;
  final koharu = hasKoharu ? KoharuController.to : null;
  final matched = koharu?.matchForChapter(mangaTitle, chapter);
  final resolvedPath = localPath ??
      resolveChapterLocalPathSync(
        chapter: chapter,
        extName: remoteSource?.name ?? chapter.sourceName,
        mediaTitle: mangaTitle,
        mediaId: mediaId,
      );
  final chapterLabel = (chapter.title?.trim().isNotEmpty ?? false)
      ? chapter.title!.trim()
      : 'Chapter ${chapter.formattedNumber}';

  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                chapterLabel,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              if (matched != null) ...[
                const SizedBox(height: 2),
                Text(
                  'Koharu: ${matched.name} · ${matched.translatedPageCount}/${matched.pageCount} translated',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 12),
              if (canRevealInFileManager && resolvedPath != null)
                ListTile(
                  leading: const Icon(Icons.folder_open_rounded),
                  title: Text(revealInFileManagerLabel),
                  subtitle: Text(
                    resolvedPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    revealInFileManager(resolvedPath);
                  },
                ),
              if (koharu != null) ...[
                if (matched != null) ...[
                  ListTile(
                    leading: const Icon(Icons.menu_book_rounded),
                    title: const Text('Read Koharu Translation'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.openProjectInNativeReader(matched);
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.open_in_new_rounded),
                    title: const Text('Open in Better Koharu'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.bridge.launchKoharu(
                        koharu.settings.value,
                        projectPath: matched.path,
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.download_done_rounded),
                    title: const Text('Sync Translation to Local Library'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      syncProjectToLocalLibraryWithUi(context, matched);
                    },
                  ),
                  if (canRevealInFileManager)
                    ListTile(
                      leading: const Icon(Icons.description_outlined),
                      title: Text(
                        'Reveal .khr in ${Platform.isMacOS ? 'Finder' : 'File Manager'}',
                      ),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        revealInFileManager(matched.path);
                      },
                    ),
                ],
                ListTile(
                  leading: const Icon(Icons.translate_rounded),
                  title: const Text('Send Chapter to Better Koharu'),
                  subtitle: resolvedPath != null
                      ? const Text('Uses local/downloaded chapter files')
                      : null,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    final chapForSend = resolvedPath != null &&
                            (chapter.localPath == null ||
                                chapter.localPath!.isEmpty)
                        ? Chapter(
                            number: chapter.number,
                            title: chapter.title,
                            link: chapter.link,
                            localPath: resolvedPath,
                            sourceName: chapter.sourceName,
                            scanlator: chapter.scanlator,
                          )
                        : chapter;
                    sendChaptersToKoharuWithUi(
                      context: context,
                      mangaTitle: mangaTitle,
                      mediaId: mediaId,
                      chapters: [chapForSend],
                      remoteSource: remoteSource,
                      poster: poster,
                      media: media,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: Text(
                    matched != null
                        ? 'Change Linked Koharu Project'
                        : 'Link Koharu Project',
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showLinkKoharuProjectPicker(
                      context: context,
                      mediaId: mediaId,
                      mangaTitle: mangaTitle,
                      chapter: chapter,
                    );
                  },
                ),
              ],
              if (onDownload != null)
                ListTile(
                  leading: const Icon(Icons.download_rounded),
                  title: const Text('Download Chapter'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onDownload();
                  },
                ),
              if (onDeleteDownload != null)
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: Theme.of(ctx).colorScheme.error,
                  ),
                  title: Text(
                    'Delete Download',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    onDeleteDownload();
                  },
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Desktop right-click popup menu for a chapter (Show in Finder, Koharu, etc.).
Future<void> showChapterContextMenuAt({
  required BuildContext context,
  required Offset globalPosition,
  required String mangaTitle,
  required String mediaId,
  required Chapter chapter,
  required bool isManga,
  String? localPath,
  Source? remoteSource,
  String? poster,
  OfflineMedia? media,
  VoidCallback? onDownload,
  VoidCallback? onDeleteDownload,
}) async {
  final hasKoharu = isManga &&
      Get.isRegistered<KoharuController>() &&
      KoharuController.to.settings.value.enabled;
  final koharu = hasKoharu ? KoharuController.to : null;
  final matched = koharu?.matchForChapter(mangaTitle, chapter);
  final resolvedPath = localPath ??
      resolveChapterLocalPathSync(
        chapter: chapter,
        extName: remoteSource?.name ?? chapter.sourceName,
        mediaTitle: mangaTitle,
        mediaId: mediaId,
      );

  final items = <PopupMenuEntry<String>>[
    if (canRevealInFileManager && resolvedPath != null)
      PopupMenuItem<String>(
        value: 'finder',
        child: Row(
          children: [
            const Icon(Icons.folder_open_rounded, size: 18),
            const SizedBox(width: 10),
            Text(revealInFileManagerLabel),
          ],
        ),
      ),
    if (koharu != null) ...[
      if (matched != null) ...[
        const PopupMenuItem<String>(
          value: 'koharu_read',
          child: Row(
            children: [
              Icon(Icons.menu_book_rounded, size: 18),
              SizedBox(width: 10),
              Text('Read Koharu Translation'),
            ],
          ),
        ),
        const PopupMenuItem<String>(
          value: 'koharu_open',
          child: Row(
            children: [
              Icon(Icons.open_in_new_rounded, size: 18),
              SizedBox(width: 10),
              Text('Open in Better Koharu'),
            ],
          ),
        ),
        if (canRevealInFileManager)
          PopupMenuItem<String>(
            value: 'koharu_reveal',
            child: Row(
              children: [
                const Icon(Icons.description_outlined, size: 18),
                const SizedBox(width: 10),
                Text(
                  'Reveal .khr in ${Platform.isMacOS ? 'Finder' : 'File Manager'}',
                ),
              ],
            ),
          ),
      ],
      const PopupMenuItem<String>(
        value: 'koharu_send',
        child: Row(
          children: [
            Icon(Icons.translate_rounded, size: 18),
            SizedBox(width: 10),
            Text('Send Chapter to Better Koharu'),
          ],
        ),
      ),
      PopupMenuItem<String>(
        value: 'koharu_link',
        child: Row(
          children: [
            const Icon(Icons.link_rounded, size: 18),
            const SizedBox(width: 10),
            Text(
              matched != null
                  ? 'Change Linked Koharu Project'
                  : 'Link Koharu Project',
            ),
          ],
        ),
      ),
    ],
    if (onDownload != null)
      const PopupMenuItem<String>(
        value: 'download',
        child: Row(
          children: [
            Icon(Icons.download_rounded, size: 18),
            SizedBox(width: 10),
            Text('Download Chapter'),
          ],
        ),
      ),
    if (onDeleteDownload != null)
      PopupMenuItem<String>(
        value: 'delete',
        child: Row(
          children: [
            Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(width: 10),
            Text(
              'Delete Download',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ),
      ),
  ];

  if (items.isEmpty) return;

  final overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;

  final selected = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
      Offset.zero & overlay.size,
    ),
    items: items,
  );
  if (selected == null || !context.mounted) return;

  switch (selected) {
    case 'finder':
      if (resolvedPath != null) await revealInFileManager(resolvedPath);
      break;
    case 'koharu_read':
      if (matched != null) await koharu!.openProjectInNativeReader(matched);
      break;
    case 'koharu_open':
      if (matched != null) {
        await koharu!.bridge.launchKoharu(
          koharu.settings.value,
          projectPath: matched.path,
        );
      }
      break;
    case 'koharu_reveal':
      if (matched != null) await revealInFileManager(matched.path);
      break;
    case 'koharu_send':
      final chapForSend = resolvedPath != null &&
              (chapter.localPath == null || chapter.localPath!.isEmpty)
          ? Chapter(
              number: chapter.number,
              title: chapter.title,
              link: chapter.link,
              localPath: resolvedPath,
              sourceName: chapter.sourceName,
              scanlator: chapter.scanlator,
            )
          : chapter;
      await sendChaptersToKoharuWithUi(
        context: context,
        mangaTitle: mangaTitle,
        mediaId: mediaId,
        chapters: [chapForSend],
        remoteSource: remoteSource,
        poster: poster,
        media: media,
      );
      break;
    case 'koharu_link':
      await showLinkKoharuProjectPicker(
        context: context,
        mediaId: mediaId,
        mangaTitle: mangaTitle,
        chapter: chapter,
      );
      break;
    case 'download':
      onDownload?.call();
      break;
    case 'delete':
      onDeleteDownload?.call();
      break;
  }
}

Future<void> sendSinglePageBytesToKoharuWithUi({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required Uint8List imageBytes,
  required String pageLabel,
}) async {
  final koharu = KoharuController.to;
  final existing = koharu.matcher.matchProjectByTitle(
    mangaTitle,
    koharu.projects,
  );
  final projectName = existing?.name ??
      KoharuMatcher.sanitizeKoharuProjectName(mangaTitle);
  try {
    final res = await koharu.bridge.sendSinglePageBytesToKoharu(
      imageBytes: imageBytes,
      pageLabel: pageLabel,
      projectName: projectName,
      settings: koharu.settings.value,
      skipDuplicates: koharu.settings.value.skipDuplicatePagesOnSend,
    );
    await koharu.linkMangaToProject(mediaId, mangaTitle, res.projectName);
    await koharu.refreshAll();
    if (koharu.settings.value.autoOpenKoharuOnSend) {
      await koharu.bridge.launchKoharu(
        koharu.settings.value,
        projectPath: res.projectPath,
      );
    }
    successSnackBar('Sent page to Koharu project "${res.projectName}".');
  } on KoharuFfiException catch (e) {
    if (e.isProjectLocked) {
      final now = DateTime.now();
      final dated = '$projectName (${now.month}-${now.day})';
      final res = await koharu.bridge.sendSinglePageBytesToKoharu(
        imageBytes: imageBytes,
        pageLabel: pageLabel,
        projectName: dated,
        settings: koharu.settings.value,
        skipDuplicates: koharu.settings.value.skipDuplicatePagesOnSend,
      );
      await koharu.refreshAll();
      successSnackBar('Project was open; sent page to copy "${res.projectName}".');
    } else {
      errorSnackBar('Failed to send page to Koharu: $e');
    }
  } catch (e) {
    errorSnackBar('Failed to send page to Koharu: $e');
  }
}

Future<void> syncProjectToLocalLibraryWithUi(
  BuildContext context,
  KoharuProjectInfo project, {
  bool startInBackground = false,
}) async {
  final koharu = KoharuController.to;
  final task = koharu.startSyncProjectTransfer(
    project: project,
    startInBackground: startInBackground,
  );
  if (startInBackground) {
    snackBar('Syncing "${project.name}" to Local Library in background.');
    return;
  }
  if (!context.mounted) return;
  await showKoharuTransferProgressDialog(
    context: context,
    task: task,
  );
}

Future<void> showLinkKoharuProjectPicker({
  required BuildContext context,
  required String mediaId,
  required String mangaTitle,
  Chapter? chapter,
}) async {
  final koharu = KoharuController.to;
  if (koharu.projects.isEmpty) {
    await koharu.refreshAll();
  }
  if (!context.mounted) return;

  final chosen = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      final list = koharu.projects;
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.85,
        builder: (_, scrollController) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Link Koharu Project',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop('__CLEAR__'),
                    child: const Text('Unlink'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Text('No Better Koharu projects found.'))
                  : ListView.builder(
                      controller: scrollController,
                      itemCount: list.length,
                      itemBuilder: (_, idx) {
                        final proj = list[idx];
                        return ListTile(
                          leading: const Icon(Icons.translate_rounded),
                          title: Text(proj.name),
                          subtitle: Text(
                            '${proj.translatedPageCount}/${proj.pageCount} translated'
                            '${proj.isOpenInKoharu ? ' · OPEN' : ''}',
                          ),
                          onTap: () => Navigator.of(ctx).pop(proj.name),
                        );
                      },
                    ),
            ),
          ],
        ),
      );
    },
  );

  if (chosen == null) return;
  final targetName = chosen == '__CLEAR__' ? null : chosen;
  if (chapter != null) {
    await koharu.linkChapterToProject(mangaTitle, chapter, targetName);
  } else {
    await koharu.linkMangaToProject(mediaId, mangaTitle, targetName);
  }
  successSnackBar(
    targetName == null
        ? 'Cleared Koharu project link.'
        : 'Linked to Koharu project "$targetName".',
  );
}

Future<void> showReaderKoharuActionSheet(
  BuildContext context,
  ReaderController controller,
) async {
  final koharu = KoharuController.to;
  final isKoharu = controller.isKoharuChapter;
  final chapter = controller.currentChapter.value;
  final mangaTitle = controller.media.title;
  final mediaId = controller.media.id;
  final currentPageIdx0 = (controller.currentPageIndex.value - 1).clamp(
    0,
    controller.pageList.isEmpty ? 0 : controller.pageList.length - 1,
  );

  KoharuProjectInfo? linked;
  if (isKoharu && chapter?.localPath != null) {
    linked = koharu.projects.firstWhereOrNull((p) => p.path == chapter!.localPath);
  } else {
    linked = (chapter != null ? koharu.matchForChapter(mangaTitle, chapter) : null) ??
        koharu.matchForMedia(controller.media);
  }

  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.translate_rounded),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Better Koharu',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (linked != null)
                          Text(
                            '${linked.name} · ${linked.translatedPageCount}/${linked.pageCount} pages translated',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (isKoharu) ...[
                Obx(
                  () => ListTile(
                    leading: Icon(
                      controller.koharuShowOriginal.value
                          ? Icons.translate_rounded
                          : Icons.image_outlined,
                    ),
                    title: Text(
                      controller.koharuShowOriginal.value
                          ? 'Show Translated Pages'
                          : 'Show Original Untranslated Pages',
                    ),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      controller.toggleKoharuOriginal();
                    },
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('Reload Latest from Koharu'),
                  subtitle: const Text('Re-render edits saved in Better Koharu'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    controller.reloadKoharuTranslation();
                  },
                ),
                if (linked != null)
                  ListTile(
                    leading: const Icon(Icons.download_done_rounded),
                    title: const Text('Sync Translated Copy to Local Library'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      syncProjectToLocalLibraryWithUi(context, linked!);
                    },
                  ),
                if (chapter?.localPath != null)
                  ListTile(
                    leading: const Icon(Icons.open_in_new_rounded),
                    title: const Text('Open in Better Koharu'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.bridge.launchKoharu(
                        koharu.settings.value,
                        projectPath: chapter!.localPath,
                      );
                    },
                  ),
                if (chapter?.localPath != null)
                  ListTile(
                    leading: const Icon(Icons.folder_open_rounded),
                    title: const Text('Reveal .khr File'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.bridge.revealInFileManager(chapter!.localPath!);
                    },
                  ),
              ] else ...[
                if (linked != null) ...[
                  ListTile(
                    leading: const Icon(Icons.menu_book_rounded),
                    title: const Text('Read Koharu Translation'),
                    subtitle: Text('Jump directly to page ${currentPageIdx0 + 1}'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      koharu.openProjectInNativeReader(
                        linked!,
                        page0Based: currentPageIdx0,
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.download_done_rounded),
                    title: const Text('Sync Translation to Local Library'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      syncProjectToLocalLibraryWithUi(context, linked!);
                    },
                  ),
                ],
                if (chapter != null)
                  ListTile(
                    leading: const Icon(Icons.send_rounded),
                    title: const Text('Send Chapter to Better Koharu'),
                    onTap: () {
                      Navigator.of(ctx).pop();
                      sendChaptersToKoharuWithUi(
                        context: context,
                        mangaTitle: mangaTitle,
                        mediaId: mediaId,
                        chapters: [chapter],
                        remoteSource:
                            controller.sourceController.activeMangaSource.value,
                        poster: controller.media.poster,
                        media: controller.media.toOfflineMedia(),
                      );
                    },
                  ),
                if (controller.pageList.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.add_photo_alternate_outlined),
                    title: Text('Send Current Page (${currentPageIdx0 + 1}) to Better Koharu'),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      await _sendCurrentReaderPage(context, controller, currentPageIdx0);
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.link_rounded),
                  title: Text(
                    linked != null
                        ? 'Change Linked Koharu Project'
                        : 'Link Existing Koharu Project',
                  ),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    showLinkKoharuProjectPicker(
                      context: context,
                      mediaId: mediaId,
                      mangaTitle: mangaTitle,
                      chapter: chapter,
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.dashboard_customize_outlined),
                  title: const Text('Open Koharu Hub'),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    navigate(() => const KoharuHubPage());
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

Future<void> _sendCurrentReaderPage(
  BuildContext context,
  ReaderController controller,
  int pageIdx0,
) async {
  final page = controller.pageList[pageIdx0];
  Uint8List? bytes;
  try {
    final localFile = File(page.url);
    if (await localFile.exists()) {
      bytes = await localFile.readAsBytes();
    } else {
      final headers = getPageImageHeaders(page.headers, null, page.url);
      final res = await http.get(Uri.parse(page.url), headers: headers);
      if (res.statusCode == 200) bytes = res.bodyBytes;
    }
  } catch (e) {
    errorSnackBar('Could not load page image: $e');
    return;
  }
  if (bytes == null || bytes.isEmpty || !context.mounted) {
    errorSnackBar('Page image is empty.');
    return;
  }
  final chap = controller.currentChapter.value;
  final label =
      '${chap?.title ?? 'Page'} - ${(pageIdx0 + 1).toString().padLeft(4, '0')}.png';
  await sendSinglePageBytesToKoharuWithUi(
    context: context,
    mangaTitle: controller.media.title,
    mediaId: controller.media.id,
    imageBytes: bytes,
    pageLabel: label,
  );
}
