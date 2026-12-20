import 'dart:collection';
import 'dart:isolate';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:anymex/utils/image_header_inspector.dart';
import 'package:anymex_extension_runtime_bridge/Models/Source.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as path;
import 'package:pointycastle/export.dart';

class _WorkerHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)
      ..badCertificateCallback = (cert, host, port) => true;
  }
}

// GRABBED EVERYTHING FROM MANGAYOMI AND MODIFIED FOR ANYMEX, CREDIT TO MANGAYOMI TEAM FOR THE BASE IMPLEMENTATION

class PageUrl {
  final String url;
  final Map<String, String>? headers;
  final String? fileName;

  PageUrl({required this.url, this.headers, this.fileName});
}

class TsInfo {
  final String url;
  final String name;

  TsInfo({required this.url, required this.name});
}

class DownloadProgress {
  final int completed;
  final int total;
  final ItemType itemType;
  final PageUrl? pageUrl;
  final TsInfo? segment;
  final bool isCompleted;
  final int? bytes;

  DownloadProgress(this.completed, this.total, this.itemType,
      {this.pageUrl, this.segment, this.isCompleted = false, this.bytes});
}

class DownloadComplete {}

final downloadTaskCancellation = <String, bool>{};

class DownloadIsolatePool {
  static const int minPoolSize = 1;
  static const int maxPoolSize = 24;

  static DownloadIsolatePool? _instance;
  final Map<int, _PoolWorker> _workers = {};
  final Queue<_DownloadTask> _taskQueue = Queue();
  final Set<int> _availableWorkers = {};
  final Map<String, ReceivePort> _activeTaskReceivePorts = {};
  final Map<String, void Function(Exception)> _activeTaskErrorCallbacks = {};
  int _poolSize;
  int _nextWorkerId = 0;
  bool _initialized = false;
  Future<void>? _initializing;
  Future<void> _resizeQueue = Future<void>.value();

  DownloadIsolatePool._({int poolSize = 6})
      : _poolSize = poolSize.clamp(minPoolSize, maxPoolSize);

  static DownloadIsolatePool get instance {
    _instance ??= DownloadIsolatePool._();
    return _instance!;
  }

  int get poolSize => _poolSize;

  static void configure({int poolSize = 6}) {
    final target = poolSize.clamp(minPoolSize, maxPoolSize);
    if (_instance != null && _instance!._initialized) {
      unawaited(_instance!.resize(target));
      return;
    }
    _instance = DownloadIsolatePool._(poolSize: target);
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initializing ??= _doInitialize().catchError((Object error) {
      _initializing = null;
      throw error;
    });
    await _initializing;
  }

  Future<void> _doInitialize() async {
    if (_initialized) return;

    while (_workers.length < _poolSize) {
      final id = _nextWorkerId++;
      final worker = await _PoolWorker.create(id);
      _workers[id] = worker;
      _availableWorkers.add(id);
    }

    _initialized = true;
    _processQueue();
  }

  /// Dynamically grows or shrinks the worker isolate pool at runtime without
  /// interrupting in-flight downloads.
  Future<void> resize(int newPoolSize) {
    final target = newPoolSize.clamp(minPoolSize, maxPoolSize);
    _poolSize = target;
    if (!_initialized && _initializing == null) {
      return Future<void>.value();
    }
    _resizeQueue = _resizeQueue.then((_) async {
      if (!_initialized) {
        await initialize();
      }
      while (_workers.length < _poolSize) {
        final id = _nextWorkerId++;
        final worker = await _PoolWorker.create(id);
        _workers[id] = worker;
        _availableWorkers.add(id);
        _processQueue();
      }
      _trimIdleWorkers();
      _processQueue();
    });
    return _resizeQueue;
  }

  void _trimIdleWorkers() {
    while (_workers.length > _poolSize && _availableWorkers.isNotEmpty) {
      final id = _availableWorkers.first;
      _availableWorkers.remove(id);
      final worker = _workers.remove(id);
      worker?.dispose();
    }
  }

