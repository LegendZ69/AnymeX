import 'dart:async';
import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/l10n/l10n_extension.dart';
import 'package:anymex/services/app_update/desktop_app_updater.dart';
import 'package:anymex/services/app_update/desktop_source_updater.dart';
import 'package:anymex/services/app_update/github_update_service.dart';
import 'package:anymex/services/app_update/release_notes.dart';
import 'package:anymex/services/app_update/resumable_download.dart';
import 'package:anymex/utils/abi_checker.dart';
import 'package:anymex/utils/app_build_info.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_bottomsheet.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_button.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:expressive_loading_indicator/expressive_loading_indicator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:install_plugin/install_plugin.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';

class UpdateManager {
  Future<String> _getCurrentVersion() async {
    final packageInfo = await PackageInfo.fromPlatform();
    return packageInfo.version;
  }

  String? _effectiveInstalledCommit(String currentVersion) {
    final settings = Get.isRegistered<Settings>() ? Get.find<Settings>() : null;
    return AppBuildInfo.effectiveInstalledCommit(
      appVersion: currentVersion,
      settingsCommitSha: settings?.installedCommitSha.value,
      settingsCommitVersion: settings?.installedCommitVersion.value,
    );
  }

  Future<void> checkForUpdates(
    BuildContext context,
    RxBool canShowUpdate, {
    bool isBeta = false,
    bool manualCheck = false,
  }) async {
    if (!canShowUpdate.value && !manualCheck) return;
    canShowUpdate.value = false;

    try {
      final settings =
          Get.isRegistered<Settings>() ? Get.find<Settings>() : null;
      final currentVersion = await _getCurrentVersion();
      final channel = settings?.updateChannel.value ??
          (isBeta ? AppUpdateChannel.preReleases : AppUpdateChannel.releases);
      final repo = settings?.effectiveUpdateRepo ??
          GitHubRepoSpec.resolve(
            isBeta ? UpdateRepoPreset.preview.slug : UpdateRepoPreset.official.slug,
          );

      final update = await checkUpdateForRepo(
        repo: repo,
        channel: channel,
        currentVersion: currentVersion,
      );

      if (update == null) {
        if (manualCheck) {
          snackBar(Get.context?.l10n.noUpdatesAvailable ??
              'You are already on the latest version.');
        }
        return;
      }

      // Skip already-dismissed commit on automatic startup checks.
      if (!manualCheck &&
          update.isCommitUpdate &&
          update.commitSha != null &&
          settings != null &&
          settings.dismissedCommitSha.value == update.commitSha) {
        return;
      }

      // Start background desktop prefetch when an in-place asset exists.
      _prefetchDesktopUpdateIfEligible(update);

      if (context.mounted) {
        await showUpdateSheet(
          context,
          currentVersion: currentVersion,
          update: update,
          repo: repo,
        );
      }
    } catch (e) {
      Logger.e('Update check failed: $e');
      if (manualCheck) {
        errorSnackBar(GitHubUpdateService.describeError(e));
      }
    }
  }

