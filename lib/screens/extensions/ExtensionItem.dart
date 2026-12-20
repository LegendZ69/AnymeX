// ignore_for_file: invalid_use_of_protected_member

import 'package:anymex/l10n/l10n_extension.dart';
import 'dart:io';

import 'package:anymex/controllers/settings/settings.dart';
import 'package:anymex/controllers/source/source_controller.dart';
import 'package:anymex/screens/extensions/ExtensionList.dart';
import 'package:anymex/screens/extensions/ExtensionSettings/ExtensionSettings.dart';
import 'package:anymex/utils/extension_browser_url.dart';
import 'package:anymex/utils/extension_matching.dart';
import 'package:anymex/utils/function.dart';
import 'package:anymex/utils/language.dart';
import 'package:anymex/utils/logger.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_dialog.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_progress.dart';
import 'package:anymex/widgets/common/cloudflare_webview.dart';
import 'package:anymex/widgets/non_widgets/snackbar.dart';
import 'package:anymex_extension_runtime_bridge/Services/CloudStream/CloudStreamSourceMethods.dart';
import 'package:anymex_extension_runtime_bridge/anymex_extension_runtime_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:iconsax/iconsax.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:url_launcher/url_launcher.dart';

class ExtensionListTileWidget extends StatefulWidget {
  final Source source;
  final ItemType mediaType;
  final VoidCallback? onUpdate;
  final String? resolvedRepoUrl;
  final String? resolvedBaseUrl;
  final bool showInstalledBadge;

  const ExtensionListTileWidget({
    super.key,
    required this.source,
    required this.mediaType,
    this.onUpdate,
    this.resolvedRepoUrl,
    this.resolvedBaseUrl,
    this.showInstalledBadge = false,
  });

  @override
  State<ExtensionListTileWidget> createState() =>
      _ExtensionListTileWidgetState();
}

class _ExtensionListTileWidgetState extends State<ExtensionListTileWidget> {
  bool _isLoading = false;

  Source? _findInstalledMatch() {
    final list = switch (widget.mediaType) {
      ItemType.manga => sourceController.installedMangaExtensions,
      ItemType.anime => sourceController.installedExtensions,
      ItemType.novel => sourceController.installedNovelExtensions,
    };
    return findMatchingInstalledSource(widget.source, list);
  }

  Future<void> _handleInstall() async {
    if (_isLoading) return;
    _setLoading(true);
    try {
      await widget.source.install();
      await sourceController.refreshSourceState(
        widget.source,
        fallbackType: widget.mediaType,
      );
      widget.onUpdate?.call();
    } catch (e) {
      Logger.i(e.toString());
    } finally {
      _setLoading(false);
    }
  }

  Future<void> _handleUpdate() async {
    if (_isLoading) return;
    _setLoading(true);
    try {
      final target = _findInstalledMatch() ?? widget.source;
      final manager = getSourceManager(target);
      await manager.updateSource(target);
      await sourceController.refreshSourceState(
        target,
        fallbackType: widget.mediaType,
      );
      widget.onUpdate?.call();
    } catch (e) {
      Logger.i(e.toString());
    } finally {
      _setLoading(false);
    }
  }

  Future<void> _handleUninstall() async {
    if (_isLoading) return;
    _setLoading(true);
    try {
      final target = _findInstalledMatch() ?? widget.source;
      Logger.i("Uninstalling => ${target.id}");
      await target.uninstall();
      await sourceController.refreshSourceState(
        target,
        fallbackType: widget.mediaType,
      );
      widget.onUpdate?.call();
    } catch (e) {
      Logger.i("Uninstall Failed => ${e.toString()}");
      errorSnackBar(
        'Failed to delete ${widget.source.name ?? 'extension'}',
      );
    } finally {
      _setLoading(false);
    }
  }

  void _handleOpenInBrowser(String url) {
    if (_isLoading) return;
    context.openPrivacyBrowser(url: url);
  }