  Future<void> submitFileDownload({
    required String taskId,
    required List<PageUrl> pageUrls,
    required int concurrentDownloads,
    required ItemType itemType,
    bool skipExistingValid = false,
    int chunkCount = 1,
    required void Function(DownloadProgress) onProgress,
    required void Function() onComplete,
    required void Function(Exception) onError,
  }) async {
    if (!_initialized) await initialize();

    downloadTaskCancellation[taskId] = false;

    final receivePort = ReceivePort();
    _activeTaskReceivePorts[taskId] = receivePort;
    _activeTaskErrorCallbacks[taskId] = onError;

    final task = _DownloadTask(
      taskId: taskId,
      type: _TaskType.fileDownload,
      params: FileDownloadParams(
        taskId: taskId,
        pageUrls: pageUrls,
        concurrentDownloads: concurrentDownloads,
        itemType: itemType,
        skipExistingValid: skipExistingValid,
        chunkCount: chunkCount,
      ),
      sendPort: receivePort.sendPort,
    );

    receivePort.listen((message) {
      if (downloadTaskCancellation[taskId] == true) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        return;
      }

      if (message is DownloadProgress) {
        onProgress(message);
      } else if (message is DownloadComplete) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        onComplete();
      } else if (message is Exception) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        onError(message);
      }
    });

    _enqueueTask(task);
  }

  Future<void> submitM3u8Download({
    required String taskId,
    required List<TsInfo> segments,
    required String tempDir,
    required Uint8List? key,
    required Uint8List? iv,
    required int? mediaSequence,
    required int concurrentDownloads,
    required Map<String, String>? headers,
    required ItemType itemType,
    required void Function(DownloadProgress) onProgress,
    required void Function() onComplete,
    required void Function(Exception) onError,
  }) async {
    if (!_initialized) await initialize();

    downloadTaskCancellation[taskId] = false;

    final receivePort = ReceivePort();
    _activeTaskReceivePorts[taskId] = receivePort;
    _activeTaskErrorCallbacks[taskId] = onError;

    final task = _DownloadTask(
      taskId: taskId,
      type: _TaskType.m3u8Download,
      params: M3u8DownloadParams(
        taskId: taskId,
        segments: segments,
        tempDir: tempDir,
        key: key,
        iv: iv,
        mediaSequence: mediaSequence,
        concurrentDownloads: concurrentDownloads,
        headers: headers,
        itemType: itemType,
      ),
      sendPort: receivePort.sendPort,
    );

    receivePort.listen((message) {
      if (downloadTaskCancellation[taskId] == true) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        return;
      }

      if (message is DownloadProgress) {
        onProgress(message);
      } else if (message is DownloadComplete) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        onComplete();
      } else if (message is Exception) {
        _activeTaskReceivePorts.remove(taskId);
        _activeTaskErrorCallbacks.remove(taskId);
        downloadTaskCancellation.remove(taskId);
        receivePort.close();
        onError(message);
      }
    });

    _enqueueTask(task);
  }

  void cancelTask(String taskId) {
    final wasQueued = _taskQueue.any((t) => t.taskId == taskId);
    final wasActive = _activeTaskReceivePorts.containsKey(taskId) ||
        _workers.values.any((w) => w.currentTaskId == taskId);
    if (!wasQueued && !wasActive) {
      downloadTaskCancellation.remove(taskId);
      return;
    }

    downloadTaskCancellation[taskId] = true;
    _taskQueue.removeWhere((t) => t.taskId == taskId);

    final errorCallback = _activeTaskErrorCallbacks.remove(taskId);
    errorCallback?.call(DownloadPoolException('Task cancelled: $taskId'));

    final receivePort = _activeTaskReceivePorts.remove(taskId);
    try {
      receivePort?.close();
    } catch (_) {}

    final runningWorkers =
        _workers.values.where((w) => w.currentTaskId == taskId).toList();
    if (runningWorkers.isEmpty) {
      downloadTaskCancellation.remove(taskId);
      return;
    }

    for (final worker in runningWorkers) {
      worker.cancelCurrentTask().then((_) {
        downloadTaskCancellation.remove(taskId);
        if (_workers.containsKey(worker.id)) {
          if (_workers.length > _poolSize) {
            _workers.remove(worker.id);
            worker.dispose();
          } else {
            _availableWorkers.add(worker.id);
          }
        }
        _processQueue();
      });
    }
  }

  void _enqueueTask(_DownloadTask task) {
    _taskQueue.add(task);
    _processQueue();
  }

  void _processQueue() {
    while (_taskQueue.isNotEmpty &&
        _availableWorkers.isNotEmpty &&
        activeWorkers < _poolSize) {
      final task = _taskQueue.removeFirst();
      final workerId = _availableWorkers.first;
      _availableWorkers.remove(workerId);
      final worker = _workers[workerId];
      if (worker == null) continue;

      worker.executeTask(task).then((_) {
        if (!_workers.containsKey(workerId)) return;
        if (_workers.length > _poolSize) {
          _workers.remove(workerId);
          worker.dispose();
        } else {
          _availableWorkers.add(workerId);
        }
        _processQueue();
      });
    }
  }

  int get pendingTasks => _taskQueue.length;

  int get activeWorkers => (_workers.length - _availableWorkers.length)
      .clamp(0, _workers.length);

  void dispose() {
    for (final worker in _workers.values) {
      worker.dispose();
    }
    _workers.clear();
    _taskQueue.clear();
    _availableWorkers.clear();
    _activeTaskReceivePorts.clear();
    _activeTaskErrorCallbacks.clear();
    downloadTaskCancellation.clear();
    _initialized = false;
    _initializing = null;
  }
}

enum _TaskType { fileDownload, m3u8Download }

class _DownloadTask {
  final String taskId;
  final _TaskType type;
  final dynamic params;
  final SendPort sendPort;

  _DownloadTask({
    required this.taskId,
    required this.type,
    required this.params,
    required this.sendPort,
  });
}

