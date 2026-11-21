import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_report_dialogs.dart';
import 'package:smart_compressor/sha256.dart';

import 'jpeg_stream_test.dart' show identifier;
import 'support/color_video_fixture.dart';

const media = MethodChannel('smartcompressor/media');

Future<void> withSource(
  List<int> bytes,
  Future<void> Function(String id, String root, Map<String, Object?> staged)
  body,
) async {
  final root = (await media.invokeMethod<String>('storageRoot'))!;
  final id = identifier();
  final dir = Directory('$root/media/fixture-$id')..createSync(recursive: true);
  final source = File('${dir.path}/input.mp4')
    ..writeAsBytesSync(bytes, flush: true);
  try {
    final staged = (await media.invokeMapMethod<String, Object?>('stage', {
      'id': id,
      'uri': Uri(
        scheme: 'content',
        host: 'com.example.smart_compressor.media',
        path: '/working_media/fixture-$id/input.mp4',
      ).toString(),
    }))!;
    await body(id, root, staged);
    expect(Sha256.of(source.readAsBytesSync()), Sha256.of(bytes));
  } finally {
    await media.invokeMethod<void>('release', {'id': id});
    source.deleteSync();
    dir.deleteSync();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'local encode uses platform color when MP4 and AVC tags conflict',
    (tester) async {
      await tester.runAsync(
        () => withSource(base64Decode(conflictingVideoBase64), (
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
          debugPrint('COLOR_SOFTWARE_FALLBACK ${result['softwareFallback']}');
          final output = result['media'] as Map;
          expect(output['colorTagsConflict'], isFalse);
          expect(output['colorSpace'], 'bt709');
          expect(output['colorRange'], 'limited');
          expect((result['sourceMedia'] as Map)['colorTagsConflict'], isTrue);
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'returned MP4 with conflicting range tags is rejected before publication',
    (tester) async {
      await tester.runAsync(
        () => withSource(base64Decode(consistentVideoBase64), (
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
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'native review warns about contradictory color before confirmation',
    (tester) async {
      final boundary = GlobalKey();
      final item = LocalItem({
        'id': 'a' * 32,
        'phase': 'ready',
        'name': 'Video.mp4',
        'uri': 'content://fixture/video',
        'mime': 'video/mp4',
        'width': 1080,
        'height': 1920,
        'sourceBytes': 41052193,
        'sourceMedia': {
          'schema': 1,
          'mime': 'video/mp4',
          'width': 1080,
          'height': 1920,
          'encodedWidth': 1920,
          'encodedHeight': 1080,
          'hasAudio': true,
          'hasDate': false,
          'hasLocation': false,
          'colorSpace': 'bt709',
          'colorRange': 'limited',
          'colorTransfer': 'sdr',
          'colorTagsConflict': true,
        },
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          builder: (context, child) => RepaintBoundary(
            key: boundary,
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCompressionReview(
                  context,
                  items: [item],
                  preferences: const AppPreferences(),
                  onComputer: false,
                ),
                child: const Text('Review'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      final warning = find.textContaining(
        'У MP4 и видеопотока разные параметры цвета.',
      );
      expect(warning, findsOneWidget);
      await tester.ensureVisible(warning);
      await tester.pumpAndSettle();
      expect(find.text('Начать').hitTestable(), findsOneWidget);
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          '${Directory.systemTemp.path}/sc-color-review-${identifier()}.png',
        );
        file.writeAsBytesSync(data!.buffer.asUint8List(), flush: true);
        debugPrint('COLOR_REVIEW_SCREENSHOT ${file.path}');
      } finally {
        image.dispose();
      }
      await tester.tap(find.text('Назад'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
