import 'dart:async';

import 'package:anymex/screens/extensions/ExtensionList.dart';
import 'package:anymex/screens/other_features.dart';
import 'package:anymex/services/extensions/extension_checker_models.dart';
import 'package:anymex/services/extensions/extension_checker_service.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_dialog.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_search_bar.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:anymex/widgets/common/anymex_pills.dart';
import 'package:anymex/widgets/common/anymex_scaffold.dart';
import 'package:anymex/widgets/common/cloudflare_webview.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

enum _CheckerTab {
  updates,
  missing,
  removed,
  mirrors,
  unlisted,
  allCurated,
  history,
}

class ExtensionCheckerPage extends StatefulWidget {
  const ExtensionCheckerPage({super.key});

  @override
  State<ExtensionCheckerPage> createState() => _ExtensionCheckerPageState();
}

class _ExtensionCheckerPageState extends State<ExtensionCheckerPage> {
  late final ExtensionCheckerController _controller;
  final _searchController = TextEditingController();
  final _searchQuery = ''.obs;
  final _activeTab = _CheckerTab.updates.obs;
  final _sourceFilter = Rxn<CuratedSourceId>();
  final _historySubTab = 0.obs; // 0 = Local Snapshots, 1 = Upstream Commits
  final _upstreamRepoFilter = 'all'.obs;
  final Set<String> _expandedSnapshots = <String>{};
  final Set<String> _expandedDiffs = <String>{};

