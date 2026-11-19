import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/sha256.dart';

import 'jpeg_stream_test.dart' show identifier;
import 'support/native_video.dart';
import 'video_color_test.dart' show withSource;

const media = MethodChannel('smartcompressor/media');
const review = bool.fromEnvironment('SC_CODEC_REVIEW');

Future<void> encodeHevc(
  List<int> bytes, {
  int frames = 30,
  int width = 320,
  int height = 180,
  String label = 'hvc1',
  String audioCodec = 'audio/mp4a-latm',
  String videoCodec = 'video/hevc',
}) => withSource(bytes, (id, root, staged) async {
  final source = staged['media'] as Map;
  expect(source['videoCodec'], videoCodec);
  expect(source['audioCodec'], audioCodec);
  expect(source['bitDepth'], 8);
  await media.invokeMethod<void>('checkLocalVideo', {'id': id});
  final attempt = identifier();
  final result = (await media.invokeMapMethod<String, Object?>('encode', {
    'id': id,
    'attempt': attempt,
    'sourceSha256': staged['sha256'],
    'compact': true,
    'keepPhotoMetadata': false,
  }))!;
  final output = result['media'] as Map;
  debugPrint(
    'HEVC_REVIEW ${jsonEncode({'case': label, 'source': source, 'output': output})}',
  );
  expect(output['videoCodec'], 'video/avc');
  expect(output['audioCodec'], 'audio/mp4a-latm');
  expect(output['frameCount'], frames);
  expect(output['width'], width);
  expect(output['height'], height);
  expect(output['audioChannels'], 2);
  expect(output['audioSampleRate'], 48000);
  expect(output['colorSpace'], 'bt709');
  expect(output['colorRange'], 'limited');
  expect(output['colorTransfer'], 'sdr');
  expect(output['colorTagsConflict'], isFalse);
  expect((result['sourceMedia'] as Map)['videoCodec'], videoCodec);
  if (review) {
    final folder = Directory(
      '/sdcard/Android/data/com.example.smart_compressor/files/sc-codec-results',
    )..createSync(recursive: true);
    await File('$root/media/$id/result-$attempt.mp4')
        .copy('${folder.path}/$label.mp4');
  }
  // withSource independently verifies the original hash and cleans only its IDs.
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('H.264 with MP3 input preserves sound as AAC', (tester) async {
    await tester.runAsync(
      () async => encodeHevc(
        await readNativeVideo('h264-mp3.mp4'),
        label: 'h264-mp3',
        audioCodec: 'audio/mpeg',
        videoCodec: 'video/avc',
      ),
    );
  }, skip: !Platform.isAndroid);
  testWidgets('HEVC with MP3 input preserves sound as AAC', (tester) async {
    await tester.runAsync(
      () async => encodeHevc(
        await readNativeVideo('hevc8-mp3.mp4'),
        label: 'mp3',
        audioCodec: 'audio/mpeg',
      ),
    );
  }, skip: !Platform.isAndroid);
  testWidgets('HEVC Main hvc1 input preserves frames color and AAC', (
    tester,
  ) async {
    await tester.runAsync(
      () async => encodeHevc(await readNativeVideo('hevc8-hvc1.mp4')),
    );
  }, skip: !Platform.isAndroid);

  for (final entry in [
    (name: '10-bit SDR', file: 'hevc10-sdr.mp4', message: '10-бит'),
    (name: 'subtitle track', file: 'hevc8-subtitles.mp4', message: 'дорож'),
    (name: 'unconfirmed color', file: 'hevc8-unspecified.mp4', message: 'цвет'),
  ]) {
    testWidgets('HEVC ${entry.name} is refused without silent loss', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final bytes = await readNativeVideo(entry.file);
        final root = (await media.invokeMethod<String>('storageRoot'))!;
        final id = identifier();
        final dir = Directory('$root/media/fixture-$id')
          ..createSync(recursive: true);
        final source = File('${dir.path}/input.mp4')
          ..writeAsBytesSync(bytes, flush: true);
        try {
          await expectLater(
            media.invokeMethod<Object?>('stage', {
              'id': id,
              'uri':
                  'content://com.example.smart_compressor.media/working_media/fixture-$id/input.mp4',
            }),
            throwsA(
              isA<PlatformException>()
                  .having((e) => e.code, 'code', 'unsupported_media')
                  .having((e) => e.message, 'reason', contains(entry.message))
                  .having(
                    (e) => (e.details as Map)['tracks'],
                    'track inventory',
                    isNotEmpty,
                  ),
            ),
          );
          expect(Sha256.of(source.readAsBytesSync()), Sha256.of(bytes));
        } finally {
          await media.invokeMethod<void>('release', {'id': id});
          source.deleteSync();
          dir.deleteSync();
        }
      });
    }, skip: !Platform.isAndroid);
  }

  testWidgets('HEVC HDR cannot start without color conversion confirmation', (
    tester,
  ) async {
    await tester.runAsync(
      () async => withSource(await readNativeVideo('hevc10-hdr.mp4'), (
        id,
        root,
        staged,
      ) async {
        expect((staged['media'] as Map)['colorConversion'], 'hdr-to-sdr');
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
      }),
    );
  }, skip: !Platform.isAndroid);

  for (final candidate in [
    (name: 'HEVC', file: 'hevc8-hvc1.mp4'),
    (name: 'MP3 audio', file: 'h264-mp3.mp4'),
  ]) {
    testWidgets(
      '${candidate.name} returned as output is rejected before publication',
      (tester) async {
        await tester.runAsync(
          () async => withSource(await readNativeVideo('hevc8-hvc1.mp4'), (
            id,
            root,
            staged,
          ) async {
            final bytes = await readNativeVideo(candidate.file);
            final request = <String, Object?>{
              'id': id,
              'attempt': identifier(),
              'sourceSha256': staged['sha256'],
              'bytes': bytes.length,
              'resultSha256': Sha256.of(bytes),
            };
            final paths = (await media.invokeMapMethod<String, Object?>(
              'remotePaths',
              request,
            ))!;
            File(paths['scratch'] as String)
                .writeAsBytesSync(bytes, flush: true);
            await expectLater(
              media.invokeMethod<Object?>('verifyReturn', request),
              throwsA(
                isA<PlatformException>().having(
                  (e) => e.code,
                  'code',
                  'unsupported_media',
                ),
              ),
            );
          }),
        );
      },
      skip: !Platform.isAndroid,
    );
  }

  for (final item in [
    (
      name: 'hevc8-hev1.mp4',
      label: 'hev1',
      frames: 30,
      width: 320,
      height: 180,
    ),
    (
      name: 'hevc8-rotate90.mp4',
      label: 'rotate90',
      frames: 30,
      width: 180,
      height: 320,
    ),
    (
      name: 'hevc8-1080p.mp4',
      label: '1080p',
      frames: 90,
      width: 1920,
      height: 1080,
    ),
  ]) {
    testWidgets('HEVC review ${item.label}', (tester) async {
      await tester.runAsync(() async {
        final bytes = await File(
          '/sdcard/Android/data/com.example.smart_compressor/files/sccodecs/${item.name}',
        ).readAsBytes();
        await encodeHevc(
          bytes,
          frames: item.frames,
          width: item.width,
          height: item.height,
          label: item.label,
        );
      });
    }, skip: !Platform.isAndroid || !review);
  }
}