class FileDownloadParams {
  final String taskId;
  final List<PageUrl> pageUrls;
  final int concurrentDownloads;
  final ItemType itemType;
  final bool skipExistingValid;
  final int chunkCount;

  FileDownloadParams({
    required this.taskId,
    required this.pageUrls,
    required this.concurrentDownloads,
    required this.itemType,
    this.skipExistingValid = false,
    this.chunkCount = 1,
  });
}

class M3u8DownloadParams {
  final String taskId;
  final List<TsInfo> segments;
  final String tempDir;
  final Uint8List? key;
  final Uint8List? iv;
  final int? mediaSequence;
  final int concurrentDownloads;
  final Map<String, String>? headers;
  final ItemType itemType;

  M3u8DownloadParams({
    required this.taskId,
    required this.segments,
    required this.tempDir,
    required this.key,
    required this.iv,
    required this.mediaSequence,
    required this.concurrentDownloads,
    required this.headers,
    required this.itemType,
  });
}

class _PoolWorker {
  final int id;
  late Isolate _isolate;
  late SendPort _sendPort;
  late ReceivePort _receivePort;
  bool _isReady = false;
  String? currentTaskId;
  Completer<void>? _taskCompleter;
  ReceivePort? _currentTaskPort;

  _PoolWorker._(this.id);

  static Future<_PoolWorker> create(int id) async {
    final worker = _PoolWorker._(id);
    await worker._spawn();
    return worker;
  }

  Future<void> _spawn() async {
    _isReady = false;
    _receivePort = ReceivePort();

    _isolate = await Isolate.spawn(
      _workerEntryPoint,
      _WorkerInit(id, _receivePort.sendPort),
    );

    final completer = Completer<SendPort>();
    _receivePort.listen((message) {
      if (message is SendPort && !completer.isCompleted) {
        completer.complete(message);
      }
    });

    _sendPort = await completer.future;
    _isReady = true;
  }

  Future<void> executeTask(_DownloadTask task) async {
    while (!_isReady) {
      await Future.delayed(const Duration(milliseconds: 10));
    }

    currentTaskId = task.taskId;
    final completer = Completer<void>();
    _taskCompleter = completer;

    final taskPort = ReceivePort();
    _currentTaskPort = taskPort;

    taskPort.listen((message) {
      task.sendPort.send(message);

      if (message is DownloadComplete || message is Exception) {
        taskPort.close();
        _currentTaskPort = null;
        currentTaskId = null;
        _taskCompleter = null;
        if (!completer.isCompleted) completer.complete();
      }
    });

    _sendPort.send(
      _WorkerTask(
        taskId: task.taskId,
        type: task.type,
        params: task.params,
        replyPort: taskPort.sendPort,
      ),
    );

    return completer.future;
  }

  Future<void> cancelCurrentTask() async {
    if (currentTaskId == null) return;
    currentTaskId = null;

    try {
      _currentTaskPort?.close();
      _currentTaskPort = null;
    } catch (_) {}

    if (_taskCompleter != null && !_taskCompleter!.isCompleted) {
      _taskCompleter!.complete();
      _taskCompleter = null;
    }

    try {
      _isolate.kill(priority: Isolate.immediate);
    } catch (_) {}

    try {
      _receivePort.close();
    } catch (_) {}

    await _spawn();
  }

  void dispose() {
    currentTaskId = null;
    try {
      _currentTaskPort?.close();
      _currentTaskPort = null;
    } catch (_) {}
    try {
      _isolate.kill(priority: Isolate.immediate);
    } catch (_) {}
    try {
      _receivePort.close();
    } catch (_) {}
  }
}

class _WorkerInit {
  final int workerId;
  final SendPort mainPort;
  _WorkerInit(this.workerId, this.mainPort);
}

class _WorkerTask {
  final String taskId;
  final _TaskType type;
  final dynamic params;
  final SendPort replyPort;

  _WorkerTask({
    required this.taskId,
    required this.type,
    required this.params,
    required this.replyPort,
  });
}

void _workerEntryPoint(_WorkerInit init) async {
  HttpOverrides.global = _WorkerHttpOverrides();

  final ioHttp = HttpClient()
    ..maxConnectionsPerHost = 24
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 30)
    ..autoUncompress = true
    ..badCertificateCallback = (cert, host, port) => true;
  final httpClient = IOClient(ioHttp);

  final receivePort = ReceivePort();

  init.mainPort.send(receivePort.sendPort);

  await for (final message in receivePort) {
    if (message is _WorkerTask) {
      try {
        if (message.type == _TaskType.fileDownload) {
          await _processFileDownload(
            message.params as FileDownloadParams,
            message.replyPort,
            httpClient,
          );
        } else if (message.type == _TaskType.m3u8Download) {
          await _processM3u8Download(
            message.params as M3u8DownloadParams,
            message.replyPort,
            httpClient,
          );
        }
      } catch (e) {
        message.replyPort.send(DownloadPoolException('Task failed', e));
      }
    }
  }
}

