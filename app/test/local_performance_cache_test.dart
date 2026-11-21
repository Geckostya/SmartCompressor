import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/performance_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final outcome in [
    'saved',
    'default-software',
    'failed',
    'cancelled',
    'unverified',
  ]) {
    test(
      'only a current verified saved attempt trains cache: $outcome',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'sc-local-performance-',
        );
        final file = File('${root.path}/rates.json');
        final cache = await PerformanceCache.open(file, 'installation-A');
        final id = 'a' * 32;
        final ready = {
          'id': id,
          'uri': 'content://fixture/owned',
          'name': 'fixture.mp4',
          'mime': 'video/mp4',
          'phase': 'ready',
          'sourceBytes': 1000,
          'sourceSha256': 'b' * 64,
          'width': 1920,
          'height': 1080,
          'plannedVideoKbps': {'quality': 2000, 'compact': 1000},
          'sourceMedia': {
            'schema': 1,
            'mime': 'video/mp4',
            'width': 1920,
            'height': 1080,
            'encodedWidth': 1920,
            'encodedHeight': 1080,
            'hasAudio': true,
            'hasDate': false,
            'hasLocation': false,
            'durationMs': 120000,
            'nominalFrameRate': 30.0,
            'videoCodec': 'video/hevc',
            'audioCodec': 'audio/mp4a-latm',
          },
        };
        final journal = File('${root.path}/jobs.jsonl');
        await journal.writeAsString('${jsonEncode(ready)}\n');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const media = MethodChannel('smartcompressor/media');
        const events = MethodChannel('smartcompressor/media/progress');
        var begun = Completer<void>();
        var encoded = Completer<Object?>();
        messenger.setMockMethodCallHandler(events, (_) async => null);
        messenger.setMockMethodCallHandler(media, (call) async {
          switch (call.method) {
            case 'storageRoot':
              return root.path;
            case 'readPeer':
            case 'checkDestination':
            case 'checkLocalVideo':
            case 'release':
            case 'endForegroundWork':
              return null;
            case 'beginForegroundWork':
              return true;
            case 'encode':
              begun.complete();
              return encoded.future;
            case 'reservePublication':
              return 'content://fixture/copy';
            case 'publish':
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return {
                'uri': 'content://fixture/copy',
                'name': 'owned-copy.mp4',
              };
            default:
              throw StateError('Unexpected ${call.method}');
          }
        });
        var jobs = LocalJobs(performanceCache: cache);
        addTearDown(() async {
          jobs.dispose();
          messenger.setMockMethodCallHandler(media, null);
          messenger.setMockMethodCallHandler(events, null);
          await root.delete(recursive: true);
        });
        await jobs.initialize();
        await jobs.start(
          photoCompact: false,
          videoCompact: false,
          keepPhotoMetadata: false,
          waitForCompletion: false,
        );
        await begun.future;
        var attempt = jobs.items.single.attempt;
        Future<void> event(Map<String, Object?> packet) =>
            messenger.handlePlatformMessage(
              events.name,
              const StandardMethodCodec().encodeSuccessEnvelope({
                'id': attempt,
                ...packet,
              }),
              null,
            );
        await event({'phase': 'encoding'});
        await event({'progress': .2});
        expect(
          cache.keyCount,
          0,
          reason: 'An active attempt must not train its own prior',
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));
        await event({'phase': 'validating_output'});
        if (outcome == 'failed' || outcome == 'cancelled') {
          encoded.completeError(
            PlatformException(
              code: outcome == 'failed' ? 'video_color_changed' : 'cancelled',
            ),
          );
        } else {
          encoded.complete({
            'bytes': 500,
            'sha256': 'c' * 64,
            'smaller': true,
            'captureMetadataVerified': outcome != 'unverified',
            'codecBackend': {
              'encoderHardwareAccelerated': outcome != 'default-software',
            },
            'softwareFallback': false,
          });
        }
        for (var n = 0; n < 200 && jobs.busy; n++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(jobs.busy, false);
        expect(
          cache.keyCount,
          {'saved', 'default-software'}.contains(outcome) ? greaterThan(0) : 0,
        );
        final warmed = await PerformanceCache.open(file, 'installation-A');
        expect(warmed.keyCount, cache.keyCount);
        if ({'saved', 'default-software'}.contains(outcome)) {
          jobs.dispose();
          await journal.writeAsString('${jsonEncode(ready)}\n');
          begun = Completer<void>();
          encoded = Completer<Object?>();
          jobs = LocalJobs(performanceCache: warmed);
          await jobs.initialize();
          await jobs.start(
            photoCompact: false,
            videoCompact: false,
            keepPhotoMetadata: false,
            waitForCompletion: false,
          );
          await begun.future;
          attempt = jobs.items.single.attempt;
          await event({'phase': 'encoding'});
          await event({'progress': .2});
          expect(jobs.overallProgress.initial, true);
          expect(
            jobs.overallProgress.remaining,
            isNotNull,
            reason: 'Restarted matching device has an initial codec prior',
          );
          final before = jsonEncode(warmed.toJson());
          await Future<void>.delayed(const Duration(milliseconds: 5200));
          expect(jobs.overallProgress.stalled, true);
          expect(jobs.overallProgress.remaining, isNull);
          expect(
            jobs.overallProgress.fraction,
            .2,
            reason: 'A stalled timer cannot advance or reweight the observed fraction',
          );
          await event({'phase': 'validating_output'});
          expect(jobs.overallProgress.remaining, isNull);
          expect(
            jobs.overallProgress.fraction,
            isNull,
            reason: 'Output checking is not a fresh whole-encode estimate',
          );
          encoded.completeError(PlatformException(code: 'cancelled'));
          for (var n = 0; n < 200 && jobs.busy; n++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(
            jsonEncode(warmed.toJson()),
            before,
            reason: 'Cancelled warm attempt cannot update the prior',
          );
        }
        final foreign = await PerformanceCache.open(file, 'installation-B');
        expect(foreign.keyCount, 0);
        jobs.dispose();
        jobs = LocalJobs(performanceCache: foreign);
        await jobs.initialize();
        expect(
          foreign.keyCount,
          0,
          reason: 'Imported journal performanceMs cannot train another device',
        );
      },
    );
  }
}
