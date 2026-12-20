class _ScheduledItem<T> {
  final String taskId;
  final String seriesKey;
  final T payload;

  const _ScheduledItem({
    required this.taskId,
    required this.seriesKey,
    required this.payload,
  });
}

/// Fair parallel scheduler that runs multiple chapters/episodes concurrently
/// within a series AND balances slots across multiple series in parallel.
///
/// Within each series, chapters are always dispatched in FIFO enqueue order.
/// Across series, slots go to the eligible series with the fewest currently
/// active tasks (tie-broken by round-robin dispatch order), so queuing a large
/// series never starves newly queued series.
class ParallelSeriesScheduler<T> {
  final List<_ScheduledItem<T>> _pending = <_ScheduledItem<T>>[];
  final Map<String, Set<String>> _activeBySeries = <String, Set<String>>{};
  final Map<String, String> _activeSeriesByTask = <String, String>{};
  final Map<String, int> _lastDispatchedSeq = <String, int>{};
  int _dispatchSeq = 0;

  bool enqueue({
    required String taskId,
    required String seriesKey,
    required T payload,
  }) {
    if (_activeSeriesByTask.containsKey(taskId)) return false;
    if (_pending.any((item) => item.taskId == taskId)) return false;
    _pending.add(_ScheduledItem<T>(
      taskId: taskId,
      seriesKey: seriesKey,
      payload: payload,
    ));
    return true;
  }

  bool isRunning(String taskId) => _activeSeriesByTask.containsKey(taskId);

  bool isPending(String taskId) => _pending.any((item) => item.taskId == taskId);

  bool containsTask(String taskId) => isRunning(taskId) || isPending(taskId);

  int get runningCount => _activeSeriesByTask.length;

  int get pendingCount => _pending.length;

  int get activeSeriesCount => _activeBySeries.length;

  Set<String> get runningTaskIds => Set.unmodifiable(_activeSeriesByTask.keys);

  int runningCountForSeries(String seriesKey) =>
      _activeBySeries[seriesKey]?.length ?? 0;

  /// Marks [taskId] as running outside of [takeNextBatch] (e.g. direct retry or
  /// manual server selection). Returns false if already running.
  bool markRunning({required String taskId, required String seriesKey}) {
    if (_activeSeriesByTask.containsKey(taskId)) return false;
    _pending.removeWhere((item) => item.taskId == taskId);
    _activeSeriesByTask[taskId] = seriesKey;
    _activeBySeries.putIfAbsent(seriesKey, () => <String>{}).add(taskId);
    _lastDispatchedSeq[seriesKey] = ++_dispatchSeq;
    return true;
  }

  /// Releases a running slot for [taskId].
  void markFinished(String taskId) {
    final seriesKey = _activeSeriesByTask.remove(taskId);
    if (seriesKey == null) return;
    final set = _activeBySeries[seriesKey];
    if (set != null) {
      set.remove(taskId);
      if (set.isEmpty) {
        _activeBySeries.remove(seriesKey);
      }
    }
  }

  /// Removes pending tasks matching [test].
  void removePendingWhere(bool Function(String taskId, T payload) test) {
    _pending.removeWhere((item) => test(item.taskId, item.payload));
  }

  void removePendingTask(String taskId) {
    _pending.removeWhere((item) => item.taskId == taskId);
  }

  /// Selects and marks active as many pending items as fit within
  /// [maxConcurrentTasks] and [maxParallelSeries].
  ///
  /// If [shouldDrop] returns true for a pending item (e.g. cancelled/paused),
  /// it is discarded from the queue without consuming a slot.
  /// If [canStart] returns false for a pending item, that item is skipped for
  /// now and left in the queue.
  List<T> takeNextBatch({
    required int maxConcurrentTasks,
    required int maxParallelSeries,
    bool Function(T payload)? shouldDrop,
    bool Function(T payload)? canStart,
  }) {
    final effectiveMaxTasks = maxConcurrentTasks < 1 ? 1 : maxConcurrentTasks;
    final effectiveMaxSeries = maxParallelSeries < 1 ? 1 : maxParallelSeries;
    final dispatched = <T>[];

    if (shouldDrop != null) {
      _pending.removeWhere((item) => shouldDrop(item.payload));
    }

    while (runningCount < effectiveMaxTasks && _pending.isNotEmpty) {
      final canOpenNewSeries = activeSeriesCount < effectiveMaxSeries;

      // Pick the first pending item per eligible series so chapters remain in
      // enqueue order within each series.
      final firstIndexBySeries = <String, int>{};
      for (var i = 0; i < _pending.length; i++) {
        final item = _pending[i];
        if (firstIndexBySeries.containsKey(item.seriesKey)) continue;
        final isSeriesActive = _activeBySeries.containsKey(item.seriesKey);
        if (!isSeriesActive && !canOpenNewSeries) continue;
        if (canStart != null && !canStart(item.payload)) continue;
        firstIndexBySeries[item.seriesKey] = i;
      }

      if (firstIndexBySeries.isEmpty) break;

      String? bestSeries;
      int bestIndex = -1;
      int bestActiveCount = 1 << 30;
      int bestSeq = 1 << 30;

      for (final entry in firstIndexBySeries.entries) {
        final seriesKey = entry.key;
        final pendingIdx = entry.value;
        final activeForSeries = runningCountForSeries(seriesKey);
        final seq = _lastDispatchedSeq[seriesKey] ?? -1;

        final isBetter = bestSeries == null ||
            activeForSeries < bestActiveCount ||
            (activeForSeries == bestActiveCount && seq < bestSeq) ||
            (activeForSeries == bestActiveCount &&
                seq == bestSeq &&
                pendingIdx < bestIndex);

        if (isBetter) {
          bestSeries = seriesKey;
          bestIndex = pendingIdx;
          bestActiveCount = activeForSeries;
          bestSeq = seq;
        }
      }

      if (bestIndex < 0) break;
      final chosen = _pending.removeAt(bestIndex);
      _activeSeriesByTask[chosen.taskId] = chosen.seriesKey;
      _activeBySeries
          .putIfAbsent(chosen.seriesKey, () => <String>{})
          .add(chosen.taskId);
      _lastDispatchedSeq[chosen.seriesKey] = ++_dispatchSeq;
      dispatched.add(chosen.payload);
    }

    return dispatched;
  }

  void clear() {
    _pending.clear();
    _activeBySeries.clear();
    _activeSeriesByTask.clear();
    _lastDispatchedSeq.clear();
  }
}