Future<void> _processFileDownload(
  FileDownloadParams params,
  SendPort replyPort,
  http.Client client,
) async {
  int completed = 0;
  int transferredBytes = 0;
  int lastByteEmitMs = 0;
  final total = params.pageUrls.length;
  final queue = Queue<PageUrl>.from(params.pageUrls);
  final List<PageUrl> failedPages = [];
  const int maxPasses = 3;
  final int zeroProgressFailThreshold = total <= 6 ? total : 6;
  int zeroProgressFailures = 0;
  bool abortZeroProgress = false;
  String? lastError;

  void onChunkBytes(int delta) {
    if (delta <= 0 || params.itemType == ItemType.anime) return;
    transferredBytes += delta;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - lastByteEmitMs >= 120) {
      lastByteEmitMs = nowMs;
      try {
        replyPort.send(
          DownloadProgress(
            completed,
            total,
            params.itemType,
            bytes: transferredBytes,
          ),
        );
      } catch (_) {}
    }
  }

  try {
    for (int pass = 1; pass <= maxPasses; pass++) {
      if (queue.isEmpty && failedPages.isEmpty) break;

      if (pass > 1) {
        if (kDebugMode) {
          print(
              '[DownloadIsolate] Pass ${pass - 1} finished with ${failedPages.length} failed pages. Retrying Pass $pass...');
        }
        await Future.delayed(Duration(milliseconds: 400 * (pass - 1)));
        queue.addAll(failedPages);
        failedPages.clear();
      }

      final workerCount = queue.isEmpty
          ? 0
          : (params.concurrentDownloads < 1
              ? 1
              : (params.concurrentDownloads > queue.length
                  ? queue.length
                  : params.concurrentDownloads));

      Future<void> runWorker() async {
        while (queue.isNotEmpty && !abortZeroProgress) {
          if (downloadTaskCancellation[params.taskId] == true) {
            throw DownloadPoolException('Download cancelled');
          }
          final pageUrl = queue.removeFirst();
          try {
            await _downloadFile(
              pageUrl,
              client,
              params.itemType,
              replyPort,
              taskId: params.taskId,
              skipExistingValid: params.skipExistingValid,
              chunkCount: params.chunkCount,
              shouldAbort: () => abortZeroProgress,
              onChunkBytes: onChunkBytes,
            );
            if (params.itemType != ItemType.anime) {
              completed++;
              lastByteEmitMs = DateTime.now().millisecondsSinceEpoch;
              replyPort.send(
                DownloadProgress(
                  completed,
                  total,
                  params.itemType,
                  pageUrl: pageUrl,
                  bytes: transferredBytes,
                ),
              );
            }
          } catch (error) {
            lastError = _summarizeDownloadError(error);
            if (kDebugMode) {
              print(
                  '[DownloadIsolate] Page ${pageUrl.fileName} failed (Pass $pass): $error');
            }
            failedPages.add(pageUrl);
            if (params.itemType != ItemType.anime && completed == 0) {
              zeroProgressFailures++;
              if (zeroProgressFailures >= zeroProgressFailThreshold) {
                abortZeroProgress = true;
              }
            }
          }
        }
      }

      if (workerCount > 0) {
        await Future.wait(List.generate(workerCount, (_) => runWorker()));
      }

      if (abortZeroProgress) {
        throw DownloadPoolException(
          'Failed to download pages (0/$total succeeded)${lastError != null ? ': $lastError' : ''}',
        );
      }

      if (failedPages.isEmpty) {
        break;
      }
    }

    if (failedPages.isNotEmpty) {
      final names = failedPages
          .take(5)
          .map((p) => path.basename(p.fileName ?? p.url))
          .join(', ');
      final suffix =
          failedPages.length > 5 ? ' (+${failedPages.length - 5} more)' : '';
      final reason = lastError != null ? ' ($lastError)' : '';
      throw DownloadPoolException(
          'Failed ${failedPages.length}/$total pages: $names$suffix$reason');
    }

    replyPort.send(DownloadComplete());
  } catch (e) {
    replyPort.send(e is DownloadPoolException
        ? e
        : DownloadPoolException('Download failed', e));
  }
}

String _summarizeDownloadError(Object error) {
  Object current = error;
  while (current is DownloadPoolException && current.originalError != null) {
    current = current.originalError as Object;
  }
  var text = current.toString().trim();
  const prefixes = [
    'DownloadPoolException: ',
    '_NonRetryableDownloadException: ',
    'Exception: ',
  ];
  bool stripped = true;
  while (stripped) {
    stripped = false;
    for (final prefix in prefixes) {
      if (text.startsWith(prefix)) {
        text = text.substring(prefix.length).trim();
        stripped = true;
      }
    }
  }
  if (text.length > 180) {
    return '${text.substring(0, 177)}...';
  }
  return text;
}

class _NonRetryableDownloadException implements Exception {
  final String message;
  _NonRetryableDownloadException(this.message);

