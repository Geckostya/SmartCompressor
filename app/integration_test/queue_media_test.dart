import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/sha256.dart';

import 'jpeg_stream_test.dart' as jpeg;
import 'support/hevc_video_fixture.dart';
import 'support/color_video_fixture.dart';
import 'support/jpeg_fixture.dart';

const media = MethodChannel('smartcompressor/media');
const viewer = MethodChannel('smartcompressor/viewer');
const review = bool.fromEnvironment('SC_QUEUE_REVIEW');
Future<void> fixture(
  List<int> bytes,
  String extension,
  Future<void> Function(String, String, File, String) body,
) async {
  final root = (await media.invokeMethod<String>('storageRoot'))!;
  final id = jpeg.identifier();
  final dir = Directory('$root/media/fixture-$id')..createSync(recursive: true);
  final source = File('${dir.path}/input.$extension')
    ..writeAsBytesSync(bytes, flush: true);
  final uri =
      'content://com.example.smart_compressor.media/working_media/fixture-$id/input.$extension';
  try {
    await body(root, id, source, uri);
  } finally {
    await media.invokeMethod<void>('release', {'id': id});
    await dir.delete(recursive: true);
  }
}

Uint8List atom(String kind, List<int> body) => Uint8List.fromList([
  ...((ByteData(4)..setUint32(0, body.length + 8)).buffer.asUint8List()),
  ...latin1.encode(kind),
  ...body,
]);

Uint8List captureJpeg() {
  final tiff = Uint8List(253), data = ByteData(253);
  data.setUint16(0, 0x4949, Endian.little);
  data.setUint16(2, 42, Endian.little);
  data.setUint32(4, 8, Endian.little);
  void entry(int at, int tag, int type, int count, int value) {
    data.setUint16(at, tag, Endian.little);
    data.setUint16(at + 2, type, Endian.little);
    data.setUint32(at + 4, count, Endian.little);
    data.setUint32(at + 8, value, Endian.little);
  }

  data.setUint16(8, 3, Endian.little);
  entry(10, 0x112, 3, 1, 6);
  entry(22, 0x8769, 4, 1, 50);
  entry(34, 0x8825, 4, 1, 92);
  data.setUint16(50, 3, Endian.little);
  entry(52, 0x9003, 2, 20, 170);
  entry(64, 0x9291, 2, 4, 0x333231);
  entry(76, 0x9011, 2, 7, 190);
  data.setUint16(92, 6, Endian.little);
  entry(94, 1, 2, 2, 0x4e);
  entry(106, 2, 5, 3, 197);
  entry(118, 3, 2, 2, 0x45);
  entry(130, 4, 5, 3, 221);
  entry(142, 5, 1, 1, 0);
  entry(154, 6, 5, 1, 245);
  tiff.setAll(0, data.buffer.asUint8List());
  tiff.setAll(170, ascii.encode('2024:04:03 10:11:12\u0000'));
  tiff.setAll(190, ascii.encode('+03:00\u0000'));
  final values = ByteData.sublistView(tiff);
  for (final tuple in [
    (197, 55, 1),
    (205, 45, 1),
    (213, 792, 100),
    (221, 37, 1),
    (229, 36, 1),
    (237, 5616, 100),
    (245, 1234, 10),
  ]) {
    values.setUint32(tuple.$1, tuple.$2, Endian.little);
    values.setUint32(tuple.$1 + 4, tuple.$3, Endian.little);
  }
  final exif = [...ascii.encode('Exif\u0000\u0000'), ...tiff];
  return Uint8List.fromList([
    255,
    216,
    255,
    225,
    (exif.length + 2) >> 8,
    (exif.length + 2) & 255,
    ...exif,
    ...base64Decode(jpegQuadrantsBase64).skip(2),
  ]);
}