  /// Evaluates whether [repo] has a newer release or commit for [channel].
  Future<UpdateInfo?> checkUpdateForRepo({
    required GitHubRepoSpec repo,
    required AppUpdateChannel channel,
    required String currentVersion,
  }) async {
    final currentCommit = _effectiveInstalledCommit(currentVersion);

    if (channel == AppUpdateChannel.latestCommit) {
      final head = await GitHubUpdateService.fetchLatestCommit(repo);
      final baseRef = currentCommit ??
          await GitHubUpdateService.fetchTagCommitSha(repo, currentVersion);

      if (baseRef != null &&
          head.sha.toLowerCase().startsWith(baseRef.toLowerCase())) {
        return null;
      }

      final comparison = baseRef != null
          ? await GitHubUpdateService.compareCommits(
              repo,
              base: baseRef,
              head: head.sha,
            )
          : CommitComparison(
              baseSha: '',
              headSha: head.sha,
              aheadBy: 1,
              status: 'ahead',
              compareUrl: repo.branchUrl(),
              commits: [head],
            );

      if (!comparison.hasNewerCommits) return null;

      // Check if a release (e.g. rolling nightly) already matches HEAD commit.
      UpdateInfo? matchingRelease;
      try {
        final releases = await GitHubUpdateService.fetchReleases(
          repo,
          perPage: 10,
        );
        for (final rel in releases) {
          if (rel.commitSha != null &&
              head.sha
                  .toLowerCase()
                  .startsWith(rel.commitSha!.toLowerCase())) {
            matchingRelease = rel;
            break;
          }
        }
      } catch (_) {}

      final workflowUrl = await GitHubUpdateService.fetchLatestWorkflowRunUrl(
        repo,
        headSha: head.sha,
      );

      final notesBuffer = StringBuffer();
      if (comparison.commits.isNotEmpty) {
        notesBuffer.writeln(
          '### ${comparison.aheadBy} new commit${comparison.aheadBy == 1 ? '' : 's'} on `${repo.branch}`',
        );
        for (final c in comparison.commits.take(15)) {
          notesBuffer.writeln('- `${c.shortSha}` ${c.title} _(${c.authorName})_');
        }
      } else {
        notesBuffer.writeln('- `${head.shortSha}` ${head.title}');
      }

      return UpdateInfo(
        version: matchingRelease?.version ??
            '${repo.branch}@${head.shortSha}',
        notes: matchingRelease?.notes.isNotEmpty == true
            ? '${matchingRelease!.notes}\n\n${notesBuffer.toString()}'
            : notesBuffer.toString(),
        pageUrl: comparison.compareUrl,
        assets: matchingRelease?.assets ?? const [],
        publishedAt: head.date,
        prerelease: true,
        tagName: matchingRelease?.tagName ?? head.shortSha,
        commitSha: head.sha,
        currentCommitSha: currentCommit,
        repository: repo.slug,
        branch: repo.branch,
        commitsAhead: comparison.aheadBy,
        commits: comparison.commits,
        compareUrl: comparison.compareUrl,
        workflowRunUrl: workflowUrl,
        isCommitUpdate: true,
        latestRelease: matchingRelease,
      );
    }

    final latest = await GitHubUpdateService.fetchLatestRelease(
      repo,
      includePreReleases: channel == AppUpdateChannel.preReleases,
    );
    if (latest == null) return null;

    final isNewerVersion =
        AppBuildInfo.compareVersions(latest.version, currentVersion) > 0;
    final isNewerCommit = currentCommit != null &&
        latest.commitSha != null &&
        !latest.commitSha!
            .toLowerCase()
            .startsWith(currentCommit.toLowerCase()) &&
        latest.tagName?.toLowerCase() == 'nightly';

    if (!isNewerVersion && !isNewerCommit) return null;

    return latest.copyWith(
      currentCommitSha: currentCommit,
      branch: repo.branch,
    );
  }

  void _prefetchDesktopUpdateIfEligible(UpdateInfo update) {
    if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) return;
    final sel = pickDesktopAsset(update.assets);
    if (sel == null || !sel.replacesAndRestarts) return;
    getTemporaryDirectory().then((tmp) {
      final workDirName = DesktopUpdatePrefetcher.workDirName(
        version: update.version,
        commitSha: update.commitSha,
      );
      final targetFile = File(
        p.join(tmp.path, 'anymex_update', workDirName, sel.asset.fileName),
      );
      DesktopUpdatePrefetcher.startBackground(
        url: Uri.parse(sel.asset.url),
        file: targetFile,
        expectedSize: sel.asset.size,
      );
    }).catchError((_) {});
  }

  Future<void> showUpdateSheet(
    BuildContext context, {
    required String currentVersion,
    required UpdateInfo update,
    required GitHubRepoSpec repo,
    bool isRollbackOrReinstall = false,
  }) async {
    await AnymeXSheet.custom(
      UpdateBottomSheet(
        currentVersion: currentVersion,
        update: update,
        repo: repo,
        isRollbackOrReinstall: isRollbackOrReinstall,
      ),
      context,
      showDragHandle: true,
    );
  }

  /// Opens a modal dialog that builds and atomically installs [commitSha]
  /// (or the local git workspace when [localWorkspaceDir] is supplied).
  Future<void> showSourceBuildDialog(
    BuildContext context, {
    GitHubRepoSpec? repo,
    String? commitSha,
    String? title,
    Directory? localWorkspaceDir,
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _SourceBuildDialog(
        repo: repo,
        commitSha: commitSha,
        title: title ??
            (localWorkspaceDir != null
                ? 'Rebuild & Install Local Source'
                : 'Build & Install ${AppBuildInfo.shortSha(commitSha ?? '')}'),
        localWorkspaceDir: localWorkspaceDir,
      ),
    );
  }
}