  @override
  String toString() => message;
}

class _BackoffDownloadException implements Exception {
  final String message;
  final Duration delay;
  _BackoffDownloadException(this.message, this.delay);

  @override
  String toString() => message;
}

Duration? _parseRetryAfter(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final seconds = int.tryParse(raw.trim());
  if (seconds != null && seconds > 0) {
    return Duration(seconds: seconds.clamp(1, 8));
  }
  return null;
}

int? _parseTotalBytesFromContentRange(String? contentRange) {
  if (contentRange == null || contentRange.isEmpty) return null;
  final slashIdx = contentRange.lastIndexOf('/');
  if (slashIdx < 0 || slashIdx + 1 >= contentRange.length) return null;
  return int.tryParse(contentRange.substring(slashIdx + 1).trim());
}

Future<int?> _tryChunkedAnimeDownload({
  required PageUrl pageUrl,
  required http.Client client,
  required ItemType itemType,
  required SendPort replyPort,
  required int chunkCount,
  String? taskId,
}) async {
  if (chunkCount <= 1) return null;
  final parsedUri = Uri.tryParse(pageUrl.url);
  if (parsedUri == null || !parsedUri.hasScheme) return null;

  // Safe 1-byte range probe: avoids servers that block HEAD while proving
  // real HTTP 206 Partial Content support and exact Content-Range total size.
  int totalSize = 0;
  try {
    final probeReq = http.Request('GET', parsedUri);
    if (pageUrl.headers != null) {
      probeReq.headers.addAll(pageUrl.headers!);
    }
    probeReq.headers[HttpHeaders.rangeHeader] = 'bytes=0-0';
    final probeRes =
        await client.send(probeReq).timeout(const Duration(seconds: 15));
    await probeRes.stream.drain<void>();
    if (probeRes.statusCode != 206) return null;
    totalSize =
        _parseTotalBytesFromContentRange(probeRes.headers['content-range']) ??
            0;
    if (totalSize < 2 * 1024 * 1024) return null;
  } catch (_) {
    return null;
  }

  final effectiveChunks = chunkCount.clamp(2, 8);
  final chunkSize = (totalSize + effectiveChunks - 1) ~/ effectiveChunks;
  final ranges = <({int index, int start, int end})>[];
  for (var i = 0; i < effectiveChunks; i++) {
    final start = i * chunkSize;
    if (start >= totalSize) break;
    final end = ((i + 1) * chunkSize - 1).clamp(start, totalSize - 1);
    ranges.add((index: i, start: start, end: end));
  }
  if (ranges.length <= 1) return null;

  final targetFile = File(pageUrl.fileName!);
  await targetFile.parent.create(recursive: true);
  final chunkFiles = List.generate(
    ranges.length,
    (i) => File('${pageUrl.fileName!}.chunk_$i.part'),
  );
  int receivedTotal = 0;
  int lastEmitMs = 0;

  void emitProgress({bool force = false}) {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force && nowMs - lastEmitMs < 120) return;
    lastEmitMs = nowMs;
    try {
      replyPort.send(
        DownloadProgress(
          receivedTotal,
          totalSize,
          itemType,
          pageUrl: pageUrl,
          bytes: receivedTotal,
        ),
      );
    } catch (_) {}
  }

  try {
    await Future.wait(ranges.map((range) async {
      final chunkFile = chunkFiles[range.index];
      int chunkWritten = 0;
      await _withRetry((_) async {
        if (taskId != null && downloadTaskCancellation[taskId] == true) {
          throw _NonRetryableDownloadException('Cancelled');
        }
        // Reset previously counted bytes for this chunk if retrying it.
        if (chunkWritten > 0) {
          receivedTotal = (receivedTotal - chunkWritten).clamp(0, totalSize);
          chunkWritten = 0;
        }
        final req = http.Request('GET', parsedUri);
        if (pageUrl.headers != null) {
          req.headers.addAll(pageUrl.headers!);
        }
        req.headers[HttpHeaders.rangeHeader] =
            'bytes=${range.start}-${range.end}';
        final res = await client.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 206 && res.statusCode != 200) {
          await res.stream.drain<void>();
          throw DownloadPoolException(
              'HTTP ${res.statusCode} downloading chunk ${range.index}');
        }
        final sink = chunkFile.openWrite();
        try {
          await for (final data
              in res.stream.timeout(const Duration(seconds: 30))) {
            if (taskId != null && downloadTaskCancellation[taskId] == true) {
              throw _NonRetryableDownloadException('Cancelled');
            }
            sink.add(data);
            chunkWritten += data.length;
            receivedTotal += data.length;
            emitProgress();
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
        final expectedLen = range.end - range.start + 1;
        if (chunkWritten < expectedLen) {
          throw DownloadPoolException(
              'Truncated chunk ${range.index} ($chunkWritten/$expectedLen bytes)');
        }
      }, 3, tag: '${path.basename(pageUrl.fileName!)}#chunk${range.index}');
    }));

    emitProgress(force: true);

    final tmpTarget = File('${pageUrl.fileName!}.part');
    final outSink = tmpTarget.openWrite();
    try {
      for (final chunkFile in chunkFiles) {
        await outSink.addStream(chunkFile.openRead());
      }
    } finally {
      await outSink.flush();
      await outSink.close();
    }
    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await tmpTarget.rename(targetFile.path);
    return totalSize;
  } finally {
    for (final chunkFile in chunkFiles) {
      if (await chunkFile.exists()) {
        try {
          await chunkFile.delete();
        } catch (_) {}
      }
    }
  }
}

