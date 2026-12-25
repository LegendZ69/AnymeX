import 'package:flutter/foundation.dart';

/// Type of background Better Koharu transfer operation.
enum KoharuTransferKind {
  sendToKoharu,
  syncToLocalLibrary,
}

/// Lifecycle state for a background Better Koharu transfer.
enum KoharuTransferStatus {
  queued,
  running,
  completed,
  failed,
  cancelled,
}

/// Exception thrown internally when a Koharu transfer is cancelled by the user.
class KoharuTransferCancelledException implements Exception {
  const KoharuTransferCancelledException([
    this.message = 'Transfer cancelled.',
  ]);

  final String message;

  @override
  String toString() => message;
}

/// Cooperative cancellation token for Koharu network downloads and local syncs.
class KoharuTransferCancellationToken {
  bool _isCancelled = false;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _isCancelled;

  void throwIfCancelled() {
    if (_isCancelled) {
      throw const KoharuTransferCancelledException();
    }
  }

  void addListener(VoidCallback listener) {
    if (_isCancelled) {
      try {
        listener();
      } catch (_) {}
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final copy = List<VoidCallback>.from(_listeners);
    _listeners.clear();
    for (final cb in copy) {
      try {
        cb();
      } catch (_) {}
    }
  }
}

/// Live observable state for a background Better Koharu send or sync operation.
class KoharuTransferTask {
  KoharuTransferTask({
    required this.id,
    required this.kind,
    required this.mangaTitle,
    required this.mediaId,
    required this.projectName,
    this.subtitle,
    this.poster,
    this.extensionName,
    this.chapterCount = 1,
    this.chapterKeys = const [],
    this.status = KoharuTransferStatus.running,
    this.statusText = 'Preparing...',
    this.completedUnits = 0,
    this.totalUnits = 0,
    this.progress,
    this.downloadedBytes = 0,
    this.speedBytesPerSec = 0.0,
    this.isBackgrounded = false,
    this.errorMessage,
    this.isProjectLockedError = false,
    this.resultProjectPath,
    this.resultSummary,
    DateTime? createdAt,
    this.completedAt,
    KoharuTransferCancellationToken? cancelToken,
    this.onRetry,
    this.onCreateCopy,
  })  : createdAt = createdAt ?? DateTime.now(),
        cancelToken = cancelToken ?? KoharuTransferCancellationToken();

  final String id;
  final KoharuTransferKind kind;
  final String mangaTitle;
  final String mediaId;
  final String projectName;
  final String? subtitle;
  final String? poster;
  final String? extensionName;
  final int chapterCount;
  final List<String> chapterKeys;
  final DateTime createdAt;
  final KoharuTransferCancellationToken cancelToken;

  /// Optional retry handler that queues a fresh attempt for this task.
  Future<KoharuTransferTask?> Function()? onRetry;

  /// Optional copy handler when the target `.khr` project is locked in Koharu.
  Future<KoharuTransferTask?> Function()? onCreateCopy;

  KoharuTransferStatus status;
  String statusText;
  int completedUnits;
  int totalUnits;
  double? progress;
  int downloadedBytes;
  double speedBytesPerSec;
  bool isBackgrounded;
  String? errorMessage;
  bool isProjectLockedError;
  String? resultProjectPath;
  String? resultSummary;
  DateTime? completedAt;

  bool get isQueued => status == KoharuTransferStatus.queued;
  bool get isRunning => status == KoharuTransferStatus.running;
  bool get isActive => isQueued || isRunning;
  bool get isCompleted => status == KoharuTransferStatus.completed;
  bool get isFailed => status == KoharuTransferStatus.failed;
  bool get isCancelled => status == KoharuTransferStatus.cancelled;
  bool get isFinished => isCompleted || isFailed || isCancelled;

  String get titleLabel => switch (kind) {
        KoharuTransferKind.sendToKoharu => 'Sending to Better Koharu',
        KoharuTransferKind.syncToLocalLibrary => 'Syncing to Local Library',
      };

  String get shortKindLabel => switch (kind) {
        KoharuTransferKind.sendToKoharu => 'Koharu Send',
        KoharuTransferKind.syncToLocalLibrary => 'Koharu Sync',
      };
}
