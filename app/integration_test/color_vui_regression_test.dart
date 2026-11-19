import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'jpeg_stream_test.dart' show identifier;
import 'video_color_test.dart' as previous;
import 'support/color_video_fixture.dart';

import 'package:smart_compressor/sha256.dart';

const media = MethodChannel('smartcompressor/media');
const enabled = bool.fromEnvironment('SC_COLOR_REVIEW');
const caseLocation = String.fromEnvironment(
  'SC_COLOR_CASES_DIR',
  defaultValue:
      '/sdcard/Android/data/com.example.smart_compressor/files/colorcases',
);

Future<String> sha256File(File file) async {
  final digest = Sha256();
  await for (final block in file.openRead()) {
    digest.add(block);
  }
  return digest.close();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'exact VUI-only color intake, native encode and strict output checks',
    (tester) async {
      await tester.runAsync(() async {
        final root = (await media.invokeMethod<String>('storageRoot'))!;
        final caseRoot = caseLocation.startsWith('/')
            ? caseLocation
            : '$root/$caseLocation';
        final cases = jsonDecode(
          await File('$caseRoot/manifest.json').readAsString(),
        ) as List;
        final reports = <Object?>[];
        for (final raw in cases) {
          final c = raw as Map;
          final name = c['name'] as String;
          final extension = (c['file'] as String).split('.').last;
          final expectedConversion = c['conversion'] as String?;
          final id = identifier();
          final dir = Directory('$root/media/fixture-$id')
            ..createSync(recursive: true);
          final input = await File('$caseRoot/${c['file']}')
              .copy('${dir.path}/input.$extension');
          final uri =
              'content://com.example.smart_compressor.media/working_media/fixture-$id/input.$extension';
          final watch = Stopwatch()..start();
          final inputDigest = await sha256File(input);
          try {
            final selected = (await media.invokeMapMethod<String, Object?>(
              'prepareMetadata',
              {'id': id, 'uri': uri},
            ))!;
            if (c['reject'] == true) {
              await expectLater(
                media.invokeMethod<void>('checkLocalVideo', {'id': id}),
                throwsA(
                  isA<PlatformException>().having(
                    (e) => e.code,
                    'code',
                    'local_video_color_unsupported',
                  ),
                ),
              );
              reports.add({'case': name, 'rejectedSafely': true});
              continue;
            }
            final conversion =
                (selected['media'] as Map)['colorConversion'] as String?;
            expect(
              conversion,
              isIn([
                expectedConversion,
                ...(c['optionalConversions'] as List? ?? const []),
              ]),
            );
            final preflight = {'id': id, 'colorConversion': ?conversion};
            if (conversion != null) {
              await expectLater(
                media.invokeMethod<void>('checkLocalVideo', {'id': id}),
                throwsA(
                  isA<PlatformException>().having(
                    (e) => e.code,
                    'code',
                    'local_video_color_unsupported',
                  ),
                ),
              );
            }
            await media.invokeMethod<void>('checkLocalVideo', preflight);
            final keep = c['keep'] == true;
            if (name.contains('metadata-')) {
              expect(
                selected['hasDate'],
                isTrue,
                reason: 'The control must actually contain a capture date',
              );
              expect(
                selected['hasLocation'],
                isTrue,
                reason: 'The control must actually contain readable GPS',
              );
            }
            final prepared = (await media.invokeMapMethod<String, Object?>(
              'prepareUse',
              {'id': id, 'copy': false, 'preserveMetadata': keep},
            ))!;
            final attempt = identifier();
            expect(await sha256File(input), inputDigest);
            final result = (await media.invokeMapMethod<String, Object?>(
              'encode',
              {
                'id': id,
                'attempt': attempt,
                'sourceSha256': prepared['sha256'],
                'compact': true,
                'keepVideoMetadata': keep,
                'colorConversion': ?conversion,
              },
            ))!;
            final output = File('$root/media/$id/result-$attempt.mp4');
            await output.copy('$caseRoot/$name-output.mp4');
            expect(result['captureMetadataVerified'], isTrue);
            expect(result['colorConversion'], conversion);
            if (name.contains('metadata-')) {
              expect(result['hasDate'], keep);
              expect(result['hasLocation'], keep);
            }
            expect((result['media'] as Map)['colorTagsConflict'], isFalse);
            final report = {
              'case': name,
              'ms': watch.elapsedMilliseconds,
              'inputBytes': input.lengthSync(),
              'outputBytes': output.lengthSync(),
              'sourceMedia': selected['media'] ?? selected['sourceMedia'],
              'outputMedia': result['media'],
              'backend': result['codecBackend'],
              'fallback': result['softwareFallback'],
            };
            reports.add(report);
            // Only anonymous case IDs and technical descriptors, never private names/GPS.
            debugPrint(
              'SC_COLOR_CASE ${jsonEncode({'case': name, 'ms': watch.elapsedMilliseconds, 'inputBytes': input.lengthSync(), 'outputBytes': output.lengthSync(), 'backend': result['codecBackend']})}',
            );
          } catch (error) {
            reports.add({
              'case': name,
              'error': error is PlatformException
                  ? error.code
                  : error.runtimeType.toString(),
              if (error is PlatformException) 'message': error.message,
            });
            if (error is! PlatformException ||
                (error.code != c['expectedError'] &&
                    !(c['optionalDeviceErrors'] as List? ?? const []).contains(
                      error.code,
                    ))) {
              rethrow;
            }
          } finally {
            expect(await sha256File(input), inputDigest);
            await File('$caseRoot/reports.json')
                .writeAsString(jsonEncode(reports), flush: true);
            await media.invokeMethod<void>('release', {'id': id});
            await dir.delete(recursive: true);
          }
        }
      });
    },
    skip: !enabled || !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 40)),
  );

  testWidgets(
    'existing contradictory input and returned-color safety regressions',
    (tester) async {
      await tester.runAsync(() async {
        await previous.withSource(base64Decode(conflictingVideoBase64), (
          id,
          root,
          staged,
        ) async {
          expect((staged['media'] as Map)['colorTagsConflict'], isTrue);
          await media.invokeMethod<void>('checkLocalVideo', {'id': id});
          final result = (await media.invokeMapMethod<String, Object?>(
            'encode',
            {
              'id': id,
              'attempt': identifier(),
              'sourceSha256': staged['sha256'],
              'compact': true,
              'keepPhotoMetadata': false,
            },
          ))!;
          final output = result['media'] as Map;
          expect(output['colorTagsConflict'], isFalse);
          expect(output['colorSpace'], 'bt709');
          expect(output['colorRange'], 'limited');
        });
        await previous.withSource(base64Decode(consistentVideoBase64), (
          id,
          root,
          staged,
        ) async {
          final bytes = base64Decode(conflictingRangeVideoBase64);
          final attempt = identifier();
          final request = {
            'id': id,
            'attempt': attempt,
            'sourceSha256': staged['sha256'],
            'bytes': bytes.length,
            'resultSha256': Sha256.of(bytes),
          };
          final paths = (await media.invokeMapMethod<String, Object?>(
            'remotePaths',
            request,
          ))!;
          File(paths['scratch'] as String).writeAsBytesSync(bytes, flush: true);
          await expectLater(
            media.invokeMethod<Object?>('verifyReturn', request),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'video_color_changed',
              ),
            ),
          );
          expect(
            File('$root/media/$id/result-$attempt.mp4').existsSync(),
            isFalse,
          );
        });
      });
    },
    skip: !enabled || !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