  @override
  void initState() {
    super.initState();
    _controller = ExtensionCheckerController.to;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_controller.report.value == null && !_controller.isChecking.value) {
        unawaited(_runInitialCheck());
      }
    });
  }

  Future<void> _runInitialCheck() async {
    final res = await _controller.runCheck(refreshRepos: true);
    if (!mounted || res == null) return;
    if (res.updates.isNotEmpty) {
      _activeTab.value = _CheckerTab.updates;
    } else if (res.missingInstallable.any((e) => e.hasInstallableMissing)) {
      _activeTab.value = _CheckerTab.missing;
    } else if (res.removed.isNotEmpty) {
      _activeTab.value = _CheckerTab.removed;
    } else {
      _activeTab.value = _CheckerTab.allCurated;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _openUrl(String url, {bool external = false}) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    if (external) {
      final uri = Uri.tryParse(trimmed);
      if (uri != null) {
        unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
      }
      return;
    }
    context.openPrivacyBrowser(url: trimmed);
  }

  void _confirmUninstall(MatchedExtensionRecord record, {String? reason}) {
    AnymeXDialog(
      title: 'Uninstall ${record.name}?',
      message: reason != null
          ? '$reason\n\nRemove ${record.name} (${record.displayVersion}) from Better AnymeX?'
          : 'Remove ${record.name} (${record.displayVersion}) from Better AnymeX?',
      confirmText: 'Uninstall',
      cancelText: 'Cancel',
      onConfirm: () {
        unawaited(_controller.uninstallExtension(record));
      },
    ).show(context);
  }

  void _confirmInstallAllMissing(ExtensionCheckerReport report) {
    final seen = <String>{};
    final targets = <MatchedExtensionRecord>[];
    for (final site in report.missingInstallable) {
      for (final match in site.matches) {
        if (!match.isInstalled &&
            match.availableSource != null &&
            seen.add(match.stableKey)) {
          targets.add(match);
        }
      }
    }
    if (targets.isEmpty) return;
    final preview = targets.take(8).map((e) => '• ${e.name}').join('\n');
    final extra = targets.length > 8 ? '\n…and ${targets.length - 8} more' : '';
    AnymeXDialog(
      title: 'Install ${targets.length} Missing Extensions?',
      message:
          'Install all available extensions matching the curated lists & mirrors:\n\n$preview$extra',
      confirmText: 'Install All',
      cancelText: 'Cancel',
      onConfirm: () {
        unawaited(_controller.installMissingExtensions(targets));
      },
    ).show(context);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return AnymeXScaffold(
      body: Column(
        children: [
          NestedHeader(
            title: 'Extension Checker',
            action: Obx(() {
              final checking = _controller.isChecking.value;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PopupMenuButton<CuratedSourceId>(
                    tooltip: 'Open curated index',
                    icon: Icon(
                      Icons.public_rounded,
                      color: colors.primary,
                      size: 20,
                    ),
                    onSelected: (source) => _openUrl(source.sourceUrl),
                    itemBuilder: (context) => [
                      for (final src in CuratedSourceId.values)
                        PopupMenuItem(
                          value: src,
                          child: Row(
                            children: [
                              const Icon(Icons.open_in_new_rounded, size: 16),
                              const SizedBox(width: 8),
                              Text(src.label),
                            ],
                          ),
                        ),
                    ],
                  ),
                  IconButton(
                    tooltip: 'Refresh curated lists & repos',
                    onPressed: checking
                        ? null
                        : () => unawaited(
                              _controller.runCheck(refreshRepos: true),
                            ),
                    icon: checking
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.primary,
                            ),
                          )
                        : Icon(
                            Icons.refresh_rounded,
                            color: colors.primary,
                            size: 21,
                          ),
                  ),
                ],
              );
            }),
          ),
          Expanded(
            child: Obx(() {
              final report = _controller.report.value;
              final checking = _controller.isChecking.value;

              return Column(
                children: [
                  _buildSummaryHeader(colors, report, checking),
                  if (_controller.isBulkUpdating.value &&
                      _controller.bulkProgress.value.isNotEmpty)
                    _buildBulkBanner(colors, _controller.bulkProgress.value),
                  if (report != null && report.sourceErrors.isNotEmpty)
                    _buildSourceErrorsBanner(colors, report.sourceErrors),
                  _buildTabBar(colors, report),
                  if (_activeTab.value != _CheckerTab.history) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: AnymeXSearchBar(
                        controller: _searchController,
                        hintText: 'Filter sites, mirrors, domains, or extensions…',
                        onChanged: (v) => _searchQuery.value = v.trim(),
                        onClear: () {
                          _searchController.clear();
                          _searchQuery.value = '';
                        },
                      ),
                    ),
                    if (_activeTab.value == _CheckerTab.allCurated ||
                        _activeTab.value == _CheckerTab.missing ||
                        _activeTab.value == _CheckerTab.mirrors)
                      _buildSourceFilterChips(colors),
                  ],
                  const SizedBox(height: 8),
                  Expanded(
                    child: _buildBody(colors, report, checking),
                  ),
                ],
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryHeader(
    ColorScheme colors,
    ExtensionCheckerReport? report,
    bool checking,
  ) {
    final installableMissingCount = report?.missingExtensionCount ?? 0;
    final missingTabCount = report?.missingInstallable.length ?? 0;
    final updateCount = report?.updates.length ?? 0;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh.opaque(0.45, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: colors.outlineVariant.opaque(0.28, iReallyMeanIt: true),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnymeXText.bold(
                      'EverythingMoe Raws + FMHY ★ Manga',
                      size: 14,
                      color: colors.onSurface,
                    ),
                    const SizedBox(height: 2),
                    AnymeXText.regular(
                      checking && _controller.statusMessage.value.isNotEmpty
                          ? _controller.statusMessage.value
                          : report == null
                              ? 'Checks curated manga/manhwa raw indexes, mirrors, updates, removals & version history.'
                              : '${report.installedCuratedCount}/${report.totalCuratedSites} sites covered · ${report.totalMirrors} mirrors · Checked ${_formatTime(report.checkedAt)}',
                      size: 11.5,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
              if (report != null && updateCount > 0) ...[
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _controller.isBulkUpdating.value
                      ? null
                      : () => unawaited(_controller.updateAll()),
                  icon: const Icon(Icons.system_update_alt_rounded, size: 16),
                  label: Text('Update All ($updateCount)'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (report != null && installableMissingCount > 0) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _controller.isBulkUpdating.value
                      ? null
                      : () => _confirmInstallAllMissing(report),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text('Install Missing ($installableMissingCount)'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (report != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _statPill(
                  colors,
                  label: 'Updates',
                  value: '${report.updates.length}',
                  accent: report.updates.isNotEmpty
                      ? colors.primary
                      : colors.onSurfaceVariant,
                  onTap: () => _activeTab.value = _CheckerTab.updates,
                ),
                _statPill(
                  colors,
                  label: 'Missing / Latest',
                  value: '$missingTabCount',
                  accent: missingTabCount > 0
                      ? Colors.amber.shade400
                      : colors.onSurfaceVariant,
                  onTap: () => _activeTab.value = _CheckerTab.missing,
                ),
                _statPill(
                  colors,
                  label: 'Removed',
                  value: '${report.removed.length}',
                  accent: report.removed.isNotEmpty
                      ? colors.error
                      : colors.onSurfaceVariant,
                  onTap: () => _activeTab.value = _CheckerTab.removed,
                ),
                _statPill(
                  colors,
                  label: 'Mirrors',
                  value: '${report.mirrorResults.length}',
                  accent: Colors.cyan.shade400,
                  onTap: () => _activeTab.value = _CheckerTab.mirrors,
                ),
                _statPill(
                  colors,
                  label: 'Unlisted',
                  value: '${report.unlisted.length}',
                  accent: Colors.purple.shade300,
                  onTap: () => _activeTab.value = _CheckerTab.unlisted,
                ),
                _statPill(
                  colors,
                  label: 'Snapshots',
                  value: '${_controller.history.length}',
                  accent: colors.secondary,
                  onTap: () {
                    _activeTab.value = _CheckerTab.history;
                    unawaited(_controller.loadUpstreamCommitHistory());
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _statPill(
    ColorScheme colors, {
    required String label,
    required String value,
    required Color accent,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: accent.opaque(0.12, iReallyMeanIt: true),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accent.opaque(0.28, iReallyMeanIt: true)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnymeXText.bold(value, size: 12, color: accent),
            const SizedBox(width: 5),
            AnymeXText.regular(label, size: 11.5, color: colors.onSurface),
          ],
        ),
      ),
    );
  }

  Widget _buildBulkBanner(ColorScheme colors, String text) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.primaryContainer.opaque(0.45, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AnymeXText.semiBold(text, size: 12, color: colors.onSurface),
          ),
        ],
      ),
    );
  }

  Widget _buildSourceErrorsBanner(
    ColorScheme colors,
    Map<CuratedSourceId, String> errors,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.errorContainer.opaque(0.35, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.error.opaque(0.35, iReallyMeanIt: true),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 16, color: colors.error),
          const SizedBox(width: 8),
          Expanded(
            child: AnymeXText.regular(
              'Some curated lists failed to load (${errors.keys.map((e) => e.shortLabel).join(', ')}). Prior baseline preserved.',
              size: 11.5,
              color: colors.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar(ColorScheme colors, ExtensionCheckerReport? report) {
    final items = [
      (
        tab: _CheckerTab.updates,
        label: 'Updates (${report?.updates.length ?? 0})',
        icon: Icons.system_update_alt_rounded,
      ),
      (
        tab: _CheckerTab.missing,
        label: 'Missing / Latest (${report?.missingInstallable.length ?? 0})',
        icon: Icons.new_releases_outlined,
      ),
      (
        tab: _CheckerTab.removed,
        label: 'Removed (${report?.removed.length ?? 0})',
        icon: Icons.delete_sweep_outlined,
      ),
      (
        tab: _CheckerTab.mirrors,
        label: 'Mirrors (${report?.mirrorResults.length ?? 0})',
        icon: Icons.alt_route_rounded,
      ),
      (
        tab: _CheckerTab.unlisted,
        label: 'Unlisted (${report?.unlisted.length ?? 0})',
        icon: Icons.extension_off_outlined,
      ),
      (
        tab: _CheckerTab.allCurated,
        label: 'All Curated (${report?.totalCuratedSites ?? 0})',
        icon: Icons.list_alt_rounded,
      ),
      (
        tab: _CheckerTab.history,
        label: 'Version History',
        icon: Icons.history_rounded,
      ),
    ];

    return AnymeXPills(
      scrollPadding: const EdgeInsets.symmetric(horizontal: 16),
      items: items
          .map(
            (e) => PillItem(
              label: e.label,
              icon: e.icon,
              isSelected: _activeTab.value == e.tab,
              onTap: () {
                _activeTab.value = e.tab;
                if (e.tab == _CheckerTab.history) {
                  unawaited(_controller.loadUpstreamCommitHistory());
                }
              },
            ),
          )
          .toList(),
    );
  }

  Widget _buildSourceFilterChips(ColorScheme colors) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: AnymeXPills(
        scrollPadding: const EdgeInsets.symmetric(horizontal: 16),
        items: [
          PillItem(
            label: 'All ${CuratedSourceId.values.length} Indexes',
            isSelected: _sourceFilter.value == null,
            onTap: () => _sourceFilter.value = null,
          ),
          for (final src in CuratedSourceId.values)
            PillItem(
              label: src.shortLabel,
              isSelected: _sourceFilter.value == src,
              onTap: () => _sourceFilter.value = src,
            ),
        ],
      ),
    );
  }

  Widget _buildBody(
    ColorScheme colors,
    ExtensionCheckerReport? report,
    bool checking,
  ) {
    if (_activeTab.value == _CheckerTab.history) {
      return _buildHistoryTab(colors);
    }

    if (report == null) {
      if (checking) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: colors.primary),
              const SizedBox(height: 14),
              AnymeXText.semiBold(
                _controller.statusMessage.value.isNotEmpty
                    ? _controller.statusMessage.value
                    : 'Checking curated lists & extension repos…',
                size: 13.5,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        );
      }
      return _emptyState(
        colors,
        icon: Icons.fact_check_outlined,
        title: _controller.lastError.value ?? 'Ready to check extensions',
        subtitle:
            "Tap Refresh to inspect EverythingMoe Raws, FMHY, Clara's Guide, Wotaku, JustIndex, mirrors, and your installed extensions.",
        actionLabel: 'Check Now',
        onAction: () => unawaited(_controller.runCheck(refreshRepos: true)),
      );
    }

    final q = _searchQuery.value.toLowerCase();
    final filterSrc = _sourceFilter.value;

    bool matchesSiteQuery(CuratedSiteCheckResult r) {
      if (filterSrc != null && r.entry.sourceId != filterSrc) return false;
      if (q.isEmpty) return true;
      if (r.entry.name.toLowerCase().contains(q)) return true;
      if (r.entry.primaryUrl.toLowerCase().contains(q)) return true;
      if (r.entry.mirrors.any(
        (m) =>
            m.label.toLowerCase().contains(q) ||
            m.url.toLowerCase().contains(q),
      )) {
        return true;
      }
      if (r.matches.any(
        (m) =>
            m.name.toLowerCase().contains(q) ||
            (m.pkgName?.toLowerCase().contains(q) ?? false) ||
            (m.baseUrl?.toLowerCase().contains(q) ?? false),
      )) {
        return true;
      }
      return false;
    }

    bool matchesExtQuery(MatchedExtensionRecord m) {
      if (q.isEmpty) return true;
      return m.name.toLowerCase().contains(q) ||
          (m.pkgName?.toLowerCase().contains(q) ?? false) ||
          (m.baseUrl?.toLowerCase().contains(q) ?? false) ||
          (m.curatedSiteName?.toLowerCase().contains(q) ?? false);
    }

    switch (_activeTab.value) {
      case _CheckerTab.updates:
        final items = report.updates.where(matchesExtQuery).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.check_circle_outline_rounded,
            title: 'All extensions are up to date',
            subtitle:
                'Every installed manga extension matches the latest version in your configured repositories.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) =>
              _buildStandaloneExtensionCard(colors, items[idx]),
        );

      case _CheckerTab.missing:
        final items = report.missingInstallable.where(matchesSiteQuery).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.verified_rounded,
            title: 'No missing extensions',
            subtitle:
                'All installable sites & mirrors from the curated lists are already installed.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) =>
              _buildCuratedSiteCard(colors, items[idx], focusMirrors: false),
        );

      case _CheckerTab.removed:
        final items = report.removed.where((r) {
          if (q.isEmpty) return true;
          if (r.title.toLowerCase().contains(q)) return true;
          if ((r.primaryUrl ?? '').toLowerCase().contains(q)) return true;
          if (r.extension != null && matchesExtQuery(r.extension!)) return true;
          return false;
        }).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.check_circle_outline_rounded,
            title: 'No removed or obsolete extensions',
            subtitle:
                'Nothing has been dropped from the 3 curated lists since your last snapshot, and all installed extensions remain active in repos.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) => _buildRemovedCard(colors, items[idx]),
        );

      case _CheckerTab.mirrors:
        final items = report.mirrorResults.where(matchesSiteQuery).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.alt_route_rounded,
            title: 'No mirror entries match your filter',
            subtitle: 'Clear the search or source filter to inspect all mirrors.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) =>
              _buildCuratedSiteCard(colors, items[idx], focusMirrors: true),
        );

      case _CheckerTab.unlisted:
        final items =
            report.unlisted.where((u) => matchesExtQuery(u.extension)).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.check_circle_outline_rounded,
            title: 'No unlisted extensions',
            subtitle:
                'Every installed manga extension matches one of the 3 curated lists or its mirrors.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) => _buildStandaloneExtensionCard(
            colors,
            items[idx].extension,
            badgeText: 'Not on the 3 curated lists',
          ),
        );

      case _CheckerTab.allCurated:
        final items = report.curatedResults.where(matchesSiteQuery).toList();
        if (items.isEmpty) {
          return _emptyState(
            colors,
            icon: Icons.search_off_rounded,
            title: 'No matching curated sites',
            subtitle: 'Try clearing the search query or switching source filters.',
          );
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          itemCount: items.length,
          itemBuilder: (context, idx) =>
              _buildCuratedSiteCard(colors, items[idx], focusMirrors: false),
        );

      case _CheckerTab.history:
        return _buildHistoryTab(colors);
    }
  }

  Widget _buildCuratedSiteCard(
    ColorScheme colors,
    CuratedSiteCheckResult result, {
    required bool focusMirrors,
  }) {
    final entry = result.entry;
    final activeMirrors = entry.activeMirrors;
    final retiredMirrors = entry.retiredMirrors;
    final communityLinks = entry.communityLinks;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.opaque(0.32, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: result.isNewlyAddedToList
              ? colors.primary.opaque(0.55, iReallyMeanIt: true)
              : result.hasUpdate
                  ? Colors.amber.withValues(alpha: 0.45)
                  : colors.outlineVariant.opaque(0.22, iReallyMeanIt: true),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _siteIcon(colors, entry.iconUrl, entry.isStarred),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        AnymeXText.bold(
                          entry.rank != null
                              ? '#${entry.rank} ${entry.name}'
                              : entry.name,
                          size: 14,
                          color: colors.onSurface,
                        ),
                        _tagBadge(
                          colors,
                          entry.sourceId.shortLabel,
                          colors.primary,
                        ),
                        if (entry.isStarred)
                          _tagBadge(colors, '★ Starred', Colors.amber.shade600),
                        if (entry.isNew || result.isNewlyAddedToList)
                          _tagBadge(
                            colors,
                            result.isNewlyAddedToList ? 'NEW IN LIST' : 'NEW',
                            Colors.green.shade500,
                          ),
                        if (result.hasMirrorChanges)
                          _tagBadge(
                            colors,
                            'MIRROR CHANGED',
                            Colors.cyan.shade400,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    InkWell(
                      onTap: () => _openUrl(entry.primaryUrl),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.link_rounded,
                            size: 13,
                            color: colors.primary,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: AnymeXText.regular(
                              entry.primaryUrl,
                              size: 11.5,
                              color: colors.primary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (result.primaryUrlChangedFrom != null) ...[
                      const SizedBox(height: 3),
                      AnymeXText.regular(
                        'Domain rotated from ${result.primaryUrlChangedFrom}',
                        size: 11,
                        color: Colors.amber.shade400,
                      ),
                    ],
                    if (entry.note != null && entry.note!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      AnymeXText.regular(
                        entry.note!,
                        size: 11.5,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Open in built-in Privacy Browser',
                onPressed: () => _openUrl(entry.primaryUrl),
                icon: Icon(
                  Icons.open_in_browser_rounded,
                  size: 19,
                  color: colors.onSurfaceVariant,
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if (activeMirrors.isNotEmpty ||
              retiredMirrors.isNotEmpty ||
              communityLinks.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final m in activeMirrors)
                  _mirrorChip(
                    colors,
                    mirror: m,
                    isNew: result.addedMirrors.contains(m.url),
                  ),
                if (focusMirrors || retiredMirrors.isNotEmpty)
                  for (final m in retiredMirrors)
                    _mirrorChip(colors, mirror: m, isNew: false),
                for (final m in communityLinks)
                  _mirrorChip(colors, mirror: m, isNew: false),
              ],
            ),
          ],
          if (result.removedMirrors.isNotEmpty) ...[
            const SizedBox(height: 6),
            AnymeXText.regular(
              'Dropped mirrors: ${result.removedMirrors.join(', ')}',
              size: 11,
              color: colors.error,
            ),
          ],
          const SizedBox(height: 10),
          if (result.matches.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: colors.surfaceContainer.opaque(0.45, iReallyMeanIt: true),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AnymeXText.regular(
                      'No matching extension found in your configured manga repos.',
                      size: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    onPressed: () => _openUrl(entry.primaryUrl),
                    child: const Text('Open Site'),
                  ),
                ],
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < result.matches.length; i++) ...[
                  _buildExtensionMatchRow(
                    colors,
                    result.matches[i],
                    siteEntry: entry,
                  ),
                  if (i < result.matches.length - 1) const SizedBox(height: 6),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _mirrorChip(
    ColorScheme colors, {
    required CuratedMirrorLink mirror,
    required bool isNew,
  }) {
    final color = mirror.isCommunity
        ? colors.onSurfaceVariant
        : mirror.retired
            ? colors.error.opaque(0.8, iReallyMeanIt: true)
            : isNew
                ? Colors.green.shade400
                : Colors.cyan.shade400;
    final host = Uri.tryParse(mirror.url)?.host ?? mirror.url;
    final prefix = mirror.retired
        ? 'Retired · '
        : isNew
            ? '+NEW · '
            : '';

    return InkWell(
      onTap: () => _openUrl(mirror.url),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.opaque(0.11, iReallyMeanIt: true),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.opaque(0.28, iReallyMeanIt: true)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              mirror.isCommunity
                  ? Icons.forum_outlined
                  : mirror.retired
                      ? Icons.link_off_rounded
                      : Icons.alt_route_rounded,
              size: 12,
              color: color,
            ),
            const SizedBox(width: 4),
            Text(
              '$prefix${mirror.label} ($host)',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: mirror.retired ? colors.onSurfaceVariant : colors.onSurface,
                decoration: mirror.retired ? TextDecoration.lineThrough : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showSyncUrlDialog(
    MatchedExtensionRecord ext,
    CuratedSiteEntry siteEntry,
  ) async {
    final candidates = rankCandidateSiteUrlsForExtension(
      currentBaseUrl: ext.baseUrl,
      entry: siteEntry,
    );
    if (candidates.isEmpty) return;

    var selectedUrl = candidates.first.url;
    final customController = TextEditingController(text: selectedUrl);
    final colors = context.colors;

    try {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AnymeXDialog(
            title: 'Update ${ext.name} URL',
            confirmText: 'Apply URL',
            cancelText: 'Cancel',
            onConfirm: () {
              final target = customController.text.trim().isNotEmpty
                  ? customController.text.trim()
                  : selectedUrl;
              unawaited(_controller.syncExtensionUrl(ext, target));
            },
            contentWidget: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnymeXText.regular(
                  'Current: ${ext.baseUrl ?? 'Unknown'}',
                  size: 11.5,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(height: 10),
                for (final candidate in candidates) ...[
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      setDialogState(() {
                        selectedUrl = candidate.url;
                        customController.text = candidate.url;
                      });
                    },
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: selectedUrl == candidate.url
                            ? colors.primary.opaque(0.16, iReallyMeanIt: true)
                            : colors.surfaceContainer.opaque(
                                0.5,
                                iReallyMeanIt: true,
                              ),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: selectedUrl == candidate.url
                              ? colors.primary
                              : colors.outlineVariant.opaque(
                                  0.3,
                                  iReallyMeanIt: true,
                                ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            selectedUrl == candidate.url
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_off_rounded,
                            size: 16,
                            color: selectedUrl == candidate.url
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AnymeXText.semiBold(
                                  candidate.url,
                                  size: 12,
                                  color: colors.onSurface,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                AnymeXText.regular(
                                  candidate.label,
                                  size: 10.5,
                                  color: colors.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                TextField(
                  controller: customController,
                  style: TextStyle(fontSize: 12, color: colors.onSurface),
                  decoration: InputDecoration(
                    labelText: 'Custom Base URL',
                    isDense: true,
                    filled: true,
                    fillColor:
                        colors.surfaceContainerHighest.opaque(0.35, iReallyMeanIt: true),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      customController.dispose();
    }
  }

  Widget _buildExtensionMatchRow(
    ColorScheme colors,
    MatchedExtensionRecord ext, {
    CuratedSiteEntry? siteEntry,
  }) {
    final busy = _controller.busyExtensionKeys.contains(ext.stableKey);
    final repoCreator = (ext.repoUrl != null && ext.repoUrl!.isNotEmpty)
        ? formatExtensionRepoCreator(ext.repoUrl!)
        : '';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceContainer.opaque(0.55, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _extensionIcon(colors, ext.iconUrl),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AnymeXText.semiBold(
                      ext.name,
                      size: 12.5,
                      color: colors.onSurface,
                    ),
                    _tagBadge(
                      colors,
                      ext.lang.toUpperCase(),
                      colors.secondary,
                    ),
                    _tagBadge(
                      colors,
                      ext.displayVersion,
                      ext.hasUpdate ? Colors.amber.shade600 : colors.primary,
                    ),
                    if (ext.matchedVia != 'primary')
                      _tagBadge(
                        colors,
                        'via ${ext.matchedVia}',
                        Colors.cyan.shade400,
                      ),
                    if (ext.domainDrifted)
                      _tagBadge(
                        colors,
                        'Domain drift: ${Uri.tryParse(ext.baseUrl ?? '')?.host ?? ext.baseUrl}',
                        Colors.orange.shade400,
                      ),
                    if (ext.isRemovedFromRepo)
                      _tagBadge(colors, 'Not in repos', colors.error),
                  ],
                ),
                const SizedBox(height: 2),
                AnymeXText.regular(
                  [
                    if (ext.pkgName != null) ext.pkgName!,
                    if (repoCreator.isNotEmpty) repoCreator,
                    if (ext.baseUrl != null) ext.baseUrl!,
                  ].join(' · '),
                  size: 10.5,
                  color: colors.onSurfaceVariant,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildActionButtons(colors, ext, busy, siteEntry: siteEntry),
        ],
      ),
    );
  }

  Widget _buildStandaloneExtensionCard(
    ColorScheme colors,
    MatchedExtensionRecord ext, {
    String? badgeText,
  }) {
    final busy = _controller.busyExtensionKeys.contains(ext.stableKey);
    final repoCreator = (ext.repoUrl != null && ext.repoUrl!.isNotEmpty)
        ? formatExtensionRepoCreator(ext.repoUrl!)
        : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.opaque(0.35, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: ext.hasUpdate
              ? colors.primary.opaque(0.45, iReallyMeanIt: true)
              : colors.outlineVariant.opaque(0.22, iReallyMeanIt: true),
        ),
      ),
      child: Row(
        children: [
          _extensionIcon(colors, ext.iconUrl, size: 42),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AnymeXText.bold(ext.name, size: 13.5, color: colors.onSurface),
                    _tagBadge(colors, ext.lang.toUpperCase(), colors.secondary),
                    _tagBadge(
                      colors,
                      ext.displayVersion,
                      ext.hasUpdate ? Colors.amber.shade600 : colors.primary,
                    ),
                    if (ext.curatedSiteName != null)
                      _tagBadge(
                        colors,
                        '${ext.curatedSourceId?.shortLabel ?? 'Curated'}: ${ext.curatedSiteName}',
                        colors.primary,
                      ),
                    if (badgeText != null)
                      _tagBadge(colors, badgeText, Colors.purple.shade300),
                    if (ext.isRemovedFromRepo)
                      _tagBadge(colors, 'Removed from repos', colors.error),
                  ],
                ),
                const SizedBox(height: 3),
                AnymeXText.regular(
                  [
                    if (ext.pkgName != null) ext.pkgName!,
                    if (repoCreator.isNotEmpty) repoCreator,
                    if (ext.baseUrl != null) ext.baseUrl!,
                  ].join(' · '),
                  size: 11,
                  color: colors.onSurfaceVariant,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _buildActionButtons(colors, ext, busy),
        ],
      ),
    );
  }

  Widget _buildRemovedCard(ColorScheme colors, RemovedExtensionRecord item) {
    final ext = item.extension;
    final busy = ext != null && _controller.busyExtensionKeys.contains(ext.stableKey);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.errorContainer.opaque(0.18, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: colors.error.opaque(0.35, iReallyMeanIt: true),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _extensionIcon(colors, ext?.iconUrl, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AnymeXText.bold(item.title, size: 13.5, color: colors.onSurface),
                    _tagBadge(colors, item.reason.label, colors.error),
                    if (item.sourceId != null)
                      _tagBadge(colors, item.sourceId!.shortLabel, colors.primary),
                    if (ext != null)
                      _tagBadge(colors, ext.displayVersion, colors.secondary),
                  ],
                ),
                if (item.primaryUrl != null && item.primaryUrl!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  AnymeXText.regular(
                    item.primaryUrl!,
                    size: 11,
                    color: colors.onSurfaceVariant,
                  ),
                ],
                if (item.mirrors.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final m in item.mirrors)
                        _mirrorChip(colors, mirror: m, isNew: false),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (ext != null && ext.isInstalled) ...[
            const SizedBox(width: 10),
            busy
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.error,
                    ),
                  )
                : FilledButton.tonalIcon(
                    onPressed: () =>
                        _confirmUninstall(ext, reason: item.reason.label),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 16,
                      color: colors.error,
                    ),
                    label: Text(
                      'Uninstall',
                      style: TextStyle(color: colors.error, fontSize: 12),
                    ),
                  ),
          ],
        ],
      ),
    );
  }

  Widget _buildActionButtons(
    ColorScheme colors,
    MatchedExtensionRecord ext,
    bool busy, {
    CuratedSiteEntry? siteEntry,
  }) {
    if (busy) {
      return SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: colors.primary,
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!ext.isInstalled && ext.availableSource != null)
          FilledButton.icon(
            onPressed: () => unawaited(_controller.installExtension(ext)),
            icon: const Icon(Icons.download_rounded, size: 15),
            label: const Text('Install'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              visualDensity: VisualDensity.compact,
            ),
          )
        else if (ext.isInstalled && ext.hasUpdate)
          FilledButton.icon(
            onPressed: () => unawaited(_controller.updateExtension(ext)),
            icon: const Icon(Icons.system_update_alt_rounded, size: 15),
            label: const Text('Update'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              visualDensity: VisualDensity.compact,
            ),
          )
        else if (ext.isInstalled &&
            ext.domainDrifted &&
            ext.installedSource != null &&
            siteEntry != null)
          FilledButton.tonalIcon(
            onPressed: () => unawaited(_showSyncUrlDialog(ext, siteEntry)),
            icon: const Icon(Icons.link_rounded, size: 15),
            label: const Text('Update URL'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              visualDensity: VisualDensity.compact,
            ),
          )
        else if (ext.isInstalled)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_rounded, size: 14, color: Colors.green.shade400),
                const SizedBox(width: 3),
                Text(
                  'Installed',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.green.shade400,
                  ),
                ),
              ],
            ),
          ),
        if (ext.isInstalled && ext.installedSource != null) ...[
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Uninstall ${ext.name}',
            onPressed: () => _confirmUninstall(ext),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: colors.error,
            ),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ],
    );
  }

  Widget _buildHistoryTab(ColorScheme colors) {
    return Obx(() {
      final sub = _historySubTab.value;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: AnymeXPills(
                    scrollPadding: EdgeInsets.zero,
                    items: [
                      PillItem(
                        label: 'Local Snapshots (${_controller.history.length})',
                        icon: Icons.timeline_rounded,
                        isSelected: sub == 0,
                        onTap: () => _historySubTab.value = 0,
                      ),
                      PillItem(
                        label:
                            'Upstream Commits (${_controller.upstreamCommits.length})',
                        icon: Icons.commit_rounded,
                        isSelected: sub == 1,
                        onTap: () {
                          _historySubTab.value = 1;
                          unawaited(_controller.loadUpstreamCommitHistory());
                        },
                      ),
                    ],
                  ),
                ),
                if (sub == 1)
                  IconButton(
                    tooltip: 'Refresh upstream commits',
                    onPressed: _controller.isLoadingUpstream.value
                        ? null
                        : () => unawaited(
                              _controller.loadUpstreamCommitHistory(force: true),
                            ),
                    icon: _controller.isLoadingUpstream.value
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.primary,
                            ),
                          )
                        : Icon(
                            Icons.refresh_rounded,
                            size: 19,
                            color: colors.primary,
                          ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: sub == 0
                ? _buildLocalSnapshotsList(colors)
                : _buildUpstreamCommitsList(colors),
          ),
        ],
      );
    });
  }

  Widget _buildLocalSnapshotsList(ColorScheme colors) {
    final snaps = _controller.history;
    if (snaps.isEmpty) {
      return _emptyState(
        colors,
        icon: Icons.history_rounded,
        title: 'No snapshots recorded yet',
        subtitle:
            'Run a check to capture your initial baseline of curated sites, mirrors, and installed extension versions.',
        actionLabel: 'Capture Baseline',
        onAction: () => unawaited(_controller.runCheck(refreshRepos: true)),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
      itemCount: snaps.length,
      itemBuilder: (context, idx) {
        final snap = snaps[idx];
        final expanded = _expandedSnapshots.contains(snap.id) || idx == 0;
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.opaque(0.32, iReallyMeanIt: true),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: colors.outlineVariant.opaque(0.24, iReallyMeanIt: true),
            ),
          ),
          child: Column(
            children: [
              InkWell(
                onTap: () {
                  setState(() {
                    if (_expandedSnapshots.contains(snap.id)) {
                      _expandedSnapshots.remove(snap.id);
                    } else {
                      _expandedSnapshots.add(snap.id);
                    }
                  });
                },
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      _tagBadge(
                        colors,
                        snap.trigger.toUpperCase(),
                        _triggerColor(colors, snap.trigger),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AnymeXText.semiBold(
                              snap.summary,
                              size: 13,
                              color: colors.onSurface,
                            ),
                            const SizedBox(height: 2),
                            AnymeXText.regular(
                              '${_formatDateTime(snap.timestamp)} · ${snap.changes.length} event(s)',
                              size: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        color: colors.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
              if (expanded && snap.changes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                  child: Column(
                    children: [
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                      for (final change in snap.changes)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _changeKindIcon(colors, change.kind),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    AnymeXText.semiBold(
                                      change.title,
                                      size: 12,
                                      color: colors.onSurface,
                                    ),
                                    if (change.detail.isNotEmpty)
                                      AnymeXText.regular(
                                        change.detail,
                                        size: 11,
                                        color: colors.onSurfaceVariant,
                                      ),
                                  ],
                                ),
                              ),
                              if (change.url != null && change.url!.isNotEmpty)
                                IconButton(
                                  onPressed: () => _openUrl(change.url!),
                                  icon: Icon(
                                    Icons.open_in_new_rounded,
                                    size: 14,
                                    color: colors.primary,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildUpstreamCommitsList(ColorScheme colors) {
    final loading = _controller.isLoadingUpstream.value;
    final allCommits = _controller.upstreamCommits;
    if (loading && allCommits.isEmpty) {
      return Center(
        child: CircularProgressIndicator(color: colors.primary),
      );
    }
    if (allCommits.isEmpty) {
      return _emptyState(
        colors,
        icon: Icons.commit_rounded,
        title: _controller.upstreamError.value ?? 'No upstream commits loaded',
        subtitle:
            'GitHub commit history for FMHY reading.md and your configured extension repositories appears here.',
        actionLabel: 'Load Commits',
        onAction: () =>
            unawaited(_controller.loadUpstreamCommitHistory(force: true)),
      );
    }

    final repoSlugs = <String>{
      for (final c in allCommits) c.repoSlug,
    }.toList();
    final selected = _upstreamRepoFilter.value;
    final filtered = selected == 'all'
        ? allCommits
        : allCommits.where((c) => c.repoSlug == selected).toList();

    return Column(
      children: [
        AnymeXPills(
          scrollPadding: const EdgeInsets.symmetric(horizontal: 16),
          items: [
            PillItem(
              label: 'All Repos (${allCommits.length})',
              isSelected: selected == 'all',
              onTap: () => _upstreamRepoFilter.value = 'all',
            ),
            for (final slug in repoSlugs)
              PillItem(
                label: slug,
                isSelected: selected == slug,
                onTap: () => _upstreamRepoFilter.value = slug,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            itemCount: filtered.length,
            itemBuilder: (context, idx) {
              final c = filtered[idx];
              final showDiff = _expandedDiffs.contains(c.sha);
              final diffText = _controller.fmhyDiffCache[c.sha];
              final loadingDiff = _controller.loadingDiffShas.contains(c.sha);

              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest
                      .opaque(0.32, iReallyMeanIt: true),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.outlineVariant.opaque(0.22, iReallyMeanIt: true),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _tagBadge(
                          colors,
                          c.label,
                          c.isFmhy ? Colors.amber.shade600 : colors.primary,
                        ),
                        const SizedBox(width: 6),
                        _tagBadge(colors, c.shortSha, colors.secondary),
                        const Spacer(),
                        AnymeXText.regular(
                          _formatIsoDate(c.date),
                          size: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    AnymeXText.semiBold(
                      c.message,
                      size: 12.5,
                      color: colors.onSurface,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        AnymeXText.regular(
                          'by ${c.author}',
                          size: 11,
                          color: colors.onSurfaceVariant,
                        ),
                        const Spacer(),
                        if (c.isFmhy)
                          TextButton.icon(
                            onPressed: () {
                              setState(() {
                                if (showDiff) {
                                  _expandedDiffs.remove(c.sha);
                                } else {
                                  _expandedDiffs.add(c.sha);
                                  unawaited(
                                    _controller.fetchFmhyCommitMangaDiff(c.sha),
                                  );
                                }
                              });
                            },
                            icon: Icon(
                              showDiff
                                  ? Icons.visibility_off_outlined
                                  : Icons.difference_outlined,
                              size: 15,
                            ),
                            label: Text(
                              showDiff ? 'Hide # Manga Diff' : 'View # Manga Diff',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                        TextButton.icon(
                          onPressed: () => _openUrl(c.htmlUrl, external: true),
                          icon: const Icon(Icons.open_in_new_rounded, size: 14),
                          label: const Text(
                            'GitHub',
                            style: TextStyle(fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                    if (showDiff) ...[
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.surface.opaque(0.75, iReallyMeanIt: true),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: loadingDiff && diffText == null
                            ? Row(
                                children: [
                                  SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: colors.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Text(
                                    'Loading docs/reading.md diff…',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                ],
                              )
                            : SelectableText.rich(
                                TextSpan(
                                  children: [
                                    for (final line in (diffText ?? '').split('\n'))
                                      TextSpan(
                                        text: '$line\n',
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 11,
                                          color: line.startsWith('+')
                                              ? Colors.green.shade400
                                              : line.startsWith('-')
                                                  ? colors.error
                                                  : colors.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _siteIcon(ColorScheme colors, String? iconUrl, bool isStarred) {
    if (iconUrl != null && iconUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: AnymeXImage(
          imageUrl: iconUrl,
          width: 34,
          height: 34,
          fit: BoxFit.cover,
          radius: 10,
        ),
      );
    }
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.primary.opaque(0.14, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        isStarred ? Icons.star_rounded : Icons.menu_book_rounded,
        size: 18,
        color: isStarred ? Colors.amber.shade400 : colors.primary,
      ),
    );
  }

  Widget _extensionIcon(
    ColorScheme colors,
    String? iconUrl, {
    double size = 34,
  }) {
    if (iconUrl != null && iconUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: AnymeXImage(
          imageUrl: iconUrl,
          width: size,
          height: size,
          fit: BoxFit.cover,
          radius: 10,
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.opaque(0.6, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(Icons.extension_rounded, size: size * 0.55, color: colors.primary),
    );
  }

  Widget _tagBadge(ColorScheme colors, String text, Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: accent.opaque(0.14, iReallyMeanIt: true),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: accent,
        ),
      ),
    );
  }

  Color _triggerColor(ColorScheme colors, String trigger) {
    return switch (trigger) {
      'install' || 'install_all' => Colors.green.shade400,
      'update' || 'update_all' => Colors.amber.shade500,
      'url_sync' => Colors.cyan.shade400,
      'uninstall' => colors.error,
      'baseline' => colors.secondary,
      _ => colors.primary,
    };
  }

  Widget _changeKindIcon(ColorScheme colors, String kind) {
    final (icon, color) = switch (kind) {
      'site_added' || 'mirror_added' || 'ext_installed' => (
          Icons.add_circle_outline_rounded,
          Colors.green.shade400,
        ),
      'site_removed' || 'mirror_removed' || 'ext_uninstalled' => (
          Icons.remove_circle_outline_rounded,
          colors.error,
        ),
      'ext_updated' || 'ext_update_detected' => (
          Icons.arrow_circle_up_rounded,
          Colors.amber.shade500,
        ),
      'ext_url_updated' || 'site_domain_changed' => (
          Icons.swap_horiz_rounded,
          Colors.cyan.shade400,
        ),
      _ => (Icons.info_outline_rounded, colors.primary),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Icon(icon, size: 15, color: color),
    );
  }

  Widget _emptyState(
    ColorScheme colors, {
    required IconData icon,
    required String title,
    required String subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: colors.onSurfaceVariant),
            const SizedBox(height: 12),
            AnymeXText.bold(
              title,
              size: 15,
              color: colors.onSurface,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            AnymeXText.regular(
              subtitle,
              size: 12.5,
              color: colors.onSurfaceVariant,
              textAlign: TextAlign.center,
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: onAction,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: Text(actionLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _formatDateTime(DateTime dt) {
    final y = dt.year.toString();
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$mo-$d ${_formatTime(dt)}';
  }

  String _formatIsoDate(String raw) {
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    return _formatDateTime(dt);
  }
}
