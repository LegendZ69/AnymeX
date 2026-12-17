import 'dart:io';

import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/database/isar_models/chapter.dart';
import 'package:anymex/screens/koharu/koharu_hub_page.dart';
import 'package:anymex/screens/manga/controller/reader_controller.dart';
import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_ffi.dart';
import 'package:anymex/services/koharu/koharu_matcher.dart';
import 'package:anymex/services/koharu/koharu_models.dart';
import 'package:anymex/utils/extension_utils.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

Future<void> sendChaptersToKoharuWithUi({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  Source? remoteSource,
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
  final confirmedName = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Send to Better Koharu'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            chapters.length == 1
                ? 'Chapter: ${chapters.first.title ?? 'Ch ${chapters.first.formattedNumber}'}'
                : '${chapters.length} chapters selected',
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: nameController,
            decoration: const InputDecoration(
              labelText: 'Koharu project name',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () {
            final value = nameController.text.trim();
            if (value.isEmpty) return;
            Navigator.of(ctx).pop(value);
          },
          icon: const Icon(Icons.translate_rounded, size: 16),
          label: const Text('Send'),
        ),
      ],
    ),
  );
  nameController.dispose();
  if (confirmedName == null || !context.mounted) return;

  await _runSendChapters(
    context: context,
    mangaTitle: mangaTitle,
    mediaId: mediaId,
    chapters: chapters,
    projectName: confirmedName,
    remoteSource: remoteSource,
  );
}

Future<void> _runSendChapters({
  required BuildContext context,
  required String mangaTitle,
  required String mediaId,
  required List<Chapter> chapters,
  required String projectName,
  Source? remoteSource,
}) async {
  final koharu = KoharuController.to;
  final statusNotifier = ValueNotifier<String>('Preparing pages...');
  final progressNotifier = ValueNotifier<double?>(null);

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('Sending to Better Koharu'),
      content: ValueListenableBuilder<String>(
        valueListenable: statusNotifier,
        builder: (_, status, __) => ValueListenableBuilder<double?>(
          valueListenable: progressNotifier,
          builder: (_, progress, __) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(status, style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress),
            ],
          ),
        ),
      ),
    ),
  );

  try {
    final result = await koharu.bridge.sendChaptersToKoharu(
      mangaTitle: mangaTitle,
      chapters: chapters,
      projectName: projectName,
      settings: koharu.settings.value,
      skipDuplicates: koharu.settings.value.skipDuplicatePagesOnSend,
      remoteSource: remoteSource ??
          (Get.isRegistered<SourceController>()
              ? sourceController.activeMangaSource.value
              : null),
      onProgress: (done, total, status) {
        statusNotifier.value = status;
        progressNotifier.value = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
      },
    );

    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();

    await koharu.linkMangaToProject(mediaId, mangaTitle, result.projectName);
    if (chapters.length == 1) {
      await koharu.linkChapterToProject(
        mangaTitle,
        chapters.first,
        result.projectName,
      );
    }
    await Clipboard.setData(ClipboardData(text: result.projectName));
    await koharu.refreshAll();

    if (koharu.settings.value.autoOpenKoharuOnSend) {
      await koharu.bridge.launchKoharu(
        koharu.settings.value,
        projectPath: result.projectPath,
      );
    }

    successSnackBar(
      'Sent ${result.addedPages} page(s) to "${result.projectName}"'
      '${result.skippedDuplicates > 0 ? ' (${result.skippedDuplicates} duplicate skipped)' : ''}.',
    );
  } on KoharuFfiException catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    if (e.isProjectLocked && context.mounted) {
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
        await _runSendChapters(
          context: context,
          mangaTitle: mangaTitle,
          mediaId: mediaId,
          chapters: chapters,
          projectName: datedName,
          remoteSource: remoteSource,
        );
      }
      return;
    }
    errorSnackBar('Failed to send to Better Koharu: $e');
  } catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    errorSnackBar('Failed to send to Better Koharu: $e');
  } finally {
    statusNotifier.dispose();
    progressNotifier.dispose();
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
  KoharuProjectInfo project,
) async {
  final koharu = KoharuController.to;
  final progressNotifier = ValueNotifier<String>('Rendering translated pages...');
  final ratioNotifier = ValueNotifier<double?>(null);

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text('Syncing "${project.name}"'),
      content: ValueListenableBuilder<String>(
        valueListenable: progressNotifier,
        builder: (_, label, __) => ValueListenableBuilder<double?>(
          valueListenable: ratioNotifier,
          builder: (_, ratio, __) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: ratio),
            ],
          ),
        ),
      ),
    ),
  );

  try {
    final res = await koharu.syncService.syncProjectToLocalLibrary(
      project: project,
      settings: koharu.settings.value,
      fallbackFonts: koharu.fallbackFonts,
      onProgress: (done, total) {
        progressNotifier.value = 'Rendering page $done / $total...';
        ratioNotifier.value = total > 0 ? done / total : null;
      },
    );
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    successSnackBar(
      'Synced ${res.pageCount} pages to Local Library (${res.asCbz ? 'CBZ' : 'Folder'}).',
    );
  } catch (e) {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    errorSnackBar('Sync failed: $e');
  } finally {
    progressNotifier.dispose();
    ratioNotifier.dispose();
  }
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
