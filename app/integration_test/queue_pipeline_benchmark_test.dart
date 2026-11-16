import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'jpeg_stream_test.dart' as jpeg;

const _media = MethodChannel('smartcompressor/media');

/// Opt-in owned fixtures, no gallery publication. Samples guest CPU time, not
/// hardware video-engine utilization. The encoder remains strictly serialized.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_PIPELINE_BENCH');
  testWidgets(
    'serial encode versus overlapping independent preparation',
    (tester) async {
      await tester.runAsync(() async {
        final root = (await _media.invokeMethod<String>('storageRoot'))!;
        final input = File(
          '/sdcard/Android/data/com.example.smart_compressor/files/scbench/pipeline-hevc.mp4',
        );
        expect(input.existsSync(), isTrue);
        final fixtureId = jpeg.identifier();
        final folder = Directory('$root/media/fixture-$fixtureId')
          ..createSync(recursive: true);
        final video = File('${folder.path}/input.mp4');
        await input.openRead().pipe(video.openWrite());
        final photoInput = File(
          '/sdcard/Android/data/com.example.smart_compressor/files/scbench/photo-30mp.jpg',
        );
        final photo = File('${folder.path}/input.jpg');
        await photoInput.openRead().pipe(photo.openWrite());
        String uri(String name) =>
            'content://com.example.smart_compressor.media/working_media/fixture-$fixtureId/$name';
        final output = Directory('$root/queue-review')
          ..createSync(recursive: true);
        final records = <Map<String, Object?>>[];
        try {
          for (final mode in ['serial', 'overlap', 'serial-repeat']) {
            final videoId = jpeg.identifier(), photoId = jpeg.identifier();
            final metadata = await _media.invokeMapMethod<String, Object?>(
              'prepareMetadata',
              {'id': videoId, 'uri': uri('input.mp4')},
            );
            final prepared = (await _media.invokeMapMethod<String, Object?>(
              'prepareUse',
              {'id': videoId, 'copy': false},
            ))!;
            final samples = <Map<String, Object?>>[];
            var sampling = false;
            Future<void> sample() async {
              if (sampling) return;
              sampling = true;
              try {
                final threads = <String, Object?>{};
                await for (final entry in Directory('/proc/self/task').list()) {
                  try {
                    final stat = await File('${entry.path}/stat')
                        .readAsString();
                    final end = stat.lastIndexOf(')');
                    final fields = stat.substring(end + 2).split(' ');
                    threads[entry.uri.pathSegments
                        .where((part) => part.isNotEmpty)
                        .last] = {
                      'name': stat.substring(stat.indexOf('(') + 1, end),
                      'userTicks': int.parse(fields[11]),
                      'systemTicks': int.parse(fields[12]),
                      'lastCpu': int.parse(fields[36]),
                    };
                  } on Object {
                    /* Thread can finish between enumeration and read. */
                  }
                }
                samples.add({
                  'atUs': DateTime.now().microsecondsSinceEpoch,
                  'threads': threads,
                  'status': await File('/proc/self/status').readAsString(),
                  'cores': await File('/proc/stat')
                      .readAsString()
                      .catchError((_) => 'unavailable'),
                });
              } finally {
                sampling = false;
              }
            }

            await sample();
            final timer = Timer.periodic(
              const Duration(milliseconds: 500),
              (_) => unawaited(sample()),
            );
            final watch = Stopwatch()..start();
            debugPrint('SC_PIPELINE_BEGIN $mode');
            Map<String, Object?>? encoded;
            Map<String, Object?>? cheap;
            Future<void> encode() async {
              final encodeWatch = Stopwatch()..start();
              encoded = await _media.invokeMapMethod<String, Object?>(
                'encode',
                {
                  'id': videoId,
                  'attempt': videoId,
                  'sourceSha256': prepared['sha256'],
                  'compact': true,
                  'keepVideoMetadata': false,
                  'keepPhotoMetadata': false,
                },
              );
              encoded!['wallMs'] = encodeWatch.elapsedMilliseconds;
            }

            Future<void> prepare() async {
              final prepWatch = Stopwatch()..start();
              final meta = await _media.invokeMapMethod<String, Object?>(
                'prepareMetadata',
                {'id': photoId, 'uri': uri('input.jpg')},
              );
              final use = await _media.invokeMapMethod<String, Object?>(
                'prepareUse',
                {'id': photoId, 'copy': false},
              );
              final thumb = await _media.invokeMapMethod<Object?, Object?>(
                'selectionUriThumbnail',
                {'uri': uri('input.jpg')},
              );
              cheap = {
                'wallMs': prepWatch.elapsedMilliseconds,
                'metadata': meta?['timings'],
                'prepare': use?['timings'],
                'thumbnail': thumb?['timings'],
              };
            }

            try {
              if (mode == 'overlap') {
                await Future.wait([encode(), prepare()]);
              } else {
                await encode();
                await prepare();
              }
              expect(encoded?['bytes'], greaterThan(0));
              expect(
                File('$root/media/$videoId/original').existsSync(),
                isFalse,
              );
              final record = <String, Object?>{
                'mode': mode,
                'wallMs': watch.elapsedMilliseconds,
                'inputBytes': video.lengthSync(),
                'sourceMedia': metadata?['media'],
                'directPreparation': prepared['timings'],
                'encode': encoded,
                'cheap': cheap,
                'physicalDevice': false,
                'samples': samples,
              };
              records.add(record);
              debugPrint(
                'SC_PIPELINE_END ${jsonEncode({...record}..remove('samples'))}',
              );
            } finally {
              timer.cancel();
              while (sampling) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              await _media.invokeMethod<void>('release', {'id': videoId});
              await _media.invokeMethod<void>('release', {'id': photoId});
            }
          }
        } finally {
          await File('${output.path}/pipeline-benchmark.json')
              .writeAsString(jsonEncode(records));
          await folder.delete(recursive: true);
        }
      });
    },
    skip: !Platform.isAndroid || !enabled,
    timeout: const Timeout(Duration(minutes: 25)),
  );
}
