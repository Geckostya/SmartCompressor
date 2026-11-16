import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_viewer.dart';

import 'support/jpeg_fixture.dart';
import 'support/thumbnail_video_fixture.dart';

/// Native Windows rendering. Only owned synthetic fixtures and temporary files;
/// mobile-sized Windows rendering is not Android/physical-device acceptance.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_COMPARE_REVIEW');
  const outputPath = String.fromEnvironment(
    'SC_COMPARE_OUTPUT',
    defaultValue: 'build/verification/comparison-layout-windows',
  );
  const channel = MethodChannel('smartcompressor/viewer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final variant in [
    (360.0, 800.0, 1.0),
    (320.0, 568.0, 2.0),
    (412.0, 892.0, 1.0),
    (1280.0, 800.0, 1.0),
    (1280.0, 800.0, 2.0),
  ]) {
    testWidgets('comparison native windows $variant', (tester) async {
      tester.view.physicalSize = Size(variant.$1, variant.$2);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = await Directory.systemTemp.createTemp(
        'sc-comparison-layout-',
      );
      final output = await Directory(outputPath).create(recursive: true);
      final videoFile = File('${root.path}/synthetic-quadrants.mp4');
      await videoFile.writeAsBytes(base64Decode(thumbnailVideoFixtures[0]!));
      var missing = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        if (call.method == 'open') {
          if (missing && args['uri'] == 'content://fixture/original') {
            throw PlatformException(code: 'fixture_access_denied');
          }
          return {'session': args['uri'], 'width': 64, 'height': 40};
        }
        if (call.method == 'photo') return base64Decode(jpegQuadrantsBase64);
        return null;
      });
      final boundary = GlobalKey();
      final captures = <Map<String, Object?>>[];
      final suffix = '${variant.$1.toInt()}-${variant.$3.toInt()}x';
      Future<void> frame() => tester.pump(const Duration(milliseconds: 100));
      Future<void> capture(String name) async {
        await frame();
        expect(tester.takeException(), isNull);
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('${output.path}/$suffix-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
        final dynamic state = tester.state(find.byType(MediaViewerPage));
        final bars = <String, Object?>{};
        for (final side in ['up', 'down', 'left', 'right']) {
          if (find.byKey(ValueKey('pan-$side')).evaluate().isEmpty) {
            bars[side] = null;
            continue;
          }
          final rect = tester.getRect(find.byKey(ValueKey('pan-$side')));
          bars[side] = [rect.left, rect.top, rect.width, rect.height];
        }
        captures.add({
          'name': name,
          'zoom': state.zoom,
          'x': state.x,
          'y': state.y,
          'selected': state.selected,
          'playing': state.playing,
          'bars': bars,
        });
      }

      Future<void> open({required bool video}) async {
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: SmartCompressorApp.theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(variant.$3),
                  padding: const EdgeInsets.only(top: 24, bottom: 34),
                ),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showMediaViewer(
                      context,
                      title: 'Сравнение',
                      sources: [
                        for (final label in ['Оригинал', 'Копия'])
                          ViewerSource(
                            uri: video
                                ? videoFile.uri.toString()
                                : 'content://fixture/${label == 'Оригинал' ? 'original' : 'copy'}',
                            label: label,
                            mime: video ? 'video/mp4' : 'image/jpeg',
                            external: () async => throw StateError(
                              'fixture external unavailable',
                            ),
                          ),
                      ],
                    ),
                    child: const Text('Открыть fixture'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Открыть fixture'));
        for (var n = 0; n < 60; n++) {
          await frame();
          if (find.byType(MediaViewerPage).evaluate().isEmpty) continue;
          final dynamic state = tester.state(find.byType(MediaViewerPage));
          final views = state.views as Iterable<dynamic>;
          if (views.every(
            (dynamic view) =>
                view.error != null ||
                (video ? view.ready as bool : view.image != null),
          )) {
            break;
          }
        }
        final dynamic state = tester.state(find.byType(MediaViewerPage));
        if (!missing) {
          expect(
            (state.views as Iterable<dynamic>).every(
              (dynamic view) =>
                  view.error == null &&
                  (video ? view.ready as bool : view.image != null),
            ),
            isTrue,
            reason: 'Actual native decoder must be ready; no mock success for video.',
          );
        }
      }

      try {
        await open(video: false);
        await capture('photo-original');
        await tester.tap(find.byTooltip('Приблизить'));
        for (var n = 0; n < 5; n++) {
          await frame();
        }
        if (find
            .byKey(const Key('viewer-switch-version'))
            .evaluate()
            .isNotEmpty) {
          await tester.ensureVisible(
            find.byKey(const Key('viewer-switch-version')),
          );
          await tester.tap(find.byKey(const Key('viewer-switch-version')));
          await frame();
        }
        await capture('photo-copy-zoom');
        await tester.pumpWidget(const SizedBox());
        await frame();
        missing = true;
        await open(video: false);
        await capture('missing-original');
        await tester.pumpWidget(const SizedBox());
        await frame();
        missing = false;
        await open(video: true);
        if (variant.$3 == 1 && variant.$1 >= 360 && variant.$1 < 700) {
          // The widget engine's Ahem font intentionally has wider glyphs.
          // Verify the two-row reference geometry on the real native font.
          expect(
            tester.getCenter(find.byTooltip('Сбросить')).dy,
            tester.getCenter(find.byKey(const Key('viewer-switch-version'))).dy,
          );
        }
        await capture('video-paused');
        await tester.tap(find.byTooltip('Приблизить'));
        await frame();
        for (final side in ['up', 'right', 'down', 'left']) {
          await tester.tap(find.byKey(ValueKey('pan-$side')));
          await frame();
        }
        await tester.tap(find.byTooltip('Воспроизвести'));
        await frame();
        if (find
            .byKey(const Key('viewer-switch-version'))
            .evaluate()
            .isNotEmpty) {
          await tester.ensureVisible(
            find.byKey(const Key('viewer-switch-version')),
          );
          await tester.tap(find.byKey(const Key('viewer-switch-version')));
          await frame();
        }
        final dynamic state = tester.state(find.byType(MediaViewerPage));
        expect(state.zoom, 1.5);
        await capture('video-copy-playing');
        Navigator.of(tester.element(find.byType(MediaViewerPage))).pop();
        for (var n = 0; n < 5; n++) {
          await frame();
        }
        expect(find.byType(MediaViewerPage), findsNothing);
        await File('${output.path}/$suffix-results.json')
            .writeAsString(jsonEncode(captures));
      } finally {
        await tester.pumpWidget(const SizedBox());
        await frame();
        messenger.setMockMethodCallHandler(channel, null);
        // Only this test's own temporary directory. Players are disposed first.
        await root.delete(recursive: true);
      }
    }, skip: !enabled || !Platform.isWindows);
  }
}
