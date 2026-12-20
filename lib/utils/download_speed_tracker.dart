import 'dart:collection';

class _ByteSample {
  int timestampMs;
  int bytes;

  _ByteSample(this.timestampMs, this.bytes);
}

class _TaskSpeedState {
  int startedAtMs;
  int lastTotalBytes = 0;
  int windowBytes = 0;
  final Queue<_ByteSample> samples = Queue<_ByteSample>();

  _TaskSpeedState(this.startedAtMs);
}

/// Sliding-window instantaneous throughput meter for concurrent downloads.
///
/// Tracks per-task byte deltas over a short rolling window (default 1.5s) so
/// parallel page/segment completions never drop bytes and live speed responds
/// immediately on download start and decays cleanly to 0 B/s on stalls.
class DownloadSpeedTracker {
  final int windowMs;
  final int minSpanMs;
  final Map<String, _TaskSpeedState> _tasks = {};

  DownloadSpeedTracker({
    this.windowMs = 1500,
    this.minSpanMs = 250,
  });

  int _now(int? nowMs) => nowMs ?? DateTime.now().millisecondsSinceEpoch;

  void markStarted(String taskId, {int? nowMs}) {
    final now = _now(nowMs);
    _tasks[taskId] = _TaskSpeedState(now);
  }

  /// Records a monotonically increasing byte total for [taskId] and returns
  /// the current instantaneous throughput in bytes/sec.
  double recordTotalBytes(String taskId, int totalBytes, {int? nowMs}) {
    final now = _now(nowMs);
    final state = _tasks.putIfAbsent(taskId, () => _TaskSpeedState(now));
    if (totalBytes > state.lastTotalBytes) {
      final delta = totalBytes - state.lastTotalBytes;
      state.lastTotalBytes = totalBytes;
      _appendDelta(state, delta, now);
    } else if (totalBytes < state.lastTotalBytes && totalBytes > 0) {
      // Handle retries that reset the worker's counter cleanly.
      state.lastTotalBytes = totalBytes;
      _appendDelta(state, totalBytes, now);
    }
    return _computeSpeed(state, now);
  }

  /// Records an incremental byte delta for [taskId] and returns the current
  /// instantaneous throughput in bytes/sec.
  double recordDeltaBytes(String taskId, int deltaBytes, {int? nowMs}) {
    final now = _now(nowMs);
    final state = _tasks.putIfAbsent(taskId, () => _TaskSpeedState(now));
    if (deltaBytes > 0) {
      state.lastTotalBytes += deltaBytes;
      _appendDelta(state, deltaBytes, now);
    }
    return _computeSpeed(state, now);
  }

  void _appendDelta(_TaskSpeedState state, int delta, int now) {
    if (state.samples.isNotEmpty && state.samples.last.timestampMs == now) {
      state.samples.last.bytes += delta;
    } else {
      state.samples.addLast(_ByteSample(now, delta));
    }
    state.windowBytes += delta;
    _evictExpired(state, now);
  }

  void _evictExpired(_TaskSpeedState state, int now) {
    final cutoff = now - windowMs;
    while (state.samples.isNotEmpty && state.samples.first.timestampMs < cutoff) {
      final expired = state.samples.removeFirst();
      state.windowBytes -= expired.bytes;
    }
    if (state.windowBytes < 0 || state.samples.isEmpty) {
      state.windowBytes = 0;
    }
  }

  double _computeSpeed(_TaskSpeedState state, int now) {
    _evictExpired(state, now);
    if (state.windowBytes <= 0 || state.samples.isEmpty) {
      return 0.0;
    }
    final elapsedMs = (now - state.startedAtMs).clamp(minSpanMs, windowMs);
    return (state.windowBytes * 1000.0) / elapsedMs;
  }

  double getSpeed(String taskId, {int? nowMs}) {
    final state = _tasks[taskId];
    if (state == null) return 0.0;
    return _computeSpeed(state, _now(nowMs));
  }

  int getTotalBytes(String taskId) => _tasks[taskId]?.lastTotalBytes ?? 0;

  bool hasTask(String taskId) => _tasks.containsKey(taskId);

  Iterable<String> get trackedTaskIds => _tasks.keys;

  double totalSpeed(Iterable<String> taskIds, {int? nowMs}) {
    final now = _now(nowMs);
    var sum = 0.0;
    for (final id in taskIds) {
      sum += getSpeed(id, nowMs: now);
    }
    return sum;
  }

  Map<String, double> snapshotAll({int? nowMs}) {
    final now = _now(nowMs);
    final result = <String, double>{};
    for (final entry in _tasks.entries) {
      result[entry.key] = _computeSpeed(entry.value, now);
    }
    return result;
  }

  void clear(String taskId) {
    _tasks.remove(taskId);
  }

  void clearAll() {
    _tasks.clear();
  }

  static String formatSpeed(double bytesPerSec, {String zeroLabel = '0 KB/s'}) {
    if (bytesPerSec <= 0 || !bytesPerSec.isFinite) {
      return zeroLabel;
    }
    if (bytesPerSec < 1024) {
      return '${bytesPerSec.toStringAsFixed(0)} B/s';
    }
    if (bytesPerSec < 1024 * 1024) {
      return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
    }
    if (bytesPerSec < 1024 * 1024 * 1024) {
      return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(2)} MB/s';
    }
    return '${(bytesPerSec / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB/s';
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