Future<int> _downloadFile(
  PageUrl pageUrl,
  http.Client client,
  ItemType itemType,
  SendPort replyPort, {
  String? taskId,
  bool skipExistingValid = false,
  int chunkCount = 1,
  bool Function()? shouldAbort,
  void Function(int deltaBytes)? onChunkBytes,
}) async {
  try {
    if (taskId != null && downloadTaskCancellation[taskId] == true) {
      throw DownloadPoolException('Cancelled');
    }

    if (itemType != ItemType.anime) {
      final filePath = pageUrl.fileName;
      if (filePath == null || filePath.isEmpty) {
        throw _NonRetryableDownloadException('Missing target file path');
      }
      final targetFile = File(filePath);
      if (skipExistingValid &&
          await ImageHeaderInspector.isValidImageFile(
            targetFile,
            requireKnownMagic: true,
          )) {
        return 0;
      }

      final parsedUri = Uri.tryParse(pageUrl.url);
      if (parsedUri == null || !parsedUri.hasScheme) {
        throw _NonRetryableDownloadException('Invalid image URL');
      }

      final bodyBytes = await _withRetry<Uint8List>(
        (_) async {
          if (taskId != null && downloadTaskCancellation[taskId] == true) {
            throw _NonRetryableDownloadException('Cancelled');
          }
          if (shouldAbort?.call() == true) {
            throw _NonRetryableDownloadException('Aborted');
          }
          final request = http.Request('GET', parsedUri);
          if (pageUrl.headers != null) {
            request.headers.addAll(pageUrl.headers!);
          }
          final streamed = await client
              .send(request)
              .timeout(const Duration(seconds: 30));
          final contentType =
              streamed.headers['content-type']?.toLowerCase() ?? '';

          if (streamed.statusCode != 200) {
            String detail = '';
            try {
              if (contentType.startsWith('text/plain')) {
                final errBytes = await http.ByteStream(
                  streamed.stream.timeout(const Duration(seconds: 10)),
                ).toBytes();
                final snippet = String.fromCharCodes(errBytes).trim();
                if (snippet.isNotEmpty) {
                  detail =
                      ' (${snippet.length > 100 ? snippet.substring(0, 100) : snippet})';
                }
              } else {
                await streamed.stream.drain<void>();
              }
            } catch (_) {}
            final msg = 'HTTP ${streamed.statusCode}$detail';
            if (streamed.statusCode == 401 ||
                streamed.statusCode == 403 ||
                streamed.statusCode == 404 ||
                streamed.statusCode == 410) {
              throw _NonRetryableDownloadException(msg);
            }
            if (streamed.statusCode == 429 || streamed.statusCode == 503) {
              final delay = _parseRetryAfter(streamed.headers['retry-after']) ??
                  const Duration(seconds: 2);
              throw _BackoffDownloadException(msg, delay);
            }
            throw DownloadPoolException(msg);
          }

          if (contentType.startsWith('text/html') ||
              contentType.startsWith('application/xhtml')) {
            try {
              await streamed.stream.drain<void>();
            } catch (_) {}
            throw _NonRetryableDownloadException(
              'Expected image but received HTML page',
            );
          }

          final builder = BytesBuilder(copy: false);
          await for (final chunk
              in streamed.stream.timeout(const Duration(seconds: 30))) {
            if (taskId != null && downloadTaskCancellation[taskId] == true) {
              throw _NonRetryableDownloadException('Cancelled');
            }
            if (shouldAbort?.call() == true) {
              throw _NonRetryableDownloadException('Aborted');
            }
            builder.add(chunk);
            onChunkBytes?.call(chunk.length);
          }

          final bytes = builder.takeBytes();
          if (bytes.isEmpty) {
            throw DownloadPoolException('Empty image response (0 bytes)');
          }
          if (ImageHeaderInspector.looksLikeNonImagePayload(
            bytes,
            contentType: contentType,
          )) {
            throw _NonRetryableDownloadException(
              'Expected image but received non-image response (HTML/XML/JSON)',
            );
          }
          return bytes;
        },
        2,
        tag: pageUrl.fileName,
        shouldAbort: () =>
            (taskId != null && downloadTaskCancellation[taskId] == true) ||
            (shouldAbort?.call() == true),
      );

      await targetFile.parent.create(recursive: true);
      final tmpFile = File('$filePath.part');
      try {
        await tmpFile.writeAsBytes(bodyBytes, flush: true);
        if (await targetFile.exists()) {
          await targetFile.delete();
        }
        await tmpFile.rename(targetFile.path);
      } catch (_) {
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
        rethrow;
      }
      return bodyBytes.length;
    } else {
      if (chunkCount > 1) {
        final chunkedBytes = await _tryChunkedAnimeDownload(
          pageUrl: pageUrl,
          client: client,
          itemType: itemType,
          replyPort: replyPort,
          chunkCount: chunkCount,
          taskId: taskId,
        );
        if (chunkedBytes != null) {
          return chunkedBytes;
        }
      }

      int received = 0;
      await _withRetry((_) async {
        if (taskId != null && downloadTaskCancellation[taskId] == true) {
          throw DownloadPoolException('Cancelled');
        }
        var request = http.Request('GET', Uri.parse(pageUrl.url));
        request.headers.addAll(pageUrl.headers ?? {});
        http.StreamedResponse response =
            await client.send(request).timeout(const Duration(seconds: 30));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          try {
            await response.stream.drain<void>();
          } catch (_) {}
          throw DownloadPoolException(
            'Failed to download file: ${pageUrl.fileName!} (HTTP ${response.statusCode})',
          );
        }
        int total = response.contentLength ?? 0;
        received = 0;
        int lastEmitMs = 0;

        final file = File(pageUrl.fileName!);
        await file.parent.create(recursive: true);
        final sink = file.openWrite();
        try {
          await for (var value
              in response.stream.timeout(const Duration(seconds: 30))) {
            if (taskId != null && downloadTaskCancellation[taskId] == true) {
              await sink.close();
              if (file.existsSync()) await file.delete();
              throw DownloadPoolException('Cancelled');
            }
            sink.add(value);
            received += value.length;
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            if (nowMs - lastEmitMs >= 120) {
              lastEmitMs = nowMs;
              try {
                replyPort.send(
                  DownloadProgress(
                    received,
                    total,
                    itemType,
                    pageUrl: pageUrl,
                    bytes: received,
                  ),
                );
              } catch (_) {}
            }
          }
          try {
            replyPort.send(
              DownloadProgress(
                received,
                total > 0 ? total : received,
                itemType,
                pageUrl: pageUrl,
                bytes: received,
              ),
            );
          } catch (_) {}
        } finally {
          await sink.flush();
          await sink.close();
        }
      }, 3);
      return received;
    }
  } catch (e) {
    throw DownloadPoolException(
      'Failed to process file: ${pageUrl.fileName!}',
      e,
    );
  }
}

