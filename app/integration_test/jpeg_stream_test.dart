import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/jpeg_fixture.dart';

const channel = MethodChannel('smartcompressor/media');

Uint8List orientedJpeg(int orientation) {
  final jpeg = base64Decode(jpegQuadrantsBase64);
  // IFD0 contains Orientation and a pointer to the Exif IFD.
  // DateTimeOriginal belongs to that Exif IFD; IFD0 DateTime is an edit date.
  final exif = [
    0x45,
    0x78,
    0x69,
    0x66,
    0,
    0,
    0x49,
    0x49,
    0x2a,
    0,
    8,
    0,
    0,
    0,
    2,
    0,
    0x12,
    1,
    3,
    0,
    1,
    0,
    0,
    0,
    orientation,
    0,
    0,
    0,
    0x69,
    0x87,
    4,
    0,
    1,
    0,
    0,
    0,
    38,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
    3,
    0x90,
    2,
    0,
    20,
    0,
    0,
    0,
    56,
    0,
    0,
    0,
    0,
    0,
    0,
    0,
    ...ascii.encode('2026:11:07 08:09:10'),
    0,
  ];
  final length = exif.length + 2;
  return Uint8List.fromList([
    0xff,
    0xd8,
    0xff,
    0xe1,
    length >> 8,
    length & 0xff,
    ...exif,
    ...jpeg.skip(2),
  ]);
}

