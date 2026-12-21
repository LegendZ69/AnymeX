import 'dart:io';

import 'package:anymex/services/koharu/koharu_controller.dart';
import 'package:anymex/services/koharu/koharu_transfer.dart';
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/reveal_in_file_manager.dart';
import 'package:anymex/utils/theme_extensions.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_image.dart';
import 'package:anymex/widgets/anymex_widgets/anymex_text.dart';
import 'package:flutter/material.dart';
import 'package:hugeicons/hugeicons.dart';

/// Reusable card showing live progress, throughput, and controls for a
/// background Better Koharu send or local-library sync transfer.
class KoharuTransferCard extends StatelessWidget {
  const KoharuTransferCard({
    super.key,
    required this.task,
    required this.koharu,
    this.compact = false,
  });

  final KoharuTransferTask task;
  final KoharuController koharu;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = context.colors;
    final speed = koharu.getTransferSpeed(task.id);
    final progress = task.progress;

    Color accentColor = theme.primary;
    IconData statusIcon = Icons.downloading_rounded;
    if (task.isCompleted) {
      accentColor = Colors.green.shade400;
      statusIcon = Icons.check_circle_rounded;
    } else if (task.isFailed) {
      accentColor = task.isProjectLockedError ? Colors.amber : theme.error;
      statusIcon = task.isProjectLockedError
          ? Icons.lock_rounded
          : Icons.error_outline_rounded;
    } else if (task.isCancelled) {
      accentColor = theme.onSurface.opaque(0.45);
      statusIcon = Icons.cancel_outlined;
    }

    final thumbWidth = compact ? 38.0 : 46.0;
    final thumbHeight = compact ? 52.0 : 64.0;

