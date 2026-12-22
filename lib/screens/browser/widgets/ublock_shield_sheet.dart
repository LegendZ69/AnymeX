import 'package:anymex/services/browser/browser_privacy_settings.dart';
import 'package:anymex/services/browser/ublock_engine.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

class BlockedRequestEvent {
  const BlockedRequestEvent({
    required this.url,
    required this.host,
    required this.category,
    required this.timestamp,
  });

  final String url;
  final String host;
  final String category;
  final DateTime timestamp;
}

class UblockShieldSheet extends StatefulWidget {
  const UblockShieldSheet({
    super.key,
    required this.currentHost,
    required this.settings,
    required this.pageBlockedCount,
    required this.sessionBlockedCount,
    required this.blockedLog,
    required this.onSettingsChanged,
    required this.onUpdateFilterLists,
    required this.onStartElementZapper,
    required this.onSyncCookies,
    required this.onBurnAllData,
    required this.onClearBlockedLog,
  });

  final String currentHost;
  final BrowserPrivacySettings settings;
  final int pageBlockedCount;
  final int sessionBlockedCount;
  final List<BlockedRequestEvent> blockedLog;
  final Future<void> Function(BrowserPrivacySettings next) onSettingsChanged;
  final Future<({int updated, int failed})> Function(
    void Function(String status) onStatus,
  ) onUpdateFilterLists;
  final VoidCallback onStartElementZapper;
  final VoidCallback onSyncCookies;
  final VoidCallback onBurnAllData;
  final VoidCallback onClearBlockedLog;

  @override
  State<UblockShieldSheet> createState() => _UblockShieldSheetState();
}