class UpdateBottomSheet extends StatefulWidget {
  final String currentVersion;
  final UpdateInfo update;
  final GitHubRepoSpec repo;
  final bool isRollbackOrReinstall;

  const UpdateBottomSheet({
    super.key,
    required this.currentVersion,
    required this.update,
    required this.repo,
    this.isRollbackOrReinstall = false,
  });

  @override
  State<UpdateBottomSheet> createState() => _UpdateBottomSheetState();
}

class _UpdateBottomSheetState extends State<UpdateBottomSheet> {
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String _downloadStatus = '';
  ResumableFileDownload? _activeDownload;
  PrefetchAttachment? _prefetchAttachment;

  @override
  void dispose() {
    _prefetchAttachment?.detach();
    super.dispose();
  }

  DesktopAssetSelection? get _desktopAsset =>
      (Platform.isMacOS || Platform.isWindows || Platform.isLinux)
          ? pickDesktopAsset(widget.update.assets)
          : null;

  bool get _canBuildFromSource =>
      DesktopSourceUpdater.canBuildLocally() &&
      (widget.update.commitSha != null || widget.update.tagName != null);

  Future<void> _startInstall() async {
    if (_isDownloading) return;

    if (Platform.isAndroid) {
      await _installAndroid();
      return;
    }

    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      final selection = _desktopAsset;
      if (selection != null) {
        await _installDesktopAsset(selection);
        return;
      }
      if (_canBuildFromSource) {
        final targetRef =
            widget.update.commitSha ?? widget.update.tagName ?? widget.repo.branch;
        if (!mounted) return;
        Navigator.of(context).pop();
        await UpdateManager().showSourceBuildDialog(
          context,
          repo: widget.repo,
          commitSha: targetRef,
          title: 'Build & Install ${widget.update.version}',
        );
        return;
      }
    }