    return Container(
      margin: EdgeInsets.only(bottom: compact ? 8 : 12),
      padding: EdgeInsets.all(compact ? 11 : 14),
      decoration: BoxDecoration(
        color: theme.surfaceContainer.opaque(compact ? 0.52 : 0.35),
        borderRadius: BorderRadius.circular(compact ? 14 : 18),
        border: Border.all(
          color: task.isActive
              ? theme.primary.opaque(0.28)
              : theme.outline.opaque(0.14),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildThumb(theme, thumbWidth, thumbHeight),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnymeXText(
                      task.projectName,
                      variant: TextVariant.bold,
                      size: compact ? 13 : 14.5,
                      maxLines: 1,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: theme.primaryContainer.opaque(0.4),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                task.kind == KoharuTransferKind.sendToKoharu
                                    ? Icons.translate_rounded
                                    : Icons.download_done_rounded,
                                size: 10.5,
                                color: theme.primary,
                              ),
                              const SizedBox(width: 3),
                              AnymeXText(
                                task.shortKindLabel,
                                size: 10,
                                variant: TextVariant.bold,
                                color: theme.primary,
                              ),
                            ],
                          ),
                        ),
                        if (task.subtitle != null &&
                            task.subtitle!.trim().isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: theme.surfaceContainerHighest.opaque(0.45),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: AnymeXText(
                              task.subtitle!,
                              size: 10,
                              color: theme.onSurface.opaque(0.7),
                              maxLines: 1,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (task.isActive)
                Tooltip(
                  message: 'Cancel transfer',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => koharu.cancelTransfer(task.id),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: theme.errorContainer.opaque(0.35),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: theme.error,
                      ),
                    ),
                  ),
                )
              else
                Tooltip(
                  message: 'Dismiss',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => koharu.dismissTransfer(task.id),
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: theme.surfaceContainerHighest.opaque(0.45),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: theme.onSurface.opaque(0.55),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (task.isActive) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                backgroundColor: theme.surfaceContainerHighest.opaque(0.4),
                valueColor: AlwaysStoppedAnimation(theme.primary),
                minHeight: 4,
              ),
            ),
            const SizedBox(height: 6),
          ],
          Row(
            children: [
              Icon(statusIcon, size: 13, color: accentColor),
              const SizedBox(width: 5),
              Expanded(
                child: AnymeXText(
                  task.statusText,
                  size: 11,
                  color: accentColor,
                  variant: TextVariant.semiBold,
                  maxLines: 1,
                ),
              ),
              if (task.isActive && speed > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: theme.primaryContainer.opaque(0.3),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        HugeIcons.strokeRoundedFlash,
                        size: 10.5,
                        color: theme.primary,
                      ),
                      const SizedBox(width: 3),
                      AnymeXText(
                        DownloadSpeedTracker.formatSpeed(speed),
                        size: 10,
                        variant: TextVariant.bold,
                        color: theme.primary,
                      ),
                    ],
                  ),
                ),
              ],
              if (task.isActive && progress != null) ...[
                const SizedBox(width: 6),
                AnymeXText(
                  '${(progress * 100).round().clamp(0, 100)}%',
                  size: 10.5,
                  variant: TextVariant.bold,
                  color: theme.primary,
                ),
              ],
            ],
          ),
          if (task.isFailed &&
              task.errorMessage != null &&
              task.errorMessage!.isNotEmpty) ...[
            const SizedBox(height: 4),
            AnymeXText(
              task.errorMessage!,
              size: 10.5,
              color: (task.isProjectLockedError ? Colors.amber : theme.error)
                  .opaque(0.85),
              maxLines: 2,
            ),
          ],
          if (task.isFinished) _buildFinishedActions(theme),
        ],
      ),
    );
  }

  Widget _buildFinishedActions(ColorScheme theme) {
    final chips = <Widget>[];

    if (task.isCompleted &&
        task.kind == KoharuTransferKind.sendToKoharu &&
        task.resultProjectPath != null) {
      chips.add(
        _actionChip(
          label: 'Open Koharu',
          icon: Icons.open_in_new_rounded,
          color: theme.primary,
          onTap: () => koharu.bridge.launchKoharu(
            koharu.settings.value,
            projectPath: task.resultProjectPath,
          ),
        ),
      );
    }

    if (task.isCompleted &&
        canRevealInFileManager &&
        task.resultProjectPath != null) {
      chips.add(
        _actionChip(
          label: Platform.isMacOS ? 'Finder' : 'Reveal',
          icon: Icons.folder_open_rounded,
          color: theme.onSurface.opaque(0.75),
          onTap: () => revealInFileManager(task.resultProjectPath!),
        ),
      );
    }

    if (task.isFailed && task.isProjectLockedError && task.onCreateCopy != null) {
      chips.add(
        _actionChip(
          label: 'Create Copy',
          icon: Icons.file_copy_outlined,
          color: theme.primary,
          onTap: () => koharu.createCopyForLockedTransfer(task.id),
        ),
      );
    } else if ((task.isFailed || task.isCancelled) && task.onRetry != null) {
      chips.add(
        _actionChip(
          label: 'Retry',
          icon: Icons.refresh_rounded,
          color: theme.primary,
          onTap: () => koharu.retryTransfer(task.id),
        ),
      );
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: chips,
      ),
    );
  }

  Widget _actionChip({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.opaque(0.14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.opaque(0.28)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
            AnymeXText(
              label,
              size: 10.5,
              variant: TextVariant.bold,
              color: color,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThumb(ColorScheme theme, double width, double height) {
    final poster = task.poster?.trim() ?? '';
    if (poster.isNotEmpty) {
      if (poster.startsWith('http://') || poster.startsWith('https://')) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: AnymeXImage(
            imageUrl: poster,
            width: width,
            height: height,
            radius: 9,
            fit: BoxFit.cover,
          ),
        );
      }
      final file = File(poster);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Image.file(
            file,
            width: width,
            height: height,
            fit: BoxFit.cover,
          ),
        );
      }
    }

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: theme.primary.opaque(0.14),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Icon(
        task.kind == KoharuTransferKind.sendToKoharu
            ? Icons.translate_rounded
            : Icons.download_done_rounded,
        color: theme.primary,
        size: compact ? 18 : 22,
      ),
    );
  }
}
