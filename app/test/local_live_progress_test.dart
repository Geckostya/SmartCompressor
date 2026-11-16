import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/queue_progress.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'first video, append, failed retry and codec pass reset stay scoped',
    () async {
      final root = await Directory.systemTemp.createTemp('sc-live-progress-');
      final journal = File('${root.path}/jobs.jsonl');
      final first = 'a' * 32;
      final rows = [
        for (final id in [first])
          jsonEncode({
            'id': id,
            'uri': 'content://fixture/$id',
            'name': 'fixture.mp4',
            'mime': 'video/mp4',
            'phase': 'ready',
            'sourceSha256': 'c' * 64,
            'sourceBytes': 100,
            'width': 1920,
            'height': 1080,
            'sourceMedia': {
              'schema': 1,
              'mime': 'video/mp4',
              'encodedWidth': 1920,
              'encodedHeight': 1080,
              'hasAudio': true,
              'hasDate': false,
              'hasLocation': false,
              'width': 1920,
              'height': 1080,
              'durationMs': 120000,
              'videoCodec': 'video/hevc',
            },
          }),
      ];
      await journal.writeAsString('${rows.join('\n')}\n');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const events = MethodChannel('smartcompressor/media/progress');
      final firstStarted = Completer<void>(), secondStarted = Completer<void>();
      final firstOutput = Completer<Object?>(),
          secondOutput = Completer<Object?>();
      var encodes = 0;
      final encodedIds = <String>[];
      messenger.setMockMethodCallHandler(events, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        switch (call.method) {
          case 'storageRoot':
            return root.path;
          case 'checkDestination':
          case 'checkLocalVideo':
          case 'readPeer':
          case 'endForegroundWork':
          case 'discard':
            return null;
          case 'beginForegroundWork':
          case 'extendForegroundWork':
            return true;
          case 'pick':
            return [
              {
                'uri': 'content://fixture/second',
                'name': 'second.mp4',
                'mime': 'video/mp4',
              },
            ];
          case 'prepareMetadata':
          case 'prepareUse':
          case 'stage':
            return {
              'mime': 'video/mp4',
              'bytes': 100,
              'sha256': 'c' * 64,
              'width': 1920,
              'height': 1080,
              'sourceMode': 'direct',
              'media': {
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
                'videoCodec': 'video/hevc',
              },
            };
          case 'encode':
            encodedIds.add(call.arguments['id'] as String);
            encodes++;
            if (encodes == 1) {
              firstStarted.complete();
              return firstOutput.future;
            }
            if (encodes == 2) {
              secondStarted.complete();
              return secondOutput.future;
            }
            return {'smaller': false, 'sha256': 'd' * 64, 'bytes': 200};
          default:
            throw StateError('Unexpected operation: ${call.method}');
        }
      });
      final jobs = LocalJobs();
      addTearDown(() async {
        jobs.dispose();
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(events, null);
        await root.delete(recursive: true);
      });
      Future<void> event(String attempt, Map<String, Object?> packet) =>
          messenger.handlePlatformMessage(
            events.name,
            const StandardMethodCodec().encodeSuccessEnvelope({
              'id': attempt,
              ...packet,
            }),
            null,
          );
      await jobs.initialize();
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
        expectedReadyIds: {first},
        waitForCompletion: false,
      );
      await firstStarted.future;
      final oldAttempt = jobs.items
          .firstWhere((item) => item.id == first)
          .attempt!;
      await event(oldAttempt, {'phase': 'encoding'});
      await event(oldAttempt, {'progress': .25});
      expect(jobs.overallProgress.scope, QueueEstimateScope.currentEncoding);
      expect(jobs.overallProgress.fraction, .25);
      expect(jobs.overallProgress.remaining, isNull);
      await jobs.select();
      expect(
        jobs.items.where((item) => item.phase == LocalPhase.ready),
        isNotEmpty,
        reason: '${jobs.error}; ${jobs.items.map((item) => item.data)}',
      );
      final second = jobs.items
          .singleWhere((item) => item.phase == LocalPhase.ready)
          .id;
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
        expectedReadyIds: {second},
        waitForCompletion: false,
      );
      expect(jobs.overallProgress.scope, QueueEstimateScope.encodingQueue);
      expect(jobs.overallProgress.fraction, .125);
      firstOutput.completeError(
        PlatformException(code: 'metadata_unsupported'),
      );
      await secondStarted.future;
      final current = jobs.items.firstWhere((item) => item.id == second);
      await event(current.attempt!, {'phase': 'encoding'});
      await event(current.attempt!, {'progress': .1});
      await event(oldAttempt, {'progress': .9});
      expect(
        jobs.progress,
        .1,
        reason: 'Old attempts cannot overwrite active progress',
      );
      expect(
        jobs.overallProgress.fraction,
        .1,
        reason: 'Failed work is not pending or saved',
      );
      final failed = jobs.items.firstWhere((item) => item.id == first);
      await jobs.retry(failed, waitForCompletion: false);
      final waiting =
          jobs.queueItems.where((item) => !item.processingTerminal).toList()
            ..sort(
              (a, b) => (a.data['queueOrder'] as int).compareTo(
                b.data['queueOrder'] as int,
              ),
            );
      expect(waiting.map((item) => item.id), [second, first]);
      expect(jobs.overallProgress.fraction, .05);
      await event(current.attempt!, {'phase': 'encoding', 'software': true});
      expect(
        jobs.overallProgress.fraction,
        0,
        reason: 'A confirmed new codec pass starts at zero',
      );
      expect(jobs.overallProgress.remaining, isNull);
      secondOutput.complete({
        'smaller': false,
        'sha256': 'd' * 64,
        'bytes': 200,
      });
      for (var n = 0; n < 200 && jobs.busy; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(jobs.busy, false);
      expect(encodes, 3);
      expect(encodedIds, [first, second, first]);
    },
  );
}