class _UblockShieldSheetState extends State<UblockShieldSheet>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController = TabController(length: 3, vsync: this);
  late BrowserPrivacySettings _settings = widget.settings;
  late final TextEditingController _customFiltersCtrl =
      TextEditingController(text: widget.settings.customFilters);

  bool _updatingLists = false;
  String _updateStatus = '';

  @override
  void dispose() {
    _tabController.dispose();
    _customFiltersCtrl.dispose();
    super.dispose();
  }

  Future<void> _applySettings(BrowserPrivacySettings next) async {
    setState(() => _settings = next);
    await widget.onSettingsChanged(next);
  }

  String get _normalizedHost =>
      BrowserPrivacySettings.normalizeHost(widget.currentHost);

  bool get _isSiteProtected =>
      _settings.ublockEnabled &&
      (_normalizedHost.isEmpty || !_settings.isHostPaused(_normalizedHost));

  Future<void> _toggleCurrentSitePower() async {
    if (_normalizedHost.isEmpty) {
      await _applySettings(
        _settings.copyWith(ublockEnabled: !_settings.ublockEnabled),
      );
      return;
    }
    if (!_settings.ublockEnabled) {
      final nextPaused = Set<String>.from(_settings.pausedHosts)
        ..remove(_normalizedHost);
      await _applySettings(
        _settings.copyWith(ublockEnabled: true, pausedHosts: nextPaused),
      );
      return;
    }
    final nextPaused = Set<String>.from(_settings.pausedHosts);
    if (nextPaused.contains(_normalizedHost)) {
      nextPaused.remove(_normalizedHost);
    } else {
      nextPaused.add(_normalizedHost);
    }
    await _applySettings(_settings.copyWith(pausedHosts: nextPaused));
  }

  Future<void> _runListUpdate() async {
    if (_updatingLists) return;
    setState(() {
      _updatingLists = true;
      _updateStatus = 'Downloading official uBlock Origin lists...';
    });
    final res = await widget.onUpdateFilterLists((status) {
      if (mounted) setState(() => _updateStatus = status);
    });
    if (!mounted) return;
    setState(() {
      _updatingLists = false;
      _updateStatus = res.failed == 0
          ? 'Updated ${res.updated} filter list(s).'
          : 'Updated ${res.updated} list(s), ${res.failed} failed.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final baseTheme = Theme.of(context);
    final oled = _settings.pureOledBlack;
    final cs = oled
        ? baseTheme.colorScheme.copyWith(
            brightness: Brightness.dark,
            surface: Colors.black,
            surfaceContainerLowest: Colors.black,
            surfaceContainerLow: const Color(0xFF07070A),
            surfaceContainer: Colors.black,
            surfaceContainerHigh: const Color(0xFF0C0C10),
            surfaceContainerHighest: const Color(0xFF14141A),
            onSurface: Colors.white,
            onSurfaceVariant: const Color(0xFFA8A8B3),
            outlineVariant: const Color(0xFF24242C),
          )
        : baseTheme.colorScheme;
    final snapshot = UblockEngine.instance.currentSnapshot;
    final totalRules = snapshot?.totalRuleCount ?? 0;

    return Theme(
      data: oled
          ? baseTheme.copyWith(
              brightness: Brightness.dark,
              colorScheme: cs,
              scaffoldBackgroundColor: Colors.black,
              canvasColor: Colors.black,
            )
          : baseTheme,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
        child: Material(
          color: cs.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: oled
                ? BorderSide(color: Colors.white.withValues(alpha: 0.16))
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                color: cs.surfaceContainer,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: _isSiteProtected
                                ? const Color(0xFFD32F2F).withValues(alpha: 0.16)
                                : cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            Icons.shield_rounded,
                            size: 20,
                            color: _isSiteProtected
                                ? const Color(0xFFE53935)
                                : cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'uBlock Origin & Max Privacy',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                _normalizedHost.isEmpty
                                    ? '${NumberFormat.decimalPattern().format(totalRules)} active rules'
                                    : '$_normalizedHost · ${NumberFormat.decimalPattern().format(totalRules)} rules',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurfaceVariant,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TabBar(
                      controller: _tabController,
                      tabs: [
                        const Tab(text: 'Shield'),
                        const Tab(text: 'Filter Lists'),
                        Tab(text: 'Log (${widget.blockedLog.length})'),
                      ],
                    ),
                  ],
                ),
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildShieldTab(cs, totalRules),
                    _buildFilterListsTab(cs),
                    _buildBlockedLogTab(cs),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShieldTab(ColorScheme cs, int totalRules) {
    final protected = _isSiteProtected;
    const activeAccent = Color(0xFFE53935);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // uBlock Origin Power Hero Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: protected
                ? activeAccent.withValues(alpha: 0.09)
                : cs.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: protected
                  ? activeAccent.withValues(alpha: 0.35)
                  : cs.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Row(
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(40),
                onTap: _toggleCurrentSitePower,
                child: Container(
                  width: 58,
                  height: 58,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: protected
                        ? activeAccent
                        : cs.surfaceContainerHighest,
                    boxShadow: protected
                        ? [
                            BoxShadow(
                              color: activeAccent.withValues(alpha: 0.35),
                              blurRadius: 14,
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(
                    Icons.power_settings_new_rounded,
                    size: 30,
                    color: protected ? Colors.white : cs.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      protected
                          ? 'uBlock Origin Active'
                          : (_settings.ublockEnabled
                              ? 'Paused on $_normalizedHost'
                              : 'uBlock Origin Disabled'),
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Blocked on page: ${widget.pageBlockedCount} · Session total: ${widget.sessionBlockedCount}',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Tap power to ${protected ? 'pause' : 'resume'} on ${_normalizedHost.isEmpty ? 'all sites' : _normalizedHost}',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onStartElementZapper();
              },
              icon: const Icon(Icons.bolt_rounded, size: 16),
              label: const Text('Element Zapper'),
            ),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onSyncCookies();
              },
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text('Sync Cookies'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: cs.error,
              ),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onBurnAllData();
              },
              icon: const Icon(Icons.local_fire_department_rounded, size: 16),
              label: const Text('Burn Site Data'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          'MAX PRIVACY SHIELDS',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('uBlock Origin Ad & Tracker Blocker'),
          subtitle: const Text(
            'Native WebKit WKContentRuleList + runtime network shield',
          ),
          value: _settings.ublockEnabled,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(ublockEnabled: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Cosmetic Filtering'),
          subtitle: const Text('Collapse ad slots, sponsored boxes, and overlays'),
          value: _settings.cosmeticFiltering,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(cosmeticFiltering: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Anti-Fingerprinting Shield (Cloudflare-Safe)'),
          subtitle: const Text(
            'Canvas/WebGL/Audio noise, GPC, DNT & Privacy Sandbox block (preserves Turnstile)',
          ),
          value: _settings.antiFingerprinting,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(antiFingerprinting: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Block WebRTC IP Leaks'),
          subtitle: const Text('Prevents sites from probing local or VPN-bypassing IPs'),
          value: _settings.blockWebRtcLeak,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(blockWebRtcLeak: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Strip URL Tracking Parameters'),
          subtitle: const Text('Removes utm_*, fbclid, gclid, igshid, ttclid & 60+ trackers'),
          value: _settings.stripTrackingParams,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(stripTrackingParams: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('HTTPS-Only Upgrade'),
          subtitle: const Text('Automatically upgrades insecure HTTP requests to HTTPS'),
          value: _settings.httpsOnlyUpgrade,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(httpsOnlyUpgrade: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Block Popups & Popunders'),
          subtitle: const Text('Suppresses ad popups & uninitiated window.open redirects'),
          value: _settings.blockPopups,
          onChanged: (v) => _applySettings(_settings.copyWith(blockPopups: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Strict Referrer Policy'),
          subtitle: const Text(
            'Trims cross-site referrers to origin only (hides paths without breaking hotlink-protected images)',
          ),
          value: _settings.strictReferrer,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(strictReferrer: v)),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Open New Tabs in Private Mode'),
          subtitle: const Text(
            'Uses ephemeral non-persistent WebKit storage (no disk cookies/cache)',
          ),
          value: _settings.privateTabsByDefault,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(privateTabsByDefault: v)),
        ),
        const SizedBox(height: 14),
        Text(
          'APPEARANCE · PURE OLED BLACK',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Pure OLED Black Mode'),
          subtitle: const Text(
            'True #000000 browser UI, native dark WebKit backing, and zero white flash',
          ),
          value: _settings.pureOledBlack,
          onChanged: (v) =>
              _applySettings(_settings.copyWith(pureOledBlack: v)),
        ),
        if (_settings.pureOledBlack)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('Darken Web Pages to Pure #000000'),
            subtitle: const Text(
              'Adapts light & gray websites to true OLED black while preserving manga, images & video',
            ),
            value: _settings.oledDarkenWebPages,
            onChanged: (v) =>
                _applySettings(_settings.copyWith(oledDarkenWebPages: v)),
          ),
        if (_settings.pureOledBlack &&
            _settings.oledDarkenWebPages &&
            _normalizedHost.isNotEmpty)
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('Disable OLED page darkening on $_normalizedHost'),
            subtitle: const Text(
              'Keep original page colors for this host only',
            ),
            value: _settings.isHostOledExcluded(_normalizedHost),
            onChanged: (exclude) {
              final next = Set<String>.from(_settings.oledExcludedHosts);
              if (exclude) {
                next.add(_normalizedHost);
              } else {
                next.remove(_normalizedHost);
              }
              _applySettings(_settings.copyWith(oledExcludedHosts: next));
            },
          ),
        const SizedBox(height: 12),
        Text(
          'PRIVATE SEARCH ENGINE',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final engine in BrowserSearchEngine.values)
              ChoiceChip(
                label: Text(engine.label),
                selected: _settings.searchEngine == engine,
                onSelected: (_) =>
                    _applySettings(_settings.copyWith(searchEngine: engine)),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildFilterListsTab(ColorScheme cs) {
    final statuses = UblockEngine.instance.listStatuses;
    final snapshot = UblockEngine.instance.currentSnapshot;
    final fmt = NumberFormat.decimalPattern();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${fmt.format(snapshot?.totalNetworkRules ?? 0)} network · '
                      '${fmt.format(snapshot?.totalCosmeticRules ?? 0)} cosmetic',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                    if (_updateStatus.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          _updateStatus,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.primary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: _updatingLists ? null : _runListUpdate,
                icon: _updatingLists
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: Text(_updatingLists ? 'Updating...' : 'Update Now'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (final meta in UblockEngine.builtInLists) ...[
          Builder(
            builder: (_) {
              final enabled = _settings.enabledFilterLists.contains(meta.id);
              final status = statuses[meta.id];
              final count = status?.ruleCount ?? 0;
              final updatedStr = status?.lastUpdatedMs != null
                  ? ' · Updated ${DateFormat.MMMd().add_Hm().format(DateTime.fromMillisecondsSinceEpoch(status!.lastUpdatedMs!))}'
                  : (meta.isBundled ? ' · Bundled Offline' : ' · Not downloaded');
              return CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: enabled,
                title: Text(
                  meta.name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '${meta.description}\n${fmt.format(count)} rules$updatedStr',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
                onChanged: (v) {
                  final next = Set<String>.from(_settings.enabledFilterLists);
                  if (v == true) {
                    next.add(meta.id);
                  } else {
                    next.remove(meta.id);
                  }
                  _applySettings(_settings.copyWith(enabledFilterLists: next));
                },
              );
            },
          ),
          const Divider(height: 1),
        ],
        const SizedBox(height: 14),
        Text(
          'MY FILTERS (UBLOCK ORIGIN SYNTAX)',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: _customFiltersCtrl,
          maxLines: 5,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          decoration: const InputDecoration(
            hintText:
                '! Add custom uBlock Origin rules:\n||ads.example.com^\nexample.com##.promo-banner',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: () async {
              await _applySettings(
                _settings.copyWith(customFilters: _customFiltersCtrl.text),
              );
              if (mounted) {
                setState(() => _updateStatus = 'Custom filters saved & compiled.');
              }
            },
            icon: const Icon(Icons.check_rounded, size: 16),
            label: const Text('Apply Custom Filters'),
          ),
        ),
      ],
    );
  }

  Widget _buildBlockedLogTab(ColorScheme cs) {
    final log = widget.blockedLog;
    if (log.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 40,
                color: cs.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              const SizedBox(height: 10),
              Text(
                'No blocked runtime events logged on this tab yet.\nNative WebKit content rules also block ads silently at the network layer.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
          child: Row(
            children: [
              Text(
                '${log.length} blocked event(s)',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  widget.onClearBlockedLog();
                  setState(() {});
                },
                icon: const Icon(Icons.clear_all_rounded, size: 16),
                label: const Text('Clear'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            itemCount: log.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, idx) {
              final item = log[log.length - 1 - idx];
              return ListTile(
                dense: true,
                leading: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE53935).withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    item.category.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFFE53935),
                    ),
                  ),
                ),
                title: Text(
                  item.host.isNotEmpty ? item.host : item.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  item.url,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
                trailing: Text(
                  DateFormat.Hms().format(item.timestamp),
                  style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
