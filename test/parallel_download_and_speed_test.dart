import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:anymex/utils/download_isolate_pool.dart' as dl;
import 'package:anymex/utils/download_speed_tracker.dart';
import 'package:anymex/utils/parallel_download_scheduler.dart';
import 'package:anymex_extension_runtime_bridge/Models/Source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('DownloadSpeedTracker', () {
    test('reports instant speed immediately on first byte burst without 0 KB/s lag', () {
      final tracker = DownloadSpeedTracker(windowMs: 1500, minSpanMs: 250);
      tracker.markStarted('ch1', nowMs: 1000);

      // 256 KB arrives 150ms after start -> denominator clamps to minSpanMs (250ms)
      final speed = tracker.recordTotalBytes('ch1', 256 * 1024, nowMs: 1150);
      expect(speed, closeTo((256 * 1024) / 0.25, 1.0));
    });

    test('never drops bytes when parallel pages finish within milliseconds', () {
      final tracker = DownloadSpeedTracker(windowMs: 1500, minSpanMs: 250);
      tracker.markStarted('ch1', nowMs: 0);

      // 4 parallel pages finish within 30ms of each other (old code dropped <80ms bursts)
      tracker.recordTotalBytes('ch1', 100 * 1024, nowMs: 500);
      tracker.recordTotalBytes('ch1', 200 * 1024, nowMs: 510);
      tracker.recordTotalBytes('ch1', 350 * 1024, nowMs: 520);
      final speed = tracker.recordTotalBytes('ch1', 500 * 1024, nowMs: 530);

      // 500 KB over 530ms elapsed
      expect(speed, closeTo((500 * 1024) / 0.53, 2.0));
      expect(tracker.getTotalBytes('ch1'), equals(500 * 1024));
    });

    test('evicts stale samples cleanly and decays to 0 B/s on stalls', () {
      final tracker = DownloadSpeedTracker(windowMs: 1000, minSpanMs: 250);
      tracker.markStarted('ch1', nowMs: 0);

      tracker.recordTotalBytes('ch1', 1024 * 1024, nowMs: 1000);
      expect(tracker.getSpeed('ch1', nowMs: 1000), closeTo(1024 * 1024, 1.0));

      // Still inside window at 1800ms
      expect(tracker.getSpeed('ch1', nowMs: 1800), greaterThan(0));

      // Past window at 2100ms -> drops to 0
      expect(tracker.getSpeed('ch1', nowMs: 2100), equals(0.0));
    });

    test('sums total instantaneous speed across multiple concurrent tasks', () {
      final tracker = DownloadSpeedTracker(windowMs: 1000, minSpanMs: 250);
      tracker.markStarted('a_ch1', nowMs: 0);
      tracker.markStarted('b_ch1', nowMs: 0);

      tracker.recordTotalBytes('a_ch1', 500 * 1024, nowMs: 1000);
      tracker.recordTotalBytes('b_ch1', 1500 * 1024, nowMs: 1000);

      final total = tracker.totalSpeed(['a_ch1', 'b_ch1'], nowMs: 1000);
      expect(total, closeTo(2000 * 1024, 1.0));
      expect(DownloadSpeedTracker.formatSpeed(total), equals('1.95 MB/s'));
    });
  });

  group('ParallelSeriesScheduler', () {
    test('downloads multiple chapters of a single series in parallel above 5 without artificial cap', () {
      final scheduler = ParallelSeriesScheduler<String>();
      for (var i = 1; i <= 12; i++) {
        scheduler.enqueue(taskId: 'a_$i', seriesKey: 'series_a', payload: 'A#$i');
      }

      final batch = scheduler.takeNextBatch(
        maxConcurrentTasks: 8,
        maxParallelSeries: 3,
      );
      expect(batch, equals(['A#1', 'A#2', 'A#3', 'A#4', 'A#5', 'A#6', 'A#7', 'A#8']));
      expect(scheduler.runningCount, equals(8));
      expect(scheduler.pendingCount, equals(4));
    });

    test('balances parallel chapters across multiple series fairly', () {
      final scheduler = ParallelSeriesScheduler<String>();
      for (var i = 1; i <= 5; i++) {
        scheduler.enqueue(taskId: 'a_$i', seriesKey: 'series_a', payload: 'A#$i');
      }
      for (var i = 1; i <= 5; i++) {
        scheduler.enqueue(taskId: 'b_$i', seriesKey: 'series_b', payload: 'B#$i');
      }
      for (var i = 1; i <= 5; i++) {
        scheduler.enqueue(taskId: 'c_$i', seriesKey: 'series_c', payload: 'C#$i');
      }

      final batch = scheduler.takeNextBatch(
        maxConcurrentTasks: 6,
        maxParallelSeries: 3,
      );
      expect(batch, equals(['A#1', 'B#1', 'C#1', 'A#2', 'B#2', 'C#2']));
      expect(scheduler.activeSeriesCount, equals(3));
      expect(scheduler.runningCountForSeries('series_a'), equals(2));
      expect(scheduler.runningCountForSeries('series_b'), equals(2));
      expect(scheduler.runningCountForSeries('series_c'), equals(2));
    });

    test('prevents large queued series from starving a newly added second series', () {
      final scheduler = ParallelSeriesScheduler<String>();
      for (var i = 1; i <= 20; i++) {
        scheduler.enqueue(taskId: 'a_$i', seriesKey: 'series_a', payload: 'A#$i');
      }

      // Series A initially claims all 4 slots.
      final first = scheduler.takeNextBatch(
        maxConcurrentTasks: 4,
        maxParallelSeries: 3,
      );
      expect(first, equals(['A#1', 'A#2', 'A#3', 'A#4']));

      // User now queues Series B.
      for (var i = 1; i <= 10; i++) {
        scheduler.enqueue(taskId: 'b_$i', seriesKey: 'series_b', payload: 'B#$i');
      }

      // Two chapters of Series A finish -> Series B immediately receives both freed slots.
      scheduler.markFinished('a_1');
      scheduler.markFinished('a_2');

      final next = scheduler.takeNextBatch(
        maxConcurrentTasks: 4,
        maxParallelSeries: 3,
      );
      expect(next, equals(['B#1', 'B#2']));
      expect(scheduler.runningCountForSeries('series_a'), equals(2));
      expect(scheduler.runningCountForSeries('series_b'), equals(2));
    });

    test('respects maxParallelSeries cap and promotes waiting series once a slot frees', () {
      final scheduler = ParallelSeriesScheduler<String>();
      scheduler.enqueue(taskId: 'a_1', seriesKey: 'A', payload: 'A1');
      scheduler.enqueue(taskId: 'b_1', seriesKey: 'B', payload: 'B1');
      scheduler.enqueue(taskId: 'c_1', seriesKey: 'C', payload: 'C1');
      scheduler.enqueue(taskId: 'c_2', seriesKey: 'C', payload: 'C2');

      final first = scheduler.takeNextBatch(
        maxConcurrentTasks: 6,
        maxParallelSeries: 2,
      );
      expect(first, equals(['A1', 'B1']));
      expect(scheduler.activeSeriesCount, equals(2));

      // Series A finishes -> Series C immediately activates with both its chapters!
      scheduler.markFinished('a_1');
      final next = scheduler.takeNextBatch(
        maxConcurrentTasks: 6,
        maxParallelSeries: 2,
      );
      expect(next, equals(['C1', 'C2']));
      expect(scheduler.activeSeriesCount, equals(2));
    });
  });

  group('DownloadIsolatePool dynamic scaling, streaming speed & parallel chunking', () {
    late HttpServer server;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('anymex_parallel_test_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });

    tearDown(() async {
      await server.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resizes pool dynamically and runs 6 chapters simultaneously in parallel', () async {
      int inFlight = 0;
      int peakInFlight = 0;
      final jpegHeader = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(2048, 0x42)]);

      server.listen((req) async {
        inFlight++;
        peakInFlight = max(peakInFlight, inFlight);
        await Future.delayed(const Duration(milliseconds: 200));
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('image', 'jpeg');
        req.response.add(jpegHeader);
        await req.response.close();
        inFlight--;
      });

      await dl.DownloadIsolatePool.instance.resize(6);
      expect(dl.DownloadIsolatePool.instance.poolSize, equals(6));

      final futures = List.generate(6, (idx) async {
        final done = Completer<void>();
        await dl.DownloadIsolatePool.instance.submitFileDownload(
          taskId: 'parallel_ch_$idx',
          pageUrls: [
            dl.PageUrl(
              url: 'http://127.0.0.1:${server.port}/ch$idx/p1.jpg',
              fileName: p.join(tempDir.path, 'ch_${idx}_p1.jpg'),
            ),
          ],
          concurrentDownloads: 2,
          itemType: ItemType.manga,
          onProgress: (_) {},
          onComplete: () => done.complete(),
          onError: (e) => done.completeError(e),
        );
        return done.future;
      });

      await Future.wait(futures).timeout(const Duration(seconds: 15));
      expect(peakInFlight, greaterThanOrEqualTo(5),
          reason: 'Dynamic pool resize should allow >=5 simultaneous chapter transfers');
    });

    test('emits live streaming byte updates before a manga page finishes', () async {
      final chunk = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(32 * 1024, 0x55)]);

      server.listen((req) async {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('image', 'jpeg');
        req.response.bufferOutput = false;
        req.response.add(chunk);
        await req.response.flush();
        await Future.delayed(const Duration(milliseconds: 180));
        req.response.add(Uint8List(32 * 1024));
        await req.response.flush();
        await Future.delayed(const Duration(milliseconds: 180));
        req.response.add(Uint8List(32 * 1024));
        await req.response.close();
      });

      final midPageByteEvents = <int>[];
      final done = Completer<void>();
      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'streaming_manga_speed_test',
        pageUrls: [
          dl.PageUrl(
            url: 'http://127.0.0.1:${server.port}/slow_page.jpg',
            fileName: p.join(tempDir.path, 'slow_page.jpg'),
          ),
        ],
        concurrentDownloads: 1,
        itemType: ItemType.manga,
        onProgress: (prog) {
          if (prog.completed == 0 && (prog.bytes ?? 0) > 0) {
            midPageByteEvents.add(prog.bytes!);
          }
        },
        onComplete: () => done.complete(),
        onError: (e) => done.completeError(e),
      );

      await done.future.timeout(const Duration(seconds: 10));
      expect(midPageByteEvents, isNotEmpty,
          reason: 'Should emit streaming bytes mid-page for live instant speed');
    });

    test('downloads direct video in parallel HTTP range chunks when supported', () async {
      const totalBytes = 2 * 1024 * 1024 + 137;
      final payload = Uint8List(totalBytes);
      for (var i = 0; i < totalBytes; i++) {
        payload[i] = i & 0xFF;
      }

      int rangeRequests = 0;
      server.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range != null && range.startsWith('bytes=')) {
          final parts = range.substring(6).split('-');
          final start = int.parse(parts[0]);
          final end = parts[1].isEmpty ? totalBytes - 1 : int.parse(parts[1]);
          if (!(start == 0 && end == 0)) {
            rangeRequests++;
          }
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/$totalBytes',
          );
          req.response.contentLength = end - start + 1;
          req.response.add(payload.sublist(start, end + 1));
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.contentLength = totalBytes;
        req.response.add(payload);
        await req.response.close();
      });

      final outFile = File(p.join(tempDir.path, 'episode_1.mp4'));
      final done = Completer<void>();
      var maxReportedBytes = 0;

      await dl.DownloadIsolatePool.instance.submitFileDownload(
        taskId: 'chunked_video_test',
        pageUrls: [
          dl.PageUrl(
            url: 'http://127.0.0.1:${server.port}/ep1.mp4',
            fileName: outFile.path,
          ),
        ],
        concurrentDownloads: 1,
        chunkCount: 4,
        itemType: ItemType.anime,
        onProgress: (prog) {
          if ((prog.bytes ?? 0) > maxReportedBytes) {
            maxReportedBytes = prog.bytes!;
          }
        },
        onComplete: () => done.complete(),
        onError: (e) => done.completeError(e),
      );

      await done.future.timeout(const Duration(seconds: 15));
      expect(rangeRequests, equals(4));
      expect(maxReportedBytes, equals(totalBytes));
      expect(await outFile.length(), equals(totalBytes));
      final written = await outFile.readAsBytes();
      expect(written, equals(payload));
    });
  });
}
