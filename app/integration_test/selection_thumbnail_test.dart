import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/sha256.dart';

import 'jpeg_stream_test.dart' as jpeg;
import 'support/thumbnail_video_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');
  const orientations = [
    'RGBY',
    'GRYB',
    'YBGR',
    'BYRG',
    'RBGY',
    'BRYG',
    'YGBR',
    'GYRB',
  ];

  Future<void> fixture(
    String extension,
    List<int> bytes,
    Future<void> Function(
      String root,
      String id,
      File source,
      Map<String, Object?> staged,
    )
    check,
  ) async {
    final root = (await channel.invokeMethod<String>('storageRoot'))!;
    final id = jpeg.identifier();
    final dir = Directory('$root/media/fixture-$id')
      ..createSync(recursive: true);
    final source = File('${dir.path}/input.$extension')
      ..writeAsBytesSync(bytes, flush: true);
    try {
      final staged = (await channel.invokeMapMethod<String, Object?>('stage', {
        'id': id,
        'uri': Uri(
          scheme: 'content',
          host: 'com.example.smart_compressor.media',
          path: '/working_media/fixture-$id/input.$extension',
        ).toString(),
      }))!;
      expect(staged['sha256'], Sha256.of(bytes));
      await check(root, id, source, staged);
      expect(Sha256.of(await source.readAsBytes()), Sha256.of(bytes));
    } finally {
      await channel.invokeMethod<void>('release', {'id': id});
      source.deleteSync();
      dir.deleteSync();
    }
  }

  Future<Uint8List?> read(String id, String digest) =>
      channel.invokeMethod<Uint8List>('selectionThumbnail', {
        'id': id,
        'sourceSha256': digest,
      });

  for (var orientation = 1; orientation <= 8; orientation++) {
    testWidgets(
      'JPEG selection thumbnail orientation $orientation strips metadata',
      (tester) async {
        await tester.runAsync(
          () => fixture('jpg', jpeg.orientedJpeg(orientation), (
            root,
            id,
            source,
            staged,
          ) async {
            final bytes = (await read(id, staged['sha256'] as String))!;
            expect(bytes.length, lessThanOrEqualTo(96 * 1024));
            expect(await read(id, staged['sha256'] as String), bytes);
            expect(await read(id, '0' * 64), isNull);
            final thumb = File('$root/media/$id/selection-thumb.jpg');
            expect(
              await jpeg.cornerColors(thumb),
              orientations[orientation - 1],
            );
            final verifier = jpeg.identifier();
            try {
              final details = (await channel.invokeMapMethod<String, Object?>(
                'stage',
                {
                  'id': verifier,
                  'uri': Uri(
                    scheme: 'content',
                    host: 'com.example.smart_compressor.media',
                    path: '/working_media/$id/selection-thumb.jpg',
                  ).toString(),
                },
              ))!;
              expect(details['width'], orientation >= 5 ? 40 : 64);
              expect(details['height'], orientation >= 5 ? 64 : 40);
              expect(details['hasDate'], isFalse);
              expect(details['hasLocation'], isFalse);
            } finally {
              await channel.invokeMethod<void>('release', {'id': verifier});
            }
          }),
        );
      },
      skip: !Platform.isAndroid,
    );
  }

  for (final entry in thumbnailVideoFixtures.entries) {
    testWidgets('MP4 selection thumbnail rotation tag ${entry.key}', (
      tester,
    ) async {
      await tester.runAsync(
        () => fixture('mp4', base64Decode(entry.value), (
          root,
          id,
          source,
          staged,
        ) async {
          final bytes = (await read(id, staged['sha256'] as String))!;
          expect(bytes.length, lessThanOrEqualTo(96 * 1024));
          final media = staged['media'] as Map;
          final rotation = media['rotation'] as int;
          const corners = {0: 'RGBY', 90: 'BRYG', 180: 'YBGR', 270: 'GYRB'};
          expect(
            await jpeg.cornerColors(
              File('$root/media/$id/selection-thumb.jpg'),
            ),
            corners[rotation],
          );
          expect(media['width'], rotation % 180 == 0 ? 64 : 40);
          expect(media['height'], rotation % 180 == 0 ? 40 : 64);
        }),
      );
    }, skip: !Platform.isAndroid);
  }

  testWidgets(
    'bounded cache read and failed refresh preserve source for retry',
    (tester) async {
      await tester.runAsync(
        () => fixture('jpg', jpeg.orientedJpeg(6), (
          root,
          id,
          source,
          staged,
        ) async {
          final hash = staged['sha256'] as String;
          final dir = Directory('$root/media/$id');
          final thumb = File('${dir.path}/selection-thumb.jpg');
          final marker = File('${dir.path}/selection-thumb.identity');
          final original = File('${dir.path}/original');
          Future<void> mode(String value) async {
            final p = await Process.run('/system/bin/chmod', [value, dir.path]);
            expect(p.exitCode, 0, reason: p.stderr.toString());
          }

          try {
            await thumb.writeAsBytes(
              List.filled(96 * 1024 + 1, 0),
              flush: true,
            );
            expect(await read(id, hash), isNull);
            thumb.deleteSync();
            marker.deleteSync();
            await mode('500');
            expect(
              await channel.invokeMethod<Uint8List>(
                'refreshSelectionThumbnail',
                {'id': id, 'sourceSha256': hash},
              ),
              isNull,
            );
            expect(Sha256.of(await original.readAsBytes()), hash);
            await mode('700');
            final fixed = (await channel.invokeMethod<Uint8List>(
              'refreshSelectionThumbnail',
              {'id': id, 'sourceSha256': hash},
            ))!;
            expect(fixed.length, lessThanOrEqualTo(96 * 1024));
            expect(await jpeg.cornerColors(thumb), 'BRYG');
            expect(Sha256.of(await original.readAsBytes()), hash);
          } finally {
            await mode('700');
          }
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'cached image is only a snapshot, refresh requires the staged input',
    (tester) async {
      await tester.runAsync(
        () => fixture('jpg', jpeg.orientedJpeg(1), (
          root,
          id,
          source,
          staged,
        ) async {
          final hash = staged['sha256'] as String;
          final prior = (await read(id, hash))!;
          File('$root/media/$id/original').deleteSync();
          expect(await read(id, hash), prior);
          expect(
            await channel.invokeMethod<Uint8List>('refreshSelectionThumbnail', {
              'id': id,
              'sourceSha256': hash,
            }),
            isNull,
          );
          await channel.invokeMethod<void>('release', {'id': id});
          expect(await read(id, hash), isNull);
          expect(Directory('$root/media/$id').existsSync(), isFalse);
        }),
      );
    },
    skip: !Platform.isAndroid,
  );
}