Future<void> _processM3u8Download(
  M3u8DownloadParams params,
  SendPort replyPort,
  http.Client client,
) async {
  int completed = 0;
  int totalBytes = 0;
  int lastByteEmitMs = 0;
  final total = params.segments.length;
  final Queue<TsInfo> queue = Queue<TsInfo>.from(params.segments);
  final List<TsInfo> failedSegments = [];
  const int maxPasses = 5;

  void onChunkBytes(int delta) {
    if (delta <= 0) return;
    totalBytes += delta;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - lastByteEmitMs >= 120) {
      lastByteEmitMs = nowMs;
      try {
        replyPort.send(
          DownloadProgress(
            completed,
            total,
            params.itemType,
            bytes: totalBytes,
          ),
        );
      } catch (_) {}
    }
  }

  try {
    for (int pass = 1; pass <= maxPasses; pass++) {
      if (queue.isEmpty && failedSegments.isEmpty) break;

      if (pass > 1) {
        if (kDebugMode) {
          print(
              '[DownloadIsolate] Pass ${pass - 1} finished with ${failedSegments.length} failed segments. Cooling down before Pass $pass...');
        }
        await Future.delayed(const Duration(milliseconds: 600));
        queue.addAll(failedSegments);
        failedSegments.clear();
      }

      final workerCount = queue.isEmpty
          ? 0
          : params.concurrentDownloads.clamp(1, queue.length);

      Future<void> runWorker() async {
        while (queue.isNotEmpty) {
          if (downloadTaskCancellation[params.taskId] == true) {
            throw DownloadPoolException('M3U8 download cancelled');
          }
          final segment = queue.removeFirst();
          try {
            await _downloadSegment(
              segment,
              params,
              client,
              onChunkBytes: onChunkBytes,
            );
            completed++;
            lastByteEmitMs = DateTime.now().millisecondsSinceEpoch;
            replyPort.send(
              DownloadProgress(
                completed,
                total,
                params.itemType,
                segment: segment,
                bytes: totalBytes,
              ),
            );
          } catch (error) {
            if (kDebugMode) {
              print(
                  '[DownloadIsolate] Segment ${segment.name} deferred to retry queue (Pass $pass): $error');
            }
            failedSegments.add(segment);
          }
        }
      }

      if (workerCount > 0) {
        await Future.wait(List.generate(workerCount, (_) => runWorker()));
      }

      if (failedSegments.isEmpty) {
        break;
      }
    }

    if (failedSegments.isNotEmpty) {
      final names = failedSegments.map((s) => s.name).join(', ');
      throw DownloadPoolException(
          'Failed segments after $maxPasses passes: $names');
    }

    replyPort.send(DownloadComplete());
  } catch (e) {
    replyPort.send(DownloadPoolException('M3U8 download failed', e));
  }
}