String identifier() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Future<String> cornerColors(File file) async {
  final codec = await ui.instantiateImageCodec(await file.readAsBytes());
  final frame = await codec.getNextFrame();
  try {
    final image = frame.image;
    final rgba = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    const reference = [
      [220, 40, 40],
      [40, 190, 50],
      [40, 65, 220],
      [220, 190, 35],
    ];
    final labels = <String>[];
    for (final point in [
      [4, 4],
      [image.width - 5, 4],
      [4, image.height - 5],
      [image.width - 5, image.height - 5],
    ]) {
      final offset = (point[1] * image.width + point[0]) * 4;
      final distances = [
        for (final color in reference)
          List.generate(
            3,
            (index) => pow(rgba.getUint8(offset + index) - color[index], 2),
          ).reduce((a, b) => a + b),
      ];
      labels.add('RGBY'[distances.indexOf(distances.reduce(min))]);
    }
    return labels.join();
  } finally {
    frame.image.dispose();
    codec.dispose();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const expected = [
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
    for (final (compact, keepMetadata) in const [
      (false, false),
      (false, true),
      (true, false),
      (true, true),
    ]) {
      testWidgets(
        'native JPEG orientation $orientation, compact=$compact, metadata=$keepMetadata',
        (tester) async {
          await tester.runAsync(() async {
            final root = (await channel.invokeMethod<String>('storageRoot'))!;
            final id = identifier();
            final attempt = identifier();
            final fixture = Directory('$root/media/fixture-$id')
              ..createSync(recursive: true);
            final source = File('${fixture.path}/input.jpg');
            final bytes = orientedJpeg(orientation);
            source.writeAsBytesSync(bytes, flush: true);
            try {
              final uri = Uri(
                scheme: 'content',
                host: 'com.example.smart_compressor.media',
                path: '/working_media/fixture-$id/input.jpg',
              );
              final staged = (await channel.invokeMapMethod<String, Object?>(
                'stage',
                {'id': id, 'uri': uri.toString()},
              ))!;
              expect(staged['sha256'], Sha256.of(bytes));
              expect(staged['hasDate'], isTrue);
              final sourceFacts = staged['media'] as Map;
              expect(sourceFacts['exifOrientation'], orientation);
              expect(sourceFacts['hasDate'], isTrue);
              expect(sourceFacts['encodedWidth'], 64);
              expect(sourceFacts['encodedHeight'], 40);
              final result = (await channel.invokeMapMethod<String, Object?>(
                'encode',
                {
                  'id': id,
                  'attempt': attempt,
                  'sourceSha256': staged['sha256'],
                  'compact': compact,
                  'keepPhotoMetadata': keepMetadata,
                },
              ))!;
              expect(result['width'], orientation >= 5 ? 40 : 64);
              expect(result['height'], orientation >= 5 ? 64 : 40);
              expect(result['mime'], 'image/jpeg');
              final outputFacts = result['media'] as Map;
              expect(outputFacts['exifOrientation'], 1);
              expect(outputFacts['width'], orientation >= 5 ? 40 : 64);
              expect(outputFacts['hasDate'], keepMetadata);
              expect(
                (result['sourceMedia'] as Map)['exifOrientation'],
                orientation,
              );
              expect(result['hasDate'], keepMetadata);
              expect(result['hasLocation'], isFalse);
              final output = File('$root/media/$id/result-$attempt.jpg');
              expect(output.lengthSync(), result['bytes']);
              expect(Sha256.of(await output.readAsBytes()), result['sha256']);
              expect(await cornerColors(output), expected[orientation - 1]);
              expect(Sha256.of(source.readAsBytesSync()), Sha256.of(bytes));
            } finally {
              await channel.invokeMethod<void>('release', {'id': id});
              source.deleteSync();
              fixture.deleteSync();
            }
          });
        },
        skip: !Platform.isAndroid,
      );
    }
  }

  testWidgets(
    'JPEG marker crossing a buffer boundary retains trailing-data checks',
    (tester) async {
      await tester.runAsync(() async {
        final root = (await channel.invokeMethod<String>('storageRoot'))!;
        final jpeg = orientedJpeg(1);
        final padding = 65535 - (jpeg.length - 2);
        expect(padding, inInclusiveRange(4, 65537));
        final segmentLength = padding - 2;
        final valid = Uint8List.fromList([
          ...jpeg.take(2),
          0xff,
          0xe2,
          segmentLength >> 8,
          segmentLength & 255,
          ...List.filled(padding - 4, 0),
          ...jpeg.skip(2),
        ]);
        expect(valid[65535], 0xff);
        expect(valid[65536], 0xd9);
        for (final trailing in [false, true]) {
          final id = identifier();
          final folder = Directory('$root/media/fixture-$id')
            ..createSync(recursive: true);
          final input = File('${folder.path}/input.jpg')
            ..writeAsBytesSync([...valid, if (trailing) 0]);
          try {
            final operation = channel.invokeMapMethod<String, Object?>('stage', {
              'id': id,
              'uri':
                  'content://com.example.smart_compressor.media/working_media/fixture-$id/input.jpg',
            });
            if (trailing) {
              await expectLater(
                operation,
                throwsA(
                  isA<PlatformException>().having(
                    (e) => e.code,
                    'code',
                    'unsupported_media',
                  ),
                ),
              );
            } else {
              final staged = (await operation)!;
              expect(staged['sha256'], Sha256.of(valid));
              expect(staged['width'], 64);
            }
            expect(input.readAsBytesSync(), [...valid, if (trailing) 0]);
          } finally {
            await channel.invokeMethod<void>('release', {'id': id});
            input.deleteSync();
            folder.deleteSync();
          }
        }
      });
    },
    skip: !Platform.isAndroid,
  );

  testWidgets('native JPEG output failure preserves the input for retry', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = (await channel.invokeMethod<String>('storageRoot'))!;
      final id = identifier();
      final attempt = identifier();
      final fixture = Directory('$root/media/fixture-$id')
        ..createSync(recursive: true);
      final source = File('${fixture.path}/input.jpg');
      final bytes = orientedJpeg(1);
      source.writeAsBytesSync(bytes, flush: true);
      final workspace = Directory('$root/media/$id');
      final output = File('${workspace.path}/result-$attempt.jpg');
      Future<void> permissions(String mode) async {
        final reply = await Process.run('/system/bin/chmod', [
          mode,
          workspace.path,
        ]);
        expect(reply.exitCode, 0, reason: reply.stderr.toString());
      }

      try {
        final staged = (await channel.invokeMapMethod<String, Object?>(
          'stage',
          {
            'id': id,
            'uri': Uri(
              scheme: 'content',
              host: 'com.example.smart_compressor.media',
              path: '/working_media/fixture-$id/input.jpg',
            ).toString(),
          },
        ))!;
        final request = {
          'id': id,
          'attempt': attempt,
          'sourceSha256': staged['sha256'],
          'compact': false,
          'keepPhotoMetadata': false,
        };
        await permissions('500');
        await expectLater(
          channel.invokeMapMethod<String, Object?>('encode', request),
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'io',
            ),
          ),
        );
        expect(output.existsSync(), isFalse);
        expect(
          Sha256.of(File('${workspace.path}/original').readAsBytesSync()),
          Sha256.of(bytes),
        );
        expect(Sha256.of(source.readAsBytesSync()), Sha256.of(bytes));
        await permissions('700');
        final recovered = (await channel.invokeMapMethod<String, Object?>(
          'encode',
          request,
        ))!;
        expect(output.lengthSync(), recovered['bytes']);
        expect(Sha256.of(output.readAsBytesSync()), recovered['sha256']);
        expect(await cornerColors(output), 'RGBY');
      } finally {
        if (workspace.existsSync()) await permissions('700');
        await channel.invokeMethod<void>('release', {'id': id});
        source.deleteSync();
        fixture.deleteSync();
      }
    });
  }, skip: !Platform.isAndroid);
}
