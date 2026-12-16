import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:anymex/utils/logger.dart';
import 'package:http/http.dart' as http;

/// Downloads an update file through `<file>.part` beside it, using up to
/// [maxConcurrency] concurrent HTTP `Range` workers when supported.
class ResumableFileDownload {
  ResumableFileDownload({
    required this.client,
    required this.url,
    required this.file,
    this.maxConcurrency = 6,
    this.minParallelBytes = 4 * 1024 * 1024,
  });

  final http.Client client;
  final Uri url;
  final File file;
  final int maxConcurrency;
  final int minParallelBytes;

  File get part => File('${file.path}.part');

  static File _verifiedMarkerFor(File file) => File('${file.path}.verified');

  final List<StreamSubscription<List<int>>> _subscriptions = [];
  Completer<bool>? _done;
  bool _cancelled = false;

  Future<bool> run(void Function(int received, int total) onProgress) async {
    await file.parent.create(recursive: true);
    var offset = await part.exists() ? await part.length() : 0;
    final request = http.Request('GET', url);
    if (offset > 0) request.headers[HttpHeaders.rangeHeader] = 'bytes=$offset-';
    final response = await client.send(request);
    if (_cancelled) {
      await response.stream.listen(null).cancel();
      await _deletePart();
      return false;
    }
    final resumed = offset > 0 &&
        response.statusCode == HttpStatus.partialContent &&
        _rangeStart(response.headers[HttpHeaders.contentRangeHeader]) == offset;
    if (!resumed) {
      if (response.statusCode != HttpStatus.ok) {
        if (offset > 0) await _deletePart();
        await response.stream.listen(null).cancel();
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      offset = 0;
    }

    final length = response.contentLength;
    final total = length != null && length > 0 ? offset + length : 0;
    final acceptRanges =
        (response.headers[HttpHeaders.acceptRangesHeader] ?? '').toLowerCase();
    final canParallel = !resumed &&
        offset == 0 &&
        maxConcurrency > 1 &&
        total >= minParallelBytes &&
        acceptRanges.contains('bytes');

    if (canParallel) {
      final ok = await _runParallel(
        initialResponse: response,
        total: total,
        onProgress: onProgress,
      );
      if (!ok) return false;
      await _writeVerifiedMarker();
      return true;
    }

    final ok = await _runSingleStream(
      response: response,
      offset: offset,
      total: total,
      resumed: resumed,
      onProgress: onProgress,
    );
    if (!ok) return false;
    await _writeVerifiedMarker();
    return true;
  }

  Future<bool> _runSingleStream({
    required http.StreamedResponse response,
    required int offset,
    required int total,
    required bool resumed,
    required void Function(int received, int total) onProgress,
  }) async {
    var received = offset;
    onProgress(received, total);

    final sink = part.openWrite(
      mode: resumed ? FileMode.writeOnlyAppend : FileMode.writeOnly,
    );
    final done = _done = Completer<bool>();
    bool complete;
    try {
      final sub = response.stream.listen(
        (chunk) {
          sink.add(chunk);
          received += chunk.length;
          onProgress(received, total);
        },
        onError: (Object e, StackTrace stackTrace) {
          if (!done.isCompleted) done.completeError(e, stackTrace);
        },
        onDone: () {
          if (!done.isCompleted) done.complete(true);
        },
        cancelOnError: true,
      );
      _subscriptions.add(sub);
      complete = await done.future;
      await sink.flush();
    } finally {
      _subscriptions.clear();
      await sink.close();
    }
    if (!complete) {
      await _deletePart();
      return false;
    }
    final written = await part.length();
    if (total > 0 && written != total) {
      if (written > total) await _deletePart();
      throw http.ClientException('Received $written of $total bytes', url);
    }
    await part.rename(file.path);
    return true;
  }

  Future<bool> _runParallel({
    required http.StreamedResponse initialResponse,
    required int total,
    required void Function(int received, int total) onProgress,
  }) async {
    final workerCount = math.min(
      maxConcurrency,
      math.max(2, (total / math.max(1, minParallelBytes ~/ 2)).ceil()),
    );
    final baseChunk = total ~/ workerCount;
    final ranges = <(int start, int end)>[
      for (var i = 0; i < workerCount; i++)
        (
          i * baseChunk,
          i == workerCount - 1 ? total - 1 : (i + 1) * baseChunk - 1,
        ),
    ];

    final raf = await part.open(mode: FileMode.write);
    await raf.truncate(total);

    var received = 0;
    onProgress(0, total);

    final done = _done = Completer<bool>();
    final rangeConfirmed = Completer<bool>();
    var fallbackToSingle = false;
    var rafClosed = false;

    void reportBytes(int count) {
      received += count;
      onProgress(received > total ? total : received, total);
    }

    void failIfActive(Object error, StackTrace stackTrace) {
      if (!done.isCompleted) {
        done.completeError(error, stackTrace);
      }
    }

    Future<void> runWorker0() async {
      final end0 = ranges[0].$2;
      final limit0 = end0 + 1;
      var pos = 0;
      var reachedBoundary = false;
      List<int>? overflow;
      final workerDone = Completer<void>();

      late final StreamSubscription<List<int>> sub;
      sub = initialResponse.stream.listen(
        (chunk) {
          if (_cancelled || done.isCompleted || rafClosed) return;
          try {
            if (!fallbackToSingle &&
                !reachedBoundary &&
                pos + chunk.length >= limit0) {
              final take = limit0 - pos;
              if (take > 0) {
                raf.setPositionSync(pos);
                raf.writeFromSync(chunk, 0, take);
                pos += take;
                reportBytes(take);
              }
              if (take < chunk.length) {
                overflow = chunk.sublist(take);
              }
              reachedBoundary = true;
              sub.pause();
              rangeConfirmed.future.then((supported) {
                if (_cancelled || done.isCompleted || rafClosed) {
                  if (!workerDone.isCompleted) workerDone.complete();
                  return;
                }
                if (supported) {
                  sub.cancel().whenComplete(() {
                    if (!workerDone.isCompleted) workerDone.complete();
                  });
                } else {
                  fallbackToSingle = true;
                  try {
                    if (overflow != null && overflow!.isNotEmpty) {
                      raf.setPositionSync(pos);
                      raf.writeFromSync(overflow!);
                      pos += overflow!.length;
                      reportBytes(overflow!.length);
                      overflow = null;
                    }
                    sub.resume();
                  } catch (e, st) {
                    if (!workerDone.isCompleted) {
                      workerDone.completeError(e, st);
                    }
                  }
                }
              });
              return;
            }
            raf.setPositionSync(pos);
            raf.writeFromSync(chunk);
            pos += chunk.length;
            reportBytes(chunk.length);
          } catch (e, st) {
            if (!workerDone.isCompleted) workerDone.completeError(e, st);
          }
        },
        onError: (Object e, StackTrace st) {
          if (!workerDone.isCompleted) workerDone.completeError(e, st);
        },
        onDone: () {
          if (!workerDone.isCompleted) workerDone.complete();
        },
        cancelOnError: true,
      );
      _subscriptions.add(sub);
      await workerDone.future;
      if (_cancelled) return;
      final expected = fallbackToSingle ? total : limit0;
      if (pos != expected) {
        throw http.ClientException(
          'Parallel chunk 0 received $pos of $expected bytes',
          url,
        );
      }
    }

    Future<void> runRangedWorker(int index) async {
      final (start, end) = ranges[index];
      final expectedLen = end - start + 1;
      final req = http.Request('GET', url)
        ..headers[HttpHeaders.rangeHeader] = 'bytes=$start-$end';
      final res = await client.send(req);
      if (_cancelled || fallbackToSingle || done.isCompleted) {
        await res.stream.listen(null).cancel();
        return;
      }
      if (res.statusCode == HttpStatus.ok) {
        await res.stream.listen(null).cancel();
        fallbackToSingle = true;
        if (!rangeConfirmed.isCompleted) rangeConfirmed.complete(false);
        return;
      }
      if (res.statusCode != HttpStatus.partialContent) {
        await res.stream.listen(null).cancel();
        throw HttpException('HTTP ${res.statusCode}', uri: url);
      }
      final rangeStart = _rangeStart(
        res.headers[HttpHeaders.contentRangeHeader],
      );
      if (rangeStart != null && rangeStart != start) {
        await res.stream.listen(null).cancel();
        fallbackToSingle = true;
        if (!rangeConfirmed.isCompleted) rangeConfirmed.complete(false);
        return;
      }
      if (!rangeConfirmed.isCompleted) rangeConfirmed.complete(true);

      var pos = start;
      final workerDone = Completer<void>();
      late final StreamSubscription<List<int>> sub;
      sub = res.stream.listen(
        (chunk) {
          if (_cancelled ||
              fallbackToSingle ||
              done.isCompleted ||
              rafClosed) {
            return;
          }
          try {
            final remaining = (end + 1) - pos;
            if (remaining <= 0) return;
            final toWrite = chunk.length > remaining ? remaining : chunk.length;
            raf.setPositionSync(pos);
            raf.writeFromSync(chunk, 0, toWrite);
            pos += toWrite;
            reportBytes(toWrite);
          } catch (e, st) {
            if (!workerDone.isCompleted) workerDone.completeError(e, st);
          }
        },
        onError: (Object e, StackTrace st) {
          if (!workerDone.isCompleted) workerDone.completeError(e, st);
        },
        onDone: () {
          if (!workerDone.isCompleted) workerDone.complete();
        },
        cancelOnError: true,
      );
      _subscriptions.add(sub);
      await workerDone.future;
      if (_cancelled || fallbackToSingle) return;
      final written = pos - start;
      if (written != expectedLen) {
        throw http.ClientException(
          'Parallel chunk $index received $written of $expectedLen bytes',
          url,
        );
      }
    }

    try {
      final workers = <Future<void>>[
        runWorker0(),
        for (var i = 1; i < ranges.length; i++) runRangedWorker(i),
      ];
      Future.wait(workers).then(
        (_) {
          if (!done.isCompleted) done.complete(!_cancelled);
        },
        onError: (Object e, StackTrace st) {
          if (!rangeConfirmed.isCompleted) rangeConfirmed.complete(true);
          failIfActive(e, st);
        },
      );

      final complete = await done.future;
      if (!complete) {
        await _cancelAllSubscriptions();
        rafClosed = true;
        await raf.close();
        await _deletePart();
        return false;
      }
      await raf.flush();
      rafClosed = true;
      await raf.close();
    } catch (_) {
      await _cancelAllSubscriptions();
      if (!rafClosed) {
        rafClosed = true;
        try {
          await raf.close();
        } catch (_) {}
      }
      await _deletePart();
      rethrow;
    } finally {
      _subscriptions.clear();
    }

    final written = await part.length();
    if (written != total) {
      await _deletePart();
      throw http.ClientException('Received $written of $total bytes', url);
    }
    await part.rename(file.path);
    return true;
  }

  Future<void> _cancelAllSubscriptions() async {
    final subs = List<StreamSubscription<List<int>>>.of(_subscriptions);
    _subscriptions.clear();
    for (final sub in subs) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
  }

  Future<void> _writeVerifiedMarker() async {
    try {
      await _verifiedMarkerFor(file).writeAsString(url.toString());
    } catch (_) {}
  }

  Future<void> cancel() async {
    _cancelled = true;
    await _cancelAllSubscriptions();
    final done = _done;
    if (done != null && !done.isCompleted) done.complete(false);
  }

  Future<void> _deletePart() async {
    try {
      if (await part.exists()) await part.delete();
    } catch (error) {
      Logger.w('resumable_download deletePart failed: $error');
    }
  }

  static int? _rangeStart(String? contentRange) {
    final match = RegExp(r'^bytes (\d+)-').firstMatch(contentRange ?? '');
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  static Future<bool> reuseExistingFile({
    required http.Client client,
    required Uri url,
    required File file,
    int expectedSize = 0,
  }) async {
    if (!await file.exists()) return false;
    final localSize = await file.length();
    if (localSize <= 0) {
      try {
        await file.delete();
      } catch (_) {}
      return false;
    }

    if (expectedSize > 0 && localSize == expectedSize) {
      try {
        final marker = _verifiedMarkerFor(file);
        if (await marker.exists() &&
            (await marker.readAsString()).trim() == url.toString()) {
          return true;
        }
      } catch (_) {}
    }

    var valid = false;
    try {
      final headResponse = await client.head(url);
      final contentLength = int.tryParse(
        headResponse.headers['content-length'] ?? '',
      );
      if (contentLength != null && contentLength > 0) {
        valid = localSize == contentLength;
      } else if (expectedSize > 0) {
        valid = localSize == expectedSize;
      } else {
        valid = true;
      }
    } catch (_) {
      valid = expectedSize <= 0 || localSize == expectedSize;
    }

    if (valid) return true;
    try {
      await file.delete();
    } catch (_) {}
    return false;
  }
}

class DesktopUpdatePrefetcher {
  DesktopUpdatePrefetcher._();

  static final Map<String, _PrefetchEntry> _inFlight = {};

  static String workDirName({required String version, String? commitSha}) {
    final cleanVersion = version.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final shortSha = (commitSha != null && commitSha.length >= 7)
        ? '_${commitSha.substring(0, 7)}'
        : '';
    return 'update_$cleanVersion$shortSha';
  }

  static void startBackground({
    required Uri url,
    required File file,
    int expectedSize = 0,
    http.Client? client,
  }) {
    if (Platform.environment.containsKey('FLUTTER_TEST') && client == null) {
      return;
    }
    final key = file.path;
    if (_inFlight.containsKey(key)) return;

    final ownedClient = client == null ? http.Client() : null;
    final effectiveClient = client ?? ownedClient!;
    final entry = _PrefetchEntry(file: file, url: url);
    _inFlight[key] = entry;

    () async {
      try {
        final alreadyReady = await ResumableFileDownload.reuseExistingFile(
          client: effectiveClient,
          url: url,
          file: file,
          expectedSize: expectedSize,
        );
        if (alreadyReady) {
          entry.complete(true);
          return;
        }
        final dl = ResumableFileDownload(
          client: effectiveClient,
          url: url,
          file: file,
        );
        entry.download = dl;
        final ok = await dl.run(entry.notifyProgress);
        entry.complete(ok);
      } catch (e, st) {
        entry.completeError(e, st);
      } finally {
        _inFlight.remove(key);
        ownedClient?.close();
      }
    }();
  }

  static PrefetchAttachment? attachIfInFlight(
    File file,
    void Function(int received, int total) onProgress,
  ) {
    final entry = _inFlight[file.path];
    if (entry == null || entry.isDone) return null;
    entry.addListener(onProgress);
    if (entry.lastTotal > 0 || entry.lastReceived > 0) {
      onProgress(entry.lastReceived, entry.lastTotal);
    }
    return PrefetchAttachment._(entry, onProgress);
  }
}

class PrefetchAttachment {
  PrefetchAttachment._(this._entry, this._listener);

  final _PrefetchEntry _entry;
  final void Function(int received, int total) _listener;

  Future<bool> get future => _entry.future;

  Future<void> cancel() async {
    _entry.removeListener(_listener);
    await _entry.cancel();
  }

  void detach() {
    _entry.removeListener(_listener);
  }
}

class _PrefetchEntry {
  _PrefetchEntry({required this.file, required this.url});

  final File file;
  final Uri url;
  final Completer<bool> _completer = Completer<bool>();
  final List<void Function(int received, int total)> _listeners = [];
  ResumableFileDownload? download;
  int lastReceived = 0;
  int lastTotal = 0;

  bool get isDone => _completer.isCompleted;
  Future<bool> get future => _completer.future;

  void addListener(void Function(int received, int total) listener) {
    _listeners.add(listener);
  }

  void removeListener(void Function(int received, int total) listener) {
    _listeners.remove(listener);
  }

  void notifyProgress(int received, int total) {
    lastReceived = received;
    lastTotal = total;
    for (final listener in List.of(_listeners)) {
      listener(received, total);
    }
  }

  void complete(bool ok) {
    if (!_completer.isCompleted) _completer.complete(ok);
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (!_completer.isCompleted) {
      if (_listeners.isEmpty) {
        _completer.complete(false);
      } else {
        _completer.completeError(error, stackTrace);
      }
    }
  }

  Future<void> cancel() async {
    final dl = download;
    if (dl != null) {
      await dl.cancel();
    }
    if (!_completer.isCompleted) _completer.complete(false);
  }
}
