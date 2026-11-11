import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/gallery_destination.dart';

import 'jpeg_stream_test.dart' as jpeg;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');

  testWidgets(
    'native gallery destination validates mounted storage and paths',
    (tester) async {
      final volumes = await channel.invokeListMethod<Object?>('galleryVolumes');
      expect(volumes, isNotEmpty);
      final primary = volumes!.cast<Map>().firstWhere(
        (row) => row['id'] == 'external_primary',
      );
      expect(primary['name'], isA<String>());
      for (final (mime, parent) in [
        ('image/jpeg', 'Pictures'),
        ('video/mp4', 'Movies'),
        ('image/jpeg', 'DCIM'),
        ('video/mp4', 'DCIM'),
      ]) {
        await channel.invokeMethod<void>('checkDestination', {
          'mime': mime,
          'destination': GalleryDestination(
            parent: parent,
            album: 'Тест назначения 2026',
          ).toJson(),
        });
      }
      for (final changes in [
        {'album': '../outside'},
        {'album': '.hidden'},
        {'volume': 'external'},
        {'parent': 'Movies'},
      ]) {
        await expectLater(
          channel.invokeMethod<void>('checkDestination', {
            'mime': 'image/jpeg',
            'destination': {...GalleryDestination.photos.toJson(), ...changes},
          }),
          throwsA(
            isA<PlatformException>().having(
              (failure) => failure.code,
              'code',
              'invalid_destination',
            ),
          ),
        );
      }
      await expectLater(
        channel.invokeMethod<void>('checkDestination', {
          'mime': 'image/jpeg',
          'destination': {
            ...GalleryDestination.photos.toJson(),
            'volume': 'missing-test-volume',
          },
        }),
        throwsA(
          isA<PlatformException>().having(
            (failure) => failure.code,
            'code',
            'destination_unavailable',
          ),
        ),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'custom gallery publication and pending cleanup use the same target',
    (tester) async {
      await tester.runAsync(() async {
        final root = (await channel.invokeMethod<String>('storageRoot'))!;
        final id = jpeg.identifier();
        final attempt = jpeg.identifier();
        final discardedAttempt = jpeg.identifier();
        final fixture = Directory('$root/media/fixture-$id')
          ..createSync(recursive: true);
        final source = File('${fixture.path}/input.jpg');
        final bytes = jpeg.orientedJpeg(1);
        source.writeAsBytesSync(bytes, flush: true);
        final target = GalleryDestination(
          parent: 'DCIM',
          album: 'SC_Назначение_$id',
        );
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
          final encoded = (await channel.invokeMapMethod<String, Object?>(
            'encode',
            {
              'id': id,
              'attempt': attempt,
              'sourceSha256': staged['sha256'],
              'compact': true,
              'keepPhotoMetadata': false,
            },
          ))!;
          final request = {
            'id': id,
            'attempt': attempt,
            'mime': 'image/jpeg',
            'displayName': 'NativeDestination.jpg',
            'destination': target.toJson(),
          };
          final uri = await channel.invokeMethod<String>('reservePublication', {
            ...request,
            'allowCreate': true,
          });
          expect(uri, isNotNull);
          final published = (await channel.invokeMapMethod<String, Object?>(
            'publish',
            {
              ...request,
              'publicationUri': uri,
              'resultSha256': encoded['sha256'],
              'verifyPrepared': {
                'sourceSha256': staged['sha256'],
                'countFrames': false,
                'keepPhotoMetadata': false,
              },
            },
          ))!;
          expect(published['location'], target.relative);
          expect(published['uri'], uri);
          expect(
            await channel.invokeMethod<bool>('matches', {
              'uri': uri,
              'sha256': encoded['sha256'],
            }),
            isTrue,
          );
          expect(
            await channel.invokeMethod<String>('reservePublication', {
              ...request,
              'allowCreate': false,
            }),
            uri,
          );
          debugPrint('SC_NATIVE_DEST_COPY $published');

          final firstOutput = File('$root/media/$id/result-$attempt.jpg');
          final secondOutput = File(
            '$root/media/$id/result-$discardedAttempt.jpg',
          );
          await firstOutput.copy(secondOutput.path);
          final second = {...request, 'attempt': discardedAttempt};
          final hidden = await channel.invokeMethod<String>(
            'reservePublication',
            {...second, 'allowCreate': true},
          );
          expect(hidden, isNot(uri));
          await channel.invokeMethod<void>('discardInvalidPublication', {
            ...second,
            'publicationUri': hidden,
          });
          expect(await secondOutput.exists(), isFalse);
          await expectLater(
            channel.invokeMethod<String>('reservePublication', {
              ...second,
              'allowCreate': false,
            }),
            throwsA(
              isA<PlatformException>().having(
                (failure) => failure.code,
                'code',
                'publication_conflict',
              ),
            ),
          );
          expect(
            await channel.invokeMethod<bool>('matches', {
              'uri': uri,
              'sha256': encoded['sha256'],
            }),
            isTrue,
          );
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
