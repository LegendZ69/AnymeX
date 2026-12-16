import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/services/app_update/desktop_app_updater.dart';
import 'package:anymex/services/app_update/desktop_source_updater.dart';
import 'package:anymex/services/app_update/github_update_service.dart';
import 'package:anymex/services/app_update/release_notes.dart';
import 'package:anymex/utils/app_build_info.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/utils/updater.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class VersionHistoryPage extends StatefulWidget {
  const VersionHistoryPage({super.key});

  @override
  State<VersionHistoryPage> createState() => _VersionHistoryPageState();
}

class _VersionHistoryPageState extends State<VersionHistoryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(
    length: 2,
    vsync: this,
  );
  final Settings _settings = Get.find<Settings>();

  String _currentVersion = '';
  String? _installedCommit;

  bool _loadingReleases = true;
  bool _loadingMoreReleases = false;
  bool _hasMoreReleases = true;
  int _releasesPage = 1;
  String? _releasesError;
  List<UpdateInfo> _releases = [];

  bool _loadingCommits = true;
  bool _loadingMoreCommits = false;
  bool _hasMoreCommits = true;
  int _commitsPage = 1;
  String? _commitsError;
  List<CommitInfo> _commits = [];
  CommitComparison? _comparison;

  late GitHubRepoSpec _repo;

  @override
  void initState() {
    super.initState();
    _repo = _settings.effectiveUpdateRepo;
    _init();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final pkg = await PackageInfo.fromPlatform();
    if (!mounted) return;
    setState(() {
      _currentVersion = pkg.version;
      _installedCommit = AppBuildInfo.effectiveInstalledCommit(
        appVersion: pkg.version,
        settingsCommitSha: _settings.installedCommitSha.value,
        settingsCommitVersion: _settings.installedCommitVersion.value,
      );
    });
    await Future.wait([
      _loadReleases(reset: true),
      _loadCommits(reset: true),
    ]);
  }

  Future<void> _loadReleases({bool reset = false}) async {
    if (reset) {
      setState(() {
        _loadingReleases = true;
        _releasesError = null;
        _releasesPage = 1;
        _hasMoreReleases = true;
      });
    } else {
      if (_loadingMoreReleases || !_hasMoreReleases) return;
      setState(() => _loadingMoreReleases = true);
    }

    try {
      final page = reset ? 1 : _releasesPage + 1;
      final fetched = await GitHubUpdateService.fetchReleases(
        _repo,
        perPage: 20,
        page: page,
      );
      if (!mounted) return;
      setState(() {
        _releasesPage = page;
        if (reset) {
          _releases = fetched;
        } else {
          _releases = [..._releases, ...fetched];
        }
        _hasMoreReleases = fetched.length >= 20;
        _loadingReleases = false;
        _loadingMoreReleases = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _releasesError = GitHubUpdateService.describeError(e);
        _loadingReleases = false;
        _loadingMoreReleases = false;
      });
    }
  }

  Future<void> _loadCommits({bool reset = false}) async {
    if (reset) {
      setState(() {
        _loadingCommits = true;
        _commitsError = null;
        _commitsPage = 1;
        _hasMoreCommits = true;
        _comparison = null;
      });
    } else {
      if (_loadingMoreCommits || !_hasMoreCommits) return;
      setState(() => _loadingMoreCommits = true);
    }

    try {
      final page = reset ? 1 : _commitsPage + 1;
      final fetched = await GitHubUpdateService.fetchCommits(
        _repo,
        perPage: 25,
        page: page,
      );

      CommitComparison? comparison = _comparison;
      if (reset && fetched.isNotEmpty) {
        final baseRef = _installedCommit ??
            (_currentVersion.isNotEmpty
                ? await GitHubUpdateService.fetchTagCommitSha(
                    _repo,
                    _currentVersion,
                  )
                : null);
        if (baseRef != null) {
          try {
            comparison = await GitHubUpdateService.compareCommits(
              _repo,
              base: baseRef,
              head: fetched.first.sha,
            );
          } catch (_) {}
        }
      }

      if (!mounted) return;
      setState(() {
        _commitsPage = page;
        if (reset) {
          _commits = fetched;
        } else {
          _commits = [..._commits, ...fetched];
        }
        _comparison = comparison;
        _hasMoreCommits = fetched.length >= 25;
        _loadingCommits = false;
        _loadingMoreCommits = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _commitsError = GitHubUpdateService.describeError(e);
        _loadingCommits = false;
        _loadingMoreCommits = false;
      });
    }
  }

  Future<void> _switchRepo(GitHubRepoSpec next) async {
    _settings.saveUpdateRepository(next.slug, branch: next.branch);
    setState(() => _repo = next);
    await Future.wait([
      _loadReleases(reset: true),
      _loadCommits(reset: true),
    ]);
  }

  Future<void> _showRepoPicker() async {
    final customController = TextEditingController(text: _repo.slug);
    final presets = UpdateRepoPreset.effectivePresets();
    final chosen = await showModalBottomSheet<GitHubRepoSpec>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            16,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Select Update Repository',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              for (final preset in presets)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    preset.isOfficial
                        ? Icons.verified_rounded
                        : Icons.call_split_rounded,
                  ),
                  title: Text(preset.label),
                  subtitle: Text('${preset.slug} (${preset.defaultBranch})'),
                  trailing: _repo.slug.toLowerCase() ==
                          preset.slug.toLowerCase()
                      ? const Icon(Icons.check_circle_rounded)
                      : null,
                  onTap: () => Navigator.of(ctx).pop(
                    GitHubRepoSpec.tryParse(
                      preset.slug,
                      branch: preset.defaultBranch,
                    ),
                  ),
                ),
              const Divider(height: 20),
              TextField(
                controller: customController,
                decoration: const InputDecoration(
                  labelText: 'Custom GitHub repository (owner/repo or URL)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    final parsed = GitHubRepoSpec.tryParse(
                      customController.text,
                      branch: _repo.branch,
                    );
                    if (parsed == null) {
                      errorSnackBar('Invalid GitHub repository format');
                      return;
                    }
                    Navigator.of(ctx).pop(parsed);
                  },
                  child: const Text('Use Custom Repository'),
                ),
              ),
            ],
          ),
        );
      },
    );
    customController.dispose();
    if (chosen != null) {
      await _switchRepo(chosen);
    }
  }

  Future<void> _showBranchPicker() async {
    final controller = TextEditingController(text: _repo.branch);
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Select Branch'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final b in const ['main', 'better-anymex', 'dev'])
                  ActionChip(
                    label: Text(b),
                    onPressed: () => Navigator.of(ctx).pop(b),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                labelText: 'Branch name',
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
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (!GitHubRepoSpec.isValidBranch(value)) {
                errorSnackBar('Invalid branch name');
                return;
              }
              Navigator.of(ctx).pop(value);
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (chosen != null && chosen.isNotEmpty) {
      await _switchRepo(
        GitHubRepoSpec(owner: _repo.owner, repo: _repo.repo, branch: chosen),
      );
    }
  }

  Future<void> _installRelease(UpdateInfo release) async {
    final cmp = AppBuildInfo.compareVersions(release.version, _currentVersion);
    final isRollbackOrSame = cmp <= 0;
    if (isRollbackOrSame) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(cmp == 0 ? 'Reinstall v${release.version}?' : 'Install older version v${release.version}?'),
          content: Text(
            cmp == 0
                ? 'This will re-download and reinstall version v${release.version}.'
                : 'You are currently on v$_currentVersion. Downgrading to v${release.version} will replace the installed app.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    await UpdateManager().showUpdateSheet(
      context,
      currentVersion: _currentVersion,
      update: release,
      repo: _repo,
      isRollbackOrReinstall: isRollbackOrSame,
    );
  }

  Future<void> _showCommitDetails(CommitInfo commit) async {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _CommitDetailSheet(
        repo: _repo,
        commit: commit,
        isInstalled: _installedCommit != null &&
            commit.sha
                .toLowerCase()
                .startsWith(_installedCommit!.toLowerCase()),
        onBuildAndInstall: DesktopSourceUpdater.canBuildLocally()
            ? () {
                Navigator.of(ctx).pop();
                UpdateManager().showSourceBuildDialog(
                  context,
                  repo: _repo,
                  commitSha: commit.sha,
                  title: 'Build & Install ${commit.shortSha}',
                );
              }
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final aheadCount = _comparison?.aheadBy ?? 0;
    final localWorkspace = AppBuildInfo.resolveWorkspaceDir();

    return AnymeXScaffold(
      showHeader: true,
      headerTitle: 'Version History',
      body: Builder(
        builder: (ctx) => Column(
          children: [
            SizedBox(height: AnymeXHeaderScope.of(ctx)),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.source_rounded, size: 16),
                        label: Text(_repo.slug),
                        onPressed: _showRepoPicker,
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.alt_route_rounded, size: 16),
                        label: Text(_repo.branch),
                        onPressed: _showBranchPicker,
                      ),
                      if (_currentVersion.isNotEmpty)
                        Chip(
                          avatar: const Icon(Icons.tag_rounded, size: 15),
                          label: Text(
                            _installedCommit != null
                                ? 'v$_currentVersion · ${AppBuildInfo.shortSha(_installedCommit!)}'
                                : 'v$_currentVersion',
                          ),
                        ),
                      if (DesktopSourceUpdater.canBuildLocally() &&
                          localWorkspace != null)
                        ActionChip(
                          avatar: const Icon(Icons.build_circle_outlined, size: 16),
                          label: const Text('Rebuild Local'),
                          onPressed: () => UpdateManager().showSourceBuildDialog(
                            context,
                            localWorkspaceDir: Directory(localWorkspace),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TabBar(
                    controller: _tabController,
                    tabs: [
                      const Tab(text: 'Releases'),
                      Tab(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('Commits'),
                            if (aheadCount > 0) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primary,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '+$aheadCount',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: cs.onPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  _buildReleasesTab(cs),
                  _buildCommitsTab(cs),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReleasesTab(ColorScheme cs) {
    if (_loadingReleases) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_releasesError != null) {
      return _buildErrorState(_releasesError!, () => _loadReleases(reset: true));
    }
    if (_releases.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AnymeXText('No published releases found on this repository.'),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _showRepoPicker,
              icon: const Icon(Icons.swap_horiz_rounded),
              label: const Text('Switch Repository'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadReleases(reset: true),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _releases.length + (_hasMoreReleases ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _releases.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: _loadingMoreReleases
                    ? const CircularProgressIndicator()
                    : OutlinedButton(
                        onPressed: () => _loadReleases(reset: false),
                        child: const Text('Load More Releases'),
                      ),
              ),
            );
          }

          final release = _releases[index];
          final cmp =
              AppBuildInfo.compareVersions(release.version, _currentVersion);
          final isCurrent = cmp == 0 ||
              (_installedCommit != null &&
                  release.commitSha != null &&
                  release.commitSha!
                      .toLowerCase()
                      .startsWith(_installedCommit!.toLowerCase()));
          final isLatest = index == 0;
          final desktopSel =
              (Platform.isMacOS || Platform.isWindows || Platform.isLinux)
                  ? pickDesktopAsset(release.assets)
                  : null;
          final assetSizeMb = desktopSel != null && desktopSel.asset.size > 0
              ? '${(desktopSel.asset.size / 1048576).toStringAsFixed(1)} MB'
              : null;
          final sections = parseReleaseNotes(release.notes);

          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: cs.surfaceContainer.opaque(0.55),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isCurrent
                    ? cs.primary.opaque(0.6)
                    : cs.outlineVariant.opaque(0.3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            release.tagName ?? 'v${release.version}',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (isCurrent)
                            _badge('Current', cs.primary, cs.onPrimary),
                          if (isLatest)
                            _badge(
                              'Latest',
                              cs.secondaryContainer,
                              cs.onSecondaryContainer,
                            ),
                          if (release.isPreRelease)
                            _badge(
                              'Pre-release',
                              cs.tertiaryContainer,
                              cs.onTertiaryContainer,
                            ),
                          if (release.commitSha != null)
                            _badge(
                              AppBuildInfo.shortSha(release.commitSha!),
                              cs.surfaceContainerHighest,
                              cs.onSurfaceVariant,
                            ),
                        ],
                      ),
                    ),
                    if (release.pageUrl.isNotEmpty)
                      IconButton(
                        tooltip: 'Open on GitHub',
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        onPressed: () => launchUrl(
                          Uri.parse(release.pageUrl),
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (release.publishedAt != null)
                      DateFormat.yMMMd().format(release.publishedAt!),
                    if (assetSizeMb != null) assetSizeMb,
                    if (release.assets.isNotEmpty)
                      '${release.assets.length} assets',
                  ].join(' · '),
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                if (release.notes.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  if (sections.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final sec in sections.take(3)) ...[
                          if (sec.title != null || sec.group != null)
                            Text(
                              sec.title ??
                                  switch (sec.group!) {
                                    ReleaseNotesGroup.features => 'Features',
                                    ReleaseNotesGroup.fixes => 'Fixes',
                                    ReleaseNotesGroup.other => 'Other',
                                  },
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: cs.primary,
                              ),
                            ),
                          for (final note in sec.notes.take(4))
                            Padding(
                              padding: const EdgeInsets.only(top: 2, bottom: 2),
                              child: Text(
                                '${note.isBullet ? '• ' : ''}${note.text.replaceAll('**', '')}',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                        ],
                      ],
                    )
                  else
                    Text(
                      release.notes.trim(),
                      maxLines: 6,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => _installRelease(release),
                      icon: Icon(
                        cmp > 0
                            ? Icons.system_update_rounded
                            : cmp == 0
                                ? Icons.refresh_rounded
                                : Icons.history_rounded,
                        size: 16,
                      ),
                      label: Text(
                        cmp > 0
                            ? 'Update'
                            : cmp == 0
                                ? 'Reinstall'
                                : 'Rollback / Install',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCommitsTab(ColorScheme cs) {
    if (_loadingCommits) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_commitsError != null) {
      return _buildErrorState(_commitsError!, () => _loadCommits(reset: true));
    }
    if (_commits.isEmpty) {
      return const Center(child: AnymeXText('No commits found on this branch.'));
    }

    final aheadShas =
        _comparison?.commits.map((c) => c.sha).toSet() ?? const <String>{};

    return RefreshIndicator(
      onRefresh: () => _loadCommits(reset: true),
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        itemCount: _commits.length + 1 + (_hasMoreCommits ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == 0) {
            return _buildCommitsStatusBanner(cs);
          }
          final commitIdx = index - 1;
          if (commitIdx == _commits.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: _loadingMoreCommits
                    ? const CircularProgressIndicator()
                    : OutlinedButton(
                        onPressed: () => _loadCommits(reset: false),
                        child: const Text('Load More Commits'),
                      ),
              ),
            );
          }

          final commit = _commits[commitIdx];
          final isCurrent = _installedCommit != null &&
              commit.sha
                  .toLowerCase()
                  .startsWith(_installedCommit!.toLowerCase());
          final isAhead = aheadShas.contains(commit.sha);

          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: cs.surfaceContainer.opaque(0.45),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isCurrent
                    ? cs.primary.opaque(0.6)
                    : cs.outlineVariant.opaque(0.25),
              ),
            ),
            child: ListTile(
              onTap: () => _showCommitDetails(commit),
              title: Text(
                commit.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _badge(
                      commit.shortSha,
                      cs.surfaceContainerHighest,
                      cs.onSurfaceVariant,
                    ),
                    if (isCurrent) _badge('Installed', cs.primary, cs.onPrimary),
                    if (isAhead && !isCurrent)
                      _badge('New', cs.tertiaryContainer, cs.onTertiaryContainer),
                    Text(
                      '${commit.authorName}${commit.date != null ? ' · ${DateFormat.MMMd().format(commit.date!)}' : ''}',
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCommitsStatusBanner(ColorScheme cs) {
    final ahead = _comparison?.aheadBy ?? 0;
    final headCommit = _commits.firstOrNull;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ahead > 0
            ? cs.primaryContainer.opaque(0.35)
            : cs.surfaceContainerHigh.opaque(0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: ahead > 0
              ? cs.primary.opaque(0.4)
              : cs.outlineVariant.opaque(0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ahead > 0
                ? '$ahead new commit${ahead == 1 ? '' : 's'} ahead on ${_repo.branch}'
                : _installedCommit != null
                    ? 'Up to date with ${_repo.branch} (${AppBuildInfo.shortSha(_installedCommit!)})'
                    : 'Tracking ${_repo.slug} (${_repo.branch})',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (headCommit != null && DesktopSourceUpdater.canBuildLocally())
                FilledButton.icon(
                  onPressed: () => UpdateManager().showSourceBuildDialog(
                    context,
                    repo: _repo,
                    commitSha: headCommit.sha,
                    title: 'Build & Install ${headCommit.shortSha}',
                  ),
                  icon: const Icon(Icons.build_rounded, size: 16),
                  label: Text('Build Latest (${headCommit.shortSha})'),
                ),
              if (_comparison != null && _comparison!.compareUrl.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => launchUrl(
                    Uri.parse(_comparison!.compareUrl),
                    mode: LaunchMode.externalApplication,
                  ),
                  icon: const Icon(Icons.compare_arrows_rounded, size: 16),
                  label: const Text('Compare on GitHub'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(String message, VoidCallback onRetry) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline_rounded, size: 40),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                ),
                OutlinedButton(
                  onPressed: _showRepoPicker,
                  child: const Text('Switch Repo'),
                ),
                OutlinedButton(
                  onPressed: _showBranchPicker,
                  child: const Text('Switch Branch'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg),
      ),
    );
  }
}

class _CommitDetailSheet extends StatefulWidget {
  const _CommitDetailSheet({
    required this.repo,
    required this.commit,
    required this.isInstalled,
    this.onBuildAndInstall,
  });

  final GitHubRepoSpec repo;
  final CommitInfo commit;
  final bool isInstalled;
  final VoidCallback? onBuildAndInstall;

  @override
  State<_CommitDetailSheet> createState() => _CommitDetailSheetState();
}

class _CommitDetailSheetState extends State<_CommitDetailSheet> {
  CommitInfo? _detailed;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail = await GitHubUpdateService.fetchCommitDetail(
        widget.repo,
        widget.commit.sha,
      );
      if (mounted) {
        setState(() {
          _detailed = detail ?? widget.commit;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _detailed = widget.commit;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = _detailed ?? widget.commit;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      builder: (ctx, scrollController) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: ListView(
          controller: scrollController,
          children: [
            Text(
              c.title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.copy_rounded, size: 14),
                  label: Text(c.shortSha),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: c.sha));
                    successSnackBar('Copied SHA ${c.shortSha}');
                  },
                ),
                Text(
                  '${c.authorName}${c.date != null ? ' · ${DateFormat.yMMMd().add_Hm().format(c.date!)}' : ''}',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                if (c.additions > 0 || c.deletions > 0)
                  Text(
                    '+${c.additions} / -${c.deletions}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
              ],
            ),
            if (c.body.isNotEmpty) ...[
              const SizedBox(height: 12),
              SelectableText(c.body, style: const TextStyle(fontSize: 13)),
            ],
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (widget.onBuildAndInstall != null)
                  FilledButton.icon(
                    onPressed: widget.onBuildAndInstall,
                    icon: const Icon(Icons.build_rounded, size: 16),
                    label: Text(
                      widget.isInstalled
                          ? 'Rebuild & Reinstall'
                          : 'Build & Install This Commit',
                    ),
                  ),
                if (c.url.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => launchUrl(
                      Uri.parse(c.url),
                      mode: LaunchMode.externalApplication,
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: const Text('View on GitHub'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Center(child: Padding(
                padding: EdgeInsets.all(16),
                child: CircularProgressIndicator(),
              ))
            else if (c.files.isNotEmpty) ...[
              Text(
                'Changed Files (${c.files.length})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
              const SizedBox(height: 8),
              for (final f in c.files.take(60))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          f.filename,
                          style: const TextStyle(
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '+${f.additions}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.green,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '-${f.deletions}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.redAccent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