    if (widget.update.pageUrl.isNotEmpty) {
      await launchUrl(
        Uri.parse(widget.update.pageUrl),
        mode: LaunchMode.externalApplication,
      );
    }
  }

  Future<void> _installAndroid() async {
    final abis = await _getAndroidAbis();
    final asset = pickApk(widget.update.assets, abis);
    if (asset == null) {
      if (widget.update.pageUrl.isNotEmpty) {
        await launchUrl(
          Uri.parse(widget.update.pageUrl),
          mode: LaunchMode.externalApplication,
        );
      }
      return;
    }

    setState(() {
      _isDownloading = true;
      _downloadProgress = 0;
      _downloadStatus = 'Downloading ${asset.fileName}...';
    });

    final client = http.Client();
    try {
      final tmp = await getTemporaryDirectory();
      final saveFile = File(p.join(tmp.path, asset.fileName));
      final reused = await ResumableFileDownload.reuseExistingFile(
        client: client,
        url: Uri.parse(asset.url),
        file: saveFile,
        expectedSize: asset.size,
      );
      if (!reused) {
        final dl = ResumableFileDownload(
          client: client,
          url: Uri.parse(asset.url),
          file: saveFile,
        );
        _activeDownload = dl;
        final ok = await dl.run((received, total) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = total > 0 ? received / total : 0;
            _downloadStatus = total > 0
                ? 'Downloading ${(received / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB'
                : 'Downloading ${(received / 1048576).toStringAsFixed(1)} MB';
          });
        });
        if (!ok) return;
      }

      if (await Permission.requestInstallPackages.isDenied) {
        await Permission.requestInstallPackages.request();
      }
      final pkgInfo = await PackageInfo.fromPlatform();
      final res = await InstallPlugin.installApk(
        saveFile.path,
        appId: pkgInfo.packageName,
      );
      if (res['isSuccess'] != true) {
        throw Exception('APK install failed: ${res['errorMessage']}');
      }
      if (mounted) {
        Navigator.of(context).pop();
        successSnackBar('Installer launched');
      }
    } catch (e) {
      if (mounted) errorSnackBar('Update failed: $e');
    } finally {
      _activeDownload = null;
      client.close();
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  Future<List<String>> _getAndroidAbis() async {
    try {
      final arch = await AppAbiDetector.getCurrentAppAbi();
      if (arch == 'arm64') return ['arm64-v8a', 'arm64', 'universal'];
      if (arch == 'arm32') return ['armeabi-v7a', 'v7a', 'universal'];
      return ['universal', 'arm64'];
    } catch (_) {
      return ['arm64', 'universal'];
    }
  }

  Future<void> _installDesktopAsset(DesktopAssetSelection selection) async {
    setState(() {
      _isDownloading = true;
      _downloadProgress = 0;
      _downloadStatus = 'Preparing ${selection.asset.fileName}...';
    });

    final client = http.Client();
    try {
      final tmp = await getTemporaryDirectory();
      final workDirName = DesktopUpdatePrefetcher.workDirName(
        version: widget.update.version,
        commitSha: widget.update.commitSha,
      );
      final workDir = Directory(p.join(tmp.path, 'anymex_update', workDirName));
      await workDir.create(recursive: true);
      final targetFile = File(p.join(workDir.path, selection.asset.fileName));

      void onProgress(int received, int total) {
        if (!mounted) return;
        setState(() {
          _downloadProgress = total > 0 ? received / total : 0;
          _downloadStatus = total > 0
              ? 'Downloading ${(received / 1048576).toStringAsFixed(1)} / ${(total / 1048576).toStringAsFixed(1)} MB'
              : 'Downloading ${(received / 1048576).toStringAsFixed(1)} MB';
        });
      }

      final attachment =
          DesktopUpdatePrefetcher.attachIfInFlight(targetFile, onProgress);
      bool ready;
      if (attachment != null) {
        _prefetchAttachment = attachment;
        ready = await attachment.future;
      } else {
        final reused = await ResumableFileDownload.reuseExistingFile(
          client: client,
          url: Uri.parse(selection.asset.url),
          file: targetFile,
          expectedSize: selection.asset.size,
        );
        if (reused) {
          ready = true;
        } else {
          final dl = ResumableFileDownload(
            client: client,
            url: Uri.parse(selection.asset.url),
            file: targetFile,
          );
          _activeDownload = dl;
          ready = await dl.run(onProgress);
        }
      }

      if (!ready) return;

      if (mounted) {
        setState(() {
          _downloadProgress = 1.0;
          _downloadStatus = selection.replacesAndRestarts
              ? 'Installing update & restarting...'
              : 'Opening installer...';
        });
      }

      final updater = DesktopAppUpdater();
      final outcome = await updater.install(
        downloadedFile: targetFile,
        selection: selection,
        workDir: workDir,
        onBeforeExit: () async {
          if (Get.isRegistered<Settings>() && widget.update.commitSha != null) {
            Get.find<Settings>().recordInstalledCommit(
              sha: widget.update.commitSha!,
              version: widget.update.version,
            );
          }
        },
      );

      if (mounted && outcome != DesktopInstallOutcome.restartingForUpdate) {
        Navigator.of(context).pop();
        successSnackBar('Installer opened.');
      }
    } catch (e) {
      Logger.e('Desktop update failed: $e');
      if (mounted) errorSnackBar('Update failed: $e');
    } finally {
      _activeDownload = null;
      _prefetchAttachment = null;
      client.close();
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final sections = parseReleaseNotes(widget.update.notes);
    final desktopSel = _desktopAsset;

    final primaryLabel = _isDownloading
        ? 'Downloading...'
        : desktopSel != null
            ? (desktopSel.replacesAndRestarts
                ? (widget.isRollbackOrReinstall
                    ? 'Install & Restart'
                    : 'Update & Restart')
                : 'Download & Open Installer')
            : _canBuildFromSource
                ? 'Build & Install Locally'
                : Platform.isAndroid
                    ? 'Download & Install'
                    : 'Open Release Page';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: cs.primaryContainer.opaque(0.6),
                shape: BoxShape.circle,
              ),
              child: Icon(
                widget.isRollbackOrReinstall
                    ? Icons.history_rounded
                    : Icons.system_update_rounded,
                size: 26,
                color: cs.primary,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnymeXText(
                    widget.isRollbackOrReinstall
                        ? 'Install Version'
                        : widget.update.isCommitUpdate
                            ? 'New Commits Available'
                            : 'New Update Available',
                    variant: TextVariant.bold,
                    size: 18,
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _versionChip(
                        cs,
                        'v${widget.currentVersion}',
                        cs.surfaceContainerHighest,
                        cs.onSurfaceVariant,
                      ),
                      const Icon(Icons.arrow_forward_rounded, size: 14),
                      _versionChip(
                        cs,
                        widget.update.version.startsWith('v')
                            ? widget.update.version
                            : 'v${widget.update.version}',
                        cs.primary.opaque(0.15),
                        cs.primary,
                      ),
                      if (widget.update.commitSha != null)
                        _versionChip(
                          cs,
                          AppBuildInfo.shortSha(widget.update.commitSha!),
                          cs.tertiaryContainer.opaque(0.5),
                          cs.onTertiaryContainer,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 260),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: cs.surfaceContainerHigh.opaque(0.5),
            border: Border.all(color: cs.outline.opaque(0.15)),
          ),
          child: SingleChildScrollView(
            child: sections.isNotEmpty
                ? _ReleaseNotesStructuredView(sections: sections)
                : MarkdownBody(
                    data: widget.update.notes.isEmpty
                        ? '_No release notes provided._'
                        : widget.update.notes,
                    selectable: true,
                    styleSheet: MarkdownStyleSheet.fromTheme(theme),
                  ),
          ),
        ),
        const SizedBox(height: 16),
        if (_isDownloading) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.primaryContainer.opaque(0.25),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: cs.primary.opaque(0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: ExpressiveLoadingIndicator(color: cs.primary),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AnymeXText(
                        _downloadStatus,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    AnymeXText(
                      '${(_downloadProgress * 100).toStringAsFixed(0)}%',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        backgroundColor: cs.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: _downloadProgress > 0 ? _downloadProgress : null,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        Row(
          children: [
            Expanded(
              child: AnymeXButton(
                onTap: () async {
                  if (_isDownloading) {
                    await _activeDownload?.cancel();
                    await _prefetchAttachment?.cancel();
                  } else if (widget.update.isCommitUpdate &&
                      widget.update.commitSha != null &&
                      Get.isRegistered<Settings>()) {
                    Get.find<Settings>()
                        .dismissCommitUpdate(widget.update.commitSha!);
                  }
                  if (context.mounted) Navigator.of(context).pop();
                },
                backgroundColor: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
                child: AnymeXText(
                  _isDownloading ? 'Cancel' : 'Later',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: AnymeXButton(
                onTap: _isDownloading ? () {} : _startInstall,
                backgroundColor: cs.primary,
                borderRadius: BorderRadius.circular(14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      desktopSel == null && _canBuildFromSource
                          ? Icons.build_rounded
                          : Icons.download_rounded,
                      size: 18,
                      color: cs.onPrimary,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: AnymeXText(
                        primaryLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: cs.onPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _versionChip(
    ColorScheme cs,
    String text,
    Color bg,
    Color fg,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: AnymeXText(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg),
      ),
    );
  }
}

class _ReleaseNotesStructuredView extends StatelessWidget {
  const _ReleaseNotesStructuredView({required this.sections});
  final List<ReleaseNotesSection> sections;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < sections.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          if (sections[i].title != null || sections[i].group != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                sections[i].title ??
                    switch (sections[i].group!) {
                      ReleaseNotesGroup.features => 'Features',
                      ReleaseNotesGroup.fixes => 'Bug Fixes',
                      ReleaseNotesGroup.other => 'Other Changes',
                    },
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  backgroundColor: cs.primary,
                ),
              ),
            ),
          for (final note in sections[i].notes)
            Padding(
              padding: EdgeInsets.only(
                left: note.indent * 12.0,
                bottom: 3,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (note.isBullet)
                    Text('• ', style: TextStyle(color: cs.primary)),
                  Expanded(
                    child: _RichNoteText(text: note.text),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _RichNoteText extends StatelessWidget {
  const _RichNoteText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final parts = text.split('**');
    final spans = <TextSpan>[];
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isEmpty) continue;
      spans.add(
        TextSpan(
          text: parts[i],
          style: i.isOdd ? const TextStyle(fontWeight: FontWeight.w700) : null,
        ),
      );
    }
    return SelectableText.rich(
      TextSpan(
        style: TextStyle(
          fontSize: 12.5,
          height: 1.35,
          color: Theme.of(context).colorScheme.onSurface,
        ),
        children: spans,
      ),
    );
  }
}

class _SourceBuildDialog extends StatefulWidget {
  const _SourceBuildDialog({
    required this.title,
    this.repo,
    this.commitSha,
    this.localWorkspaceDir,
  });

  final String title;
  final GitHubRepoSpec? repo;
  final String? commitSha;
  final Directory? localWorkspaceDir;

  @override
  State<_SourceBuildDialog> createState() => _SourceBuildDialogState();
}

class _SourceBuildDialogState extends State<_SourceBuildDialog> {
  final _updater = DesktopSourceUpdater();
  SourceUpdateStage _stage = SourceUpdateStage.downloadingSource;
  String _detail = 'Preparing build environment...';
  String? _error;
  bool _cancelling = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final tmp = await getTemporaryDirectory();
      final workDir = Directory(
        p.join(
          tmp.path,
          'anymex_source_build_${DateTime.now().millisecondsSinceEpoch}',
        ),
      );
      await workDir.create(recursive: true);

      void onProgress(SourceUpdateProgress progress) {
        if (!mounted) return;
        setState(() {
          _stage = progress.stage;
          if (progress.detail != null && progress.detail!.isNotEmpty) {
            _detail = progress.detail!;
          }
        });
      }

      final DesktopInstallOutcome outcome;
      if (widget.localWorkspaceDir != null) {
        outcome = await _updater.rebuildLocalWorkspace(
          workspaceDir: widget.localWorkspaceDir!,
          workDir: workDir,
          onProgress: onProgress,
          onBeforeExit: (ver, sha) async {
            if (Get.isRegistered<Settings>() &&
                sha != null &&
                sha.isNotEmpty) {
              Get.find<Settings>().recordInstalledCommit(
                sha: sha,
                version: ver ?? '',
              );
            }
          },
        );
      } else {
        outcome = await _updater.updateToCommit(
          repo: widget.repo!,
          commitSha: widget.commitSha!,
          workDir: workDir,
          onProgress: onProgress,
          onBeforeExit: (ver) async {
            if (Get.isRegistered<Settings>() && widget.commitSha != null) {
              Get.find<Settings>().recordInstalledCommit(
                sha: widget.commitSha!,
                version: ver ?? '',
              );
            }
          },
        );
      }

      if (mounted && outcome != DesktopInstallOutcome.restartingForUpdate) {
        Navigator.of(context).pop();
        successSnackBar('Build finished and output folder opened.');
      }
    } on SourceUpdateCancelledException {
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
        });
      }
    }
  }

  String get _stageTitle => switch (_stage) {
        SourceUpdateStage.downloadingSource => 'Fetching source...',
        SourceUpdateStage.extractingSource => 'Extracting source...',
        SourceUpdateStage.fetchingDependencies => 'Resolving dependencies...',
        SourceUpdateStage.buildingApp => 'Compiling release bundle...',
        SourceUpdateStage.installing => 'Installing & restarting...',
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 440,
        child: _error != null
            ? SingleChildScrollView(
                child: SelectableText(
                  _error!,
                  style: TextStyle(color: cs.error, fontSize: 12.5),
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _stageTitle,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 10),
                  Text(
                    _detail,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
      ),
      actions: [
        if (_error != null)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          )
        else
          TextButton(
            onPressed: _cancelling
                ? null
                : () async {
                    setState(() => _cancelling = true);
                    await _updater.cancel();
                  },
            child: Text(_cancelling ? 'Cancelling...' : 'Cancel'),
          ),
      ],
    );
  }
}