/// Owned fixtures only: append a movie with explicit UTC capture and ISO6709 GPS.
Uint8List captureFixture(List<int> input, {bool quickTimeItems = false}) {
  final source = Uint8List.fromList(input);
  final data = ByteData.sublistView(source);
  var at = 0;
  while (at < source.length) {
    final size = data.getUint32(at);
    final kind = latin1.decode(source.sublist(at + 4, at + 8));
    if (kind == 'moov') {
      final moov = source.sublist(at, at + size);
      final movie = ByteData.sublistView(moov);
      void dates(int begin, int end) {
        var child = begin;
        while (child < end) {
          final length = movie.getUint32(child);
          final type = latin1.decode(moov.sublist(child + 4, child + 8));
          if (const {'mvhd', 'tkhd', 'mdhd'}.contains(type)) {
            expect(moov[child + 8], 0);
            final offset = type == 'tkhd'
                ? 100
                : type == 'mdhd'
                ? 200
                : 0;
            movie.setUint32(child + 12, 3794890272 + offset);
            movie.setUint32(child + 16, 3794890273 + offset);
          }
          if (const {'trak', 'mdia'}.contains(type)) {
            dates(child + 8, child + length);
          }
          child += length;
        }
      }

      dates(8, moov.length);
      final location = ascii.encode('+55.752200+037.615600+123.4/');
      final gps = atom('©xyz', [0, location.length, 0, 0, ...location]);
      final metadata = atom(
        'udta',
        quickTimeItems
            ? atom('meta', [
                ...atom('hdlr', [
                  ...List<int>.filled(8, 0),
                  ...ascii.encode('mdir'),
                ]),
                ...atom('ilst', [
                  ...atom(
                    '©xyz',
                    atom('data', [...List<int>.filled(8, 0), ...location]),
                  ),
                  ...atom(
                    '©day',
                    atom('data', [
                      ...List<int>.filled(8, 0),
                      ...ascii.encode('2024-04-03T10:11:12+03:00'),
                    ]),
                  ),
                ]),
              ])
            : gps,
      );
      movie.setUint32(0, moov.length + metadata.length);
      source.setRange(at + 4, at + 8, ascii.encode('free'));
      return Uint8List.fromList([...source, ...moov, ...metadata]);
    }
    expect(size, greaterThan(0));
    at += size;
  }
  throw StateError('No fixture movie');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'direct metadata has no copy or SHA; recipe reopens and detects same-size edits',
    (tester) async {
      await tester.runAsync(
        () =>
            fixture(jpeg.orientedJpeg(6), 'jpg', (root, id, source, uri) async {
              final selected = (await media.invokeMapMethod<String, Object?>(
                'prepareMetadata',
                {'id': id, 'uri': uri},
              ))!;
              expect(selected['sha256'], isNull);
              expect(File('$root/media/$id/original').existsSync(), isFalse);
              expect(selected['width'], 40);
              expect(selected['height'], 64);
              final phases = (selected['timings'] as Map)['passes'] as Map;
              expect(phases.containsKey('copySha'), isFalse);
              expect(phases.containsKey('sha'), isFalse);
              expect(phases.containsKey('sampleWalks'), isFalse);
              final prepared = (await media.invokeMapMethod<String, Object?>(
                'prepareUse',
                {'id': id, 'copy': false},
              ))!;
              expect(prepared['sourceMode'], 'direct');
              expect(prepared['sha256'], Sha256.of(source.readAsBytesSync()));
              expect(File('$root/media/$id/original').existsSync(), isFalse);
              await media.invokeMethod<void>('closeSource', {'id': id});
              final reopened = (await media.invokeMapMethod<String, Object?>(
                'prepareUse',
                {'id': id, 'copy': false},
              ))!;
              expect(reopened['sha256'], prepared['sha256']);
              final stamp = source.lastModifiedSync();
              final changed = source.readAsBytesSync();
              changed[changed.length - 4] ^= 1;
              source.writeAsBytesSync(changed, flush: true);
              source.setLastModifiedSync(stamp);
              await expectLater(
                media.invokeMethod<Object?>('prepareUse', {
                  'id': id,
                  'copy': false,
                }),
                throwsA(
                  isA<PlatformException>().having(
                    (e) => e.code,
                    'code',
                    'source_changed',
                  ),
                ),
              );
            }),
      );
    },
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'committed working copy survives an interrupted journal update and changed URI',
    (tester) async {
      await tester.runAsync(
        () => fixture(jpeg.orientedJpeg(6), 'jpg', (
          root,
          id,
          source,
          uri,
        ) async {
          await media.invokeMethod<Object?>('prepareMetadata', {
            'id': id,
            'uri': uri,
          });
          final copied = (await media.invokeMapMethod<String, Object?>(
            'prepareUse',
            {'id': id, 'copy': true},
          ))!;
          expect(copied['sourceMode'], 'copy');
          source.writeAsBytesSync(jpeg.orientedJpeg(1), flush: true);
          final restored = (await media.invokeMapMethod<String, Object?>(
            'prepareMetadata',
            {'id': id, 'uri': uri},
          ))!;
          expect(restored['usesWorkingCopy'], isTrue);
          expect(restored['width'], 40);
          expect(restored['height'], 64);
          expect(restored['sha256'], isNull);
          final input = (await media.invokeMapMethod<String, Object?>(
            'prepareUse',
            {'id': id, 'copy': false},
          ))!;
          expect(input['sha256'], copied['sha256']);
          expect(input['sha256'], isNot(Sha256.of(source.readAsBytesSync())));
        }),
      );
    },
    skip: !Platform.isAndroid,
  );
  for (final keep in [false, true]) {
    testWidgets('JPEG actual EXIF capture date timezone GPS keep=$keep', (
      tester,
    ) async {
      await tester.runAsync(
        () => fixture(captureJpeg(), 'jpg', (root, id, source, uri) async {
          final meta = (await media.invokeMapMethod<String, Object?>(
            'prepareMetadata',
            {'id': id, 'uri': uri},
          ))!;
          expect(meta['hasDate'], isTrue);
          expect(meta['hasLocation'], isTrue);
          final input = (await media.invokeMapMethod<String, Object?>(
            'prepareUse',
            {'id': id, 'copy': false, 'preserveMetadata': keep},
          ))!;
          final attempt = jpeg.identifier();
          final output = (await media.invokeMapMethod<String, Object?>(
            'encode',
            {
              'id': id,
              'attempt': attempt,
              'sourceSha256': input['sha256'],
              'keepPhotoMetadata': keep,
              'compact': false,
            },
          ))!;
          expect(output['hasDate'], keep);
          expect(output['hasLocation'], keep);
          expect(output['captureMetadataVerified'], isTrue);
          expect(
            await jpeg.cornerColors(
              File('$root/media/$id/result-$attempt.jpg'),
            ),
            'BRYG',
          );
          if (review) {
            final folder = Directory('$root/queue-review')
              ..createSync(recursive: true);
            await source.copy('${folder.path}/photo-source.jpg');
            await File('$root/media/$id/result-$attempt.jpg')
                .copy('${folder.path}/photo-${keep ? 'keep' : 'strip'}.jpg');
          }
        }),
      );
    }, skip: !Platform.isAndroid);
  }
  const colors = [
    'RGBY',
    'GRYB',
    'YBGR',
    'BYRG',
    'RBGY',
    'BRYG',
    'YGBR',
    'GYRB',
  ];
  for (var orientation = 1; orientation <= 8; orientation++) {
    testWidgets(
      'in-app JPEG region orientation $orientation, bounded zoom and close',
      (tester) async {
        await tester.runAsync(
          () => fixture(jpeg.orientedJpeg(orientation), 'jpg', (
            root,
            id,
            source,
            uri,
          ) async {
            final result = (await viewer.invokeMapMethod<String, Object?>(
              'open',
              {
                'uri': uri,
                'mime': 'image/jpeg',
                'sha256': Sha256.of(source.readAsBytesSync()),
              },
            ))!;
            final session = result['session'];
            try {
              final bytes = (await viewer.invokeMethod<Uint8List>('photo', {
                'session': session,
                'zoom': 1.0,
                'x': .5,
                'y': .5,
              }))!;
              final preview = File('$root/media/fixture-$id/preview.jpg')
                ..writeAsBytesSync(bytes);
              expect(await jpeg.cornerColors(preview), colors[orientation - 1]);
              final detail = (await viewer.invokeMethod<Uint8List>('photo', {
                'session': session,
                'zoom': 4.0,
                'x': .25,
                'y': .25,
              }))!;
              expect(detail.length, lessThan(4 * 1024 * 1024));
            } finally {
              await viewer.invokeMethod<void>('close', {'session': session});
            }
          }),
        );
      },
      skip: !Platform.isAndroid,
    );
  }
  for (final entry in {
    'avc': consistentVideoBase64,
    'hevc': fixtureHevc8Hvc1,
  }.entries) {
    for (final keep in [false, true]) {
      for (final copy in [false, true]) {
        testWidgets(
          '${entry.key} date/GPS actual export keep=$keep copy=$copy and streaming preview',
          (tester) async {
            await tester.runAsync(
              () => fixture(
                captureFixture(
                  base64Decode(entry.value),
                  quickTimeItems: entry.key == 'hevc',
                ),
                'mp4',
                (root, id, source, uri) async {
                  final selected = (await media
                      .invokeMapMethod<String, Object?>('prepareMetadata', {
                        'id': id,
                        'uri': uri,
                      }))!;
                  final prepared = (await media
                      .invokeMapMethod<String, Object?>('prepareUse', {
                        'id': id,
                        'copy': copy,
                        'preserveMetadata': keep,
                      }))!;
                  final attempt = jpeg.identifier();
                  final watch = Stopwatch()..start();
                  final result = (await media.invokeMapMethod<String, Object?>(
                    'encode',
                    {
                      'id': id,
                      'attempt': attempt,
                      'sourceSha256': prepared['sha256'],
                      'compact': true,
                      'keepVideoMetadata': keep,
                    },
                  ))!;
                  expect(result['captureMetadataVerified'], isTrue);
                  expect(result['hasDate'], keep);
                  expect(result['hasLocation'], keep);
                  final output = File('$root/media/$id/result-$attempt.mp4');
                  expect(
                    latin1
                        .decode(output.readAsBytesSync())
                        .contains('+55.752200+037.615600+123.4/'),
                    keep,
                  );
                  final outputUri =
                      'content://com.example.smart_compressor.media/working_media/$id/result-$attempt.mp4';
                  final opened = (await viewer.invokeMapMethod<String, Object?>(
                    'open',
                    {
                      'uri': outputUri,
                      'mime': 'video/mp4',
                      'sha256': result['sha256'],
                    },
                  ))!;
                  try {
                    await viewer.invokeMethod<void>('control', {
                      'session': opened['session'],
                      'positionMs': 500,
                      'playing': false,
                      'audio': false,
                    });
                    Map<String, Object?>? state;
                    final ready = Stopwatch()..start();
                    do {
                      await Future<void>.delayed(
                        const Duration(milliseconds: 100),
                      );
                      state = await viewer.invokeMapMethod<String, Object?>(
                        'state',
                        {'session': opened['session']},
                      );
                    } while (ready.elapsedMilliseconds < 12000 &&
                        (state?['ptsUs'] == null || state?['ready'] != true));
                    expect(state?['error'], isNull);
                    expect(state?['ptsUs'], isNotNull);
                  } finally {
                    await viewer.invokeMethod<void>('close', {
                      'session': opened['session'],
                    });
                  }
                  if (review) {
                    final folder = Directory('$root/queue-review')
                      ..createSync(recursive: true);
                    await output.copy(
                      '${folder.path}/followup-${entry.key}-${copy ? 'copy' : 'direct'}-${keep ? 'keep' : 'strip'}.mp4',
                    );
                    await source.copy(
                      '${folder.path}/followup-${entry.key}-source.mp4',
                    );
                  }
                  debugPrint(
                    'SC_QUEUE_MEDIA ${jsonEncode({'case': '${entry.key}-$keep', 'metadata': selected['timings'], 'prepare': prepared['timings'], 'encodeMs': watch.elapsedMilliseconds, 'bytesIn': source.lengthSync(), 'bytesOut': output.lengthSync(), 'backend': result['codecBackend']})}',
                  );
                  expect(
                    Sha256.of(source.readAsBytesSync()),
                    prepared['sha256'],
                  );
                },
              ),
            );
          },
          skip:
              !Platform.isAndroid ||
              (const String.fromEnvironment('SC_QUEUE_VIDEO_KIND').isNotEmpty &&
                  const String.fromEnvironment('SC_QUEUE_VIDEO_KIND') !=
                      entry.key),
        );
      }
    }
  }
}