  Future<void> _handleOpenInExternalBrowser(String url) async {
    if (_isLoading) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final unavailableMsg = context.l10n.baseUrlNotAvailableForThis;
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        errorSnackBar(unavailableMsg);
      }
    } catch (e) {
      Logger.i('Failed to open external browser for $url: $e');
      errorSnackBar('Failed to open browser');
    }
  }

  void _setLoading(bool value) {
    if (mounted) setState(() => _isLoading = value);
  }

  Future<void> _handleOpenSettings() async {
    final source = _findInstalledMatch() ?? widget.source;
    if (source is CloudStreamSource && source.hasSettings) {
      await CloudStreamSourceMethods(source).openNativeSettings();
    } else {
      navigate(() => SourcePreferenceScreen(source: source));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.colors;

    Widget buildMainIcon(Source source) {
      final primaryIcon = source.iconUrl ?? '';
      final iconUrl =
          primaryIcon.isNotEmpty ? primaryIcon : (widget.source.iconUrl ?? '');
      if (iconUrl.isEmpty) {
        return Container(
          height: 50,
          width: 50,
          alignment: Alignment.center,
          child: Icon(Icons.extension_rounded, color: theme.primary, size: 24),
        );
      }

      return AnymeXImage(
        imageUrl: iconUrl,
        fit: BoxFit.cover,
        width: 50,
        height: 50,
        radius: 0,
      );
    }

    Widget buildManagerBadge(Source source) {
      final badgeUrl = source.managerIcon;

      return Container(
        height: 19,
        width: 19,
        decoration: BoxDecoration(
          color: theme.surface,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        padding: const EdgeInsets.all(3),
        child: ClipOval(
          child: AnymeXImage(
            imageUrl: badgeUrl,
            height: 13,
            width: 13,
            radius: 0,
          ),
        ),
      );
    }

    return Obx(() {
      final installedMatch = _findInstalledMatch();
      final isInstalled = installedMatch != null;
      final effectiveSource = installedMatch ?? widget.source;
      final updateAvailable =
          isInstalled && sourceController.extensionHasUpdate(effectiveSource);
      final rawVersion = effectiveSource.version ?? 'Unknown';
      final version = rawVersion.toLowerCase().startsWith('v')
          ? rawVersion
          : 'v$rawVersion';
      final showRepoBadge = Get.isRegistered<Settings>() &&
          Get.find<Settings>().showExtensionRepoBadge.value;
      final repoUrl = (widget.source.repo?.trim().isNotEmpty ?? false)
          ? widget.source.repo!.trim()
          : (effectiveSource.repo?.trim().isNotEmpty ?? false)
              ? effectiveSource.repo!.trim()
              : (widget.resolvedRepoUrl ?? '');
      final repoCreator = (showRepoBadge && repoUrl.isNotEmpty)
          ? formatExtensionRepoCreator(repoUrl)
          : '';
      final browserUrl = resolveExtensionBrowserUrl(
        effectiveSource,
        fallbackBaseUrl: resolveExtensionBrowserUrl(
          widget.source,
          fallbackBaseUrl: widget.resolvedBaseUrl,
        ),
      );
      final isUpdating = _isLoading ||
          sourceController.updatingSourceIds
              .contains(widget.source.id?.toString()) ||
          sourceController.updatingSourceIds
              .contains(effectiveSource.id?.toString());

      return Container(
        margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
        decoration: BoxDecoration(
          color: theme.surfaceContainerHighest.withOpacity(0.35),
          borderRadius: BorderRadius.circular(18),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              height: 50,
              width: 50,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.10),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        color: theme.surfaceContainerHighest.withOpacity(0.55),
                        child: buildMainIcon(effectiveSource),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: -3,
                    right: -3,
                    child: buildManagerBadge(effectiveSource),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnymeXText(
                    effectiveSource.name ?? widget.source.name ?? '',
                    style: TextStyle(
                      color: theme.onSurface,
                      fontFamily: 'Linotte',
                      fontWeight: FontWeight.w600,
                      fontSize: 14.5,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Wrap(
                        spacing: 2,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: theme.secondary,
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(8),
                                right: Radius.circular(5),
                              ),
                            ),
                            child: AnymeXText(
                              completeLanguageName(
                                      effectiveSource.lang?.toLowerCase() ?? '')
                                  .toUpperCase(),
                              style: TextStyle(
                                fontFamily: 'Linotte',
                                fontSize: 10.0,
                                color: theme.secondary.computeLuminance() > 0.5
                                    ? Colors.black
                                    : Colors.white,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: theme.tertiary,
                              borderRadius: const BorderRadius.horizontal(
                                left: Radius.circular(5),
                                right: Radius.circular(8),
                              ),
                            ),
                            child: AnymeXText(
                              version.toUpperCase(),
                              style: TextStyle(
                                fontFamily: 'Linotte',
                                fontSize: 10.0,
                                color: theme.tertiary.computeLuminance() > 0.5
                                    ? Colors.black
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (widget.showInstalledBadge && isInstalled)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: theme.primary.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.check_rounded,
                                size: 11,
                                color: theme.primary,
                              ),
                              const SizedBox(width: 3),
                              AnymeXText(
                                context.l10n.extensionsInstalled.toUpperCase(),
                                style: TextStyle(
                                  fontFamily: 'Linotte',
                                  fontWeight: FontWeight.w600,
                                  fontSize: 10.0,
                                  color: theme.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (repoCreator.isNotEmpty)
                        Tooltip(
                          message: repoUrl,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () {
                              Clipboard.setData(ClipboardData(text: repoUrl));
                              snackBar(
                                  context.l10n.copiedRepoUrl(repoCreator));
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: theme.primaryContainer,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: AnymeXText(
                                repoCreator,
                                style: TextStyle(
                                  fontFamily: 'Linotte',
                                  fontWeight: FontWeight.w600,
                                  fontSize: 10.0,
                                  color: theme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (effectiveSource.isNsfw == true)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: theme.error,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: AnymeXText(
                            '18+',
                            style: TextStyle(
                              fontFamily: 'Linotte',
                              fontWeight: FontWeight.w600,
                              fontSize: 10.0,
                              color: theme.error.computeLuminance() > 0.5
                                  ? Colors.black
                                  : Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            isUpdating
                ? const SizedBox(
                    height: 40,
                    width: 40,
                    child: Center(
                      child: AnymeXProgressIndicator(strokeWidth: 2.0),
                    ),
                  )
                : _buildTrailing(
                    effectiveSource,
                    isInstalled,
                    updateAvailable,
                    browserUrl,
                    theme,
                  ),
          ],
        ),
      );
    });
  }

  Widget _buildTrailing(
    Source effectiveSource,
    bool isInstalled,
    bool updateAvailable,
    String? browserUrl,
    ColorScheme theme,
  ) {
    final host = browserUrl != null ? Uri.tryParse(browserUrl)?.host : null;
    final browserTooltip = (host != null && host.isNotEmpty)
        ? '${context.l10n.openInBrowser} ($host)'
        : context.l10n.openInBrowser;

    final actions = <_ActionSpec>[];

    if (!isInstalled) {
      if (browserUrl != null) {
        actions.add(
          _ActionSpec(
            icon: Icons.public_rounded,
            color: theme.secondary,
            tooltip: browserTooltip,
            iconSize: 18,
            onTap: () => _handleOpenInBrowser(browserUrl),
            onSecondaryTap: () => _handleOpenInExternalBrowser(browserUrl),
            onLongPress: () => _handleOpenInExternalBrowser(browserUrl),
          ),
        );
      }
      actions.add(
        _ActionSpec(
          icon: Icons.download_rounded,
          color: theme.primary,
          tooltip: context.l10n.download,
          onTap: _handleInstall,
        ),
      );
    } else {
      final hasSettings =
          (effectiveSource is CloudStreamSource && Platform.isAndroid) ||
              effectiveSource is CloudStreamSource == false;

      if (updateAvailable) {
        actions.add(
          _ActionSpec(
            icon: Icons.refresh_rounded,
            color: theme.tertiary,
            tooltip: context.l10n.update,
            onTap: _handleUpdate,
          ),
        );
      }
      if (browserUrl != null) {
        actions.add(
          _ActionSpec(
            icon: Icons.public_rounded,
            color: theme.primary,
            tooltip: browserTooltip,
            iconSize: 18,
            onTap: () => _handleOpenInBrowser(browserUrl),
            onSecondaryTap: () => _handleOpenInExternalBrowser(browserUrl),
          ),
        );
      }
      actions.add(
        _ActionSpec(
          icon: Iconsax.trash,
          color: theme.error,
          tooltip: context.l10n.delete,
          iconSize: 17,
          onTap: () => _onActionTap(false),
        ),
      );
      if (hasSettings) {
        actions.add(
          _ActionSpec(
            icon: Iconsax.setting,
            color: theme.secondary,
            tooltip: context.l10n.settings,
            iconSize: 17,
            onTap: _handleOpenSettings,
          ),
        );
      }
    }

    if (actions.length == 1) {
      final action = actions.first;
      return _actionButton(
        icon: action.icon,
        color: action.color,
        tooltip: action.tooltip,
        onTap: action.onTap,
        onSecondaryTap: action.onSecondaryTap,
        onLongPress: action.onLongPress,
        iconSize: action.iconSize,
        borderRadius: BorderRadius.circular(30),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 2),
          _actionButton(
            icon: actions[i].icon,
            color: actions[i].color,
            tooltip: actions[i].tooltip,
            onTap: actions[i].onTap,
            onSecondaryTap: actions[i].onSecondaryTap,
            onLongPress: actions[i].onLongPress,
            iconSize: actions[i].iconSize,
            borderRadius: i == 0
                ? const BorderRadius.horizontal(
                    left: Radius.circular(18),
                    right: Radius.circular(5),
                  )
                : (i == actions.length - 1
                    ? const BorderRadius.horizontal(
                        left: Radius.circular(5),
                        right: Radius.circular(18),
                      )
                    : BorderRadius.circular(5)),
          ),
        ],
      ],
    );
  }

  void _onActionTap(bool updateAvailable) {
    if (_isLoading) return;

    if (updateAvailable) {
      _handleUpdate();
    } else {
      AnymeXDialog(
        title: context.l10n.deleteExtension,
        message: context.l10n.areYouSureYouWantToDeleteThis,
        onConfirm: _handleUninstall,
        confirmText: context.l10n.delete,
        cancelText: context.l10n.cancel,
      ).show(context);
    }
  }
}

class _ActionSpec {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback? onSecondaryTap;
  final VoidCallback? onLongPress;
  final double iconSize;

  const _ActionSpec({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
    this.onSecondaryTap,
    this.onLongPress,
    this.iconSize = 19,
  });
}

Widget _actionButton({
  required IconData icon,
  required Color color,
  required String tooltip,
  required VoidCallback onTap,
  VoidCallback? onSecondaryTap,
  VoidCallback? onLongPress,
  double iconSize = 19,
  required BorderRadius borderRadius,
}) {
  return Tooltip(
    message: tooltip,
    child: Material(
      color: color.withValues(alpha: 0.7),
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onSecondaryTap: onSecondaryTap,
        onLongPress: onLongPress,
        borderRadius: borderRadius,
        child: SizedBox(
          height: 38,
          width: 38,
          child: Icon(icon, size: iconSize, color: Colors.black),
        ),
      ),
    ),
  );
}
