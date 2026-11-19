import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/local_jobs.dart';

const _media = MethodChannel('smartcompressor/media');
const _viewer = MethodChannel('smartcompressor/viewer');
const _prefix = 'sc_compat_';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'MediaStore MOV and WebM survive a per-file failure, export and comparison',
    (tester) async {
      await tester.runAsync(() async {
        const names = ['mov-pcm.mov', 'extra-track.mp4', 'webm-vp9-opus.webm'];
        final rows = <String, String>{};
        final scan = Stopwatch()..start();
        do {
          final page = (await _media.invokeMapMethod<String, Object?>(
            'catalogPage',
            {'kind': 'video', 'sort': 'newest', 'offset': 0, 'limit': 60},
          ))!;
          for (final row in (page['items'] as List).cast<Map>()) {
            final name = row['name'] as String;
            if (name.startsWith(_prefix)) {
              rows[name.substring(_prefix.length)] = row['uri'] as String;
            }
          }
          if (names.every(rows.containsKey)) break;
          await Future<void>.delayed(const Duration(seconds: 1));
        } while (scan.elapsed < const Duration(seconds: 30));
        expect(rows.keys, containsAll(names), reason: 'MediaStore video scan');
        final jobs = LocalJobs();
        try {
          await jobs.initialize();
          await jobs.selectCatalog(names.map((name) => rows[name]!).toList());
          LocalItem job(String name) =>
              jobs.items.lastWhere((item) => item.uri == rows[name]);
          // MediaStore may expose a non-seekable descriptor for any input.
          // Explicitly stage it so track and codec checks run on the bytes.
          for (final name in names) {
            final item = job(name);
            if (item.phase == LocalPhase.ready &&
                item.data['requiresWorkingCopy'] == true) {
              await jobs.prepareWorkingCopy(item);
            }
          }
          expect(
            job(names[0]).sourceMedia?.text('audioCodec'),
            'audio/raw',
            reason: job(names[0]).error,
          );
          expect(
            job(names[1]).phase,
            LocalPhase.failed,
            reason: job(names[1]).error,
          );
          expect(job(names[1]).data['errorCode'], 'unsupported_media');
          expect(
            job(names[2]).sourceMedia?.text('videoCodec'),
            'video/x-vnd.on2.vp9',
          );
          await jobs.start(
            photoCompact: true,
            videoCompact: true,
            keepPhotoMetadata: false,
            keepVideoMetadata: false,
            colorConversions: {
              for (final item in jobs.items)
                item.id: ?item.sourceMedia?.text('colorConversion'),
            },
          );
          expect(job(names[1]).phase, LocalPhase.failed);
          for (final name in [names[0], names[2]]) {
            final item = job(name);
            expect(
              item.phase,
              LocalPhase.saved,
              reason: '${item.name} ${item.data['error']}',
            );
            expect(item.savedName, endsWith('.mp4'));
            expect(item.outputBytes, lessThan(item.sourceBytes!));
            expect(item.outputMedia?.text('audioCodec'), 'audio/mp4a-latm');
            final sources = await jobs.viewerSources(item, copy: true);
            expect(sources.map((source) => source.label), [
              'Оригинал',
              'Копия',
            ]);
            for (final source in sources) {
              final result = (await _viewer.invokeMapMethod<String, Object?>(
                'open',
                {
                  'uri': source.uri,
                  'mime': source.mime,
                  'sha256': source.sha256,
                },
              ))!;
              final id = result['session'] as String;
              try {
                final watch = Stopwatch()..start();
                while (true) {
                  final state = (await _viewer.invokeMapMethod<String, Object?>(
                    'state',
                    {'session': id},
                  ))!;
                  expect(state['error'], isNull);
                  if (state['ready'] == true) break;
                  expect(watch.elapsed, lessThan(const Duration(seconds: 15)));
                  await Future<void>.delayed(const Duration(milliseconds: 100));
                }
              } finally {
                await _viewer.invokeMethod<void>('close', {'session': id});
              }
            }
          }
        } finally {
          jobs.dispose();
        }
      });
    },
    skip: !Platform.isAndroid || !const bool.fromEnvironment('SC_COMPAT_QUEUE'),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