Future<int> _downloadSegment(
  TsInfo ts,
  M3u8DownloadParams params,
  http.Client client, {
  void Function(int deltaBytes)? onChunkBytes,
}) async {
  try {
    if (downloadTaskCancellation[params.taskId] == true) {
      throw DownloadPoolException('Cancelled');
    }
    final file = File(path.join(params.tempDir, '${ts.name}.ts'));
    if (file.existsSync() && file.lengthSync() > 0) {
      if (kDebugMode) {
        print('[DownloadIsolate] Skipped ${ts.name} (already downloaded)');
      }
      return 0;
    }
    await file.parent.create(recursive: true);

    await _withRetry((attempt) async {
      if (downloadTaskCancellation[params.taskId] == true) {
        throw DownloadPoolException('Cancelled');
      }
      if (kDebugMode) {
        print(
            '[DownloadIsolate] Downloading ${ts.name} (attempt $attempt) -> ${ts.url}');
      }
      final request = http.Request('GET', Uri.parse(ts.url));
      if (params.headers != null) {
        request.headers.addAll(params.headers!);
      }
      final response =
          await client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200 && response.statusCode != 206) {
        try {
          await response.stream.drain<void>();
        } catch (_) {}
        throw DownloadPoolException(
            'HTTP ${response.statusCode} downloading ${ts.name}');
      }
      final sink = file.openWrite();
      try {
        await for (var chunk
            in response.stream.timeout(const Duration(seconds: 30))) {
          if (downloadTaskCancellation[params.taskId] == true) {
            await sink.close();
            if (file.existsSync()) await file.delete();
            throw DownloadPoolException('Cancelled');
          }
          sink.add(chunk);
          onChunkBytes?.call(chunk.length);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
    }, 2, tag: ts.name);

    if (params.key != null) {
      final bytes = await file.readAsBytes();
      final indexStr = ts.name.split('TS_').last;
      final index = int.parse(indexStr);
      final decrypted = _aesDecrypt(
        (params.mediaSequence ?? 1) + (index - 1),
        bytes,
        params.key!,
        iv: params.iv,
      );
      await file.writeAsBytes(decrypted);
    }
    if (kDebugMode) {
      print('[DownloadIsolate] Successfully downloaded ${ts.name}');
    }
    return file.existsSync() ? file.lengthSync() : 0;
  } catch (e) {
    if (kDebugMode) {
      print('[DownloadIsolate] Error downloading segment ${ts.name}: $e');
    }
    throw DownloadPoolException('Failed to process segment: ${ts.name}', e);
  }
}

Uint8List _aesDecrypt(
  int sequence,
  Uint8List encrypted,
  Uint8List key, {
  Uint8List? iv,
}) {
  try {
    if (iv == null) {
      iv = Uint8List(16);
      ByteData.view(iv.buffer).setUint64(8, sequence);
    }
    final cipher = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));

    final blockSize = cipher.blockSize;
    final out = Uint8List(encrypted.length);
    for (int offset = 0; offset < encrypted.length; offset += blockSize) {
      cipher.processBlock(encrypted, offset, out, offset);
    }

    final padLen = out.last;
    if (padLen > 0 && padLen <= blockSize) {
      return out.sublist(0, out.length - padLen);
    }
    return out;
  } catch (e) {
    throw DownloadPoolException('Decryption failed', e);
  }
}

Future<T> _withRetry<T>(
  Future<T> Function(int attempt) operation,
  int maxRetries, {
  String? tag,
  bool Function()? shouldAbort,
}) async {
  int attempts = 0;
  while (true) {
    try {
      attempts++;
      return await operation(attempts);
    } catch (e) {
      if (e is _NonRetryableDownloadException) {
        throw DownloadPoolException(e.message);
      }
      if (kDebugMode && tag != null) {
        print(
            '[DownloadIsolate] Attempt $attempts/$maxRetries failed for $tag: $e');
      }
      if (attempts >= maxRetries || shouldAbort?.call() == true) {
        throw DownloadPoolException(
          'Operation failed after $attempts attempts for ${tag ?? "task"}',
          e,
        );
      }
      final delay = e is _BackoffDownloadException
          ? e.delay
          : Duration(milliseconds: 350 * (1 << (attempts - 1)));
      await Future.delayed(delay);
    }
  }
}

class DownloadPoolException implements Exception {
  final String message;
  final dynamic originalError;

  DownloadPoolException(this.message, [this.originalError]);

  @override
  String toString() =>
      'DownloadPoolException: $message${originalError != null ? ' ($originalError)' : ''}';
}
