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
import 'package:smart_compressor/sha256.dart';

import 'support/comparison_video_fixture.dart';
import 'support/jpeg_fixture.dart';

/// Real Android FileProvider, region decoder, ExoPlayer and textures. The host
/// runner must verify an owned AVD and explicitly target its emulator serial.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_COMPARE_ANDROID');
  const label = String.fromEnvironment(
    'SC_COMPARE_CASE',
    defaultValue: 'portrait',
  );
  const textScale = int.fromEnvironment('SC_COMPARE_TEXT', defaultValue: 1);
  final scale = textScale.toDouble();
  const media = MethodChannel('smartcompressor/media');
  const viewer = MethodChannel('smartcompressor/viewer');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  testWidgets('real Android comparison $label', (tester) async {
    final root = (await media.invokeMethod<String>('storageRoot'))!;
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    final fixtureName = 'fixture-comparison-$id';
    final fixture = await Directory('$root/media/$fixtureName')
        .create(recursive: true);
    final output = await Directory('$root/comparison-avd-review/$label')
        .create(recursive: true);
    final jpeg = base64Decode(jpegQuadrantsBase64);
    final movie = base64Decode(comparisonVideoBase64);
    for (final side in ['original', 'copy']) {
      await File('${fixture.path}/$side.jpg').writeAsBytes(jpeg);
      await File('${fixture.path}/$side.mp4').writeAsBytes(movie);
    }
    String uri(String name) =>
        'content://com.example.smart_compressor.media/working_media/$fixtureName/$name';
    String digest(List<int> bytes) => (Sha256()..add(bytes)).close();
    final boundary = GlobalKey();
    final calls = <Map<String, Object?>>[];
    final captures = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(viewer, (call) async {
      calls.add({'method': call.method, 'args': call.arguments});
      // Forward unchanged to the real plugin. No decoder/session mock.
      final reply = await messenger.delegate.send(
        viewer.name,
        codec.encodeMethodCall(call),
      );
      if (reply == null) throw MissingPluginException();
      return codec.decodeEnvelope(reply);
    });
    Future<void> frame() => tester.pump(const Duration(milliseconds: 100));
    dynamic state() => tester.state(find.byType(MediaViewerPage));
    Future<void> until(bool Function() condition, String reason) async {
      for (var n = 0; n < 100; n++) {
        await frame();
        if (condition()) return;
      }
      fail(reason);
    }

    Future<void> capture(String name) async {
      await frame();
      expect(tester.takeException(), isNull);
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${output.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
      final dynamic s = state();
      captures.add({
        'name': name,
        'zoom': s.zoom,
        'x': s.x,
        'y': s.y,
        'selected': s.selected,
        'position': s.position,
        'duration': s.duration,
        'playing': s.playing,
        'views': [
          for (final dynamic v in s.views as Iterable<dynamic>)
            {
              'ready': v.ready,
              'position': v.position,
              'pts': v.pts,
              'error': v.error,
            },
        ],
      });
    }

    Future<void> open({required bool video, bool missing = false}) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showMediaViewer(
                    context,
                    title: 'Сравнение',
                    sources: [
                      for (final entry in ['original', 'copy'].indexed)
                        ViewerSource(
                          uri: uri(
                            missing && entry.$1 == 0
                                ? 'missing.jpg'
                                : '${entry.$2}.${video ? 'mp4' : 'jpg'}',
                          ),
                          label: entry.$1 == 0 ? 'Оригинал' : 'Копия',
                          mime: video ? 'video/mp4' : 'image/jpeg',
                          sha256: digest(video ? movie : jpeg),
                          external: () => Future<void>.error(
                            StateError('fixture external unavailable'),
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
      await until(
        () => find.byType(MediaViewerPage).evaluate().isNotEmpty,
        'Viewer did not open',
      );
      await until(
        () => (state().views as Iterable<dynamic>).every(
          (dynamic v) =>
              v.error != null || (video ? v.ready as bool : v.image != null),
        ),
        'Native decoder did not settle',
      );
      final views = state().views as List<dynamic>;
      expect(views.last.error, isNull);
      if (missing) {
        expect(views.first.error, isNotNull);
      } else {
        expect(views.first.error, isNull);
      }
      expect(find.byKey(const Key('viewer-switch-version')), findsOneWidget);
    }

    Future<void> close() async {
      Navigator.of(tester.element(find.byType(MediaViewerPage))).pop();
      for (var n = 0; n < 5; n++) {
        await frame();
      }
      expect(find.byType(MediaViewerPage), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await frame();
    }

    try {
      await open(video: false);
      expect(find.byType(Slider), findsNothing);
      await capture('photo-original');
      await tester.tap(find.byTooltip('Приблизить'));
      await until(() => state().rendering == false, 'Photo ROI did not render');
      for (final side in ['up', 'right']) {
        final bar = find.byKey(ValueKey('pan-$side'));
        expect(tester.getSize(bar).shortestSide, greaterThanOrEqualTo(44));
        await tester.tap(bar);
        await frame();
      }
      final viewport = (state().zoom, state().x, state().y);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await frame();
      expect((state().zoom, state().x, state().y), viewport);
      expect(find.text('Копия'), findsOneWidget);
      await capture('photo-copy-zoom-pan');
      await close();

      await open(video: true);
      expect(state().duration, greaterThanOrEqualTo(5900));
      await capture('video-original');
      final regions = [
        for (final side in ['up', 'down', 'left', 'right'])
          tester.getRect(find.byKey(ValueKey('pan-$side'))),
      ];
      for (final rect in regions) {
        expect(rect.shortestSide, greaterThanOrEqualTo(44));
      }
      for (var a = 0; a < regions.length; a++) {
        for (var b = a + 1; b < regions.length; b++) {
          expect(regions[a].overlaps(regions[b]), isFalse);
        }
      }
      final slider = tester.getRect(find.byType(Slider));
      await tester.tapAt(
        Offset(slider.left + slider.width * .45, slider.center.dy),
      );
      await until(
        () => state().position > 1500 && state().position < 4000,
        'Shared seek did not settle',
      );
      final seeks = calls
          .where(
            (c) =>
                c['method'] == 'control' &&
                ((c['args'] as Map)['positionMs'] != null),
          )
          .map((c) => c['args'] as Map)
          .toList();
      expect(seeks.length, greaterThanOrEqualTo(2));
      expect(
        seeks[seeks.length - 1]['positionMs'],
        seeks[seeks.length - 2]['positionMs'],
      );
      await tester.tap(find.byTooltip('Приблизить'));
      await frame();
      final center = tester.getCenter(
        find.byKey(const Key('viewer-gestures-0')),
      );
      final finger1 = await tester.startGesture(
        center - const Offset(12, 0),
        pointer: 1,
      );
      final finger2 = await tester.startGesture(
        center + const Offset(12, 0),
        pointer: 2,
      );
      await frame();
      await finger1.moveTo(center - const Offset(30, 0));
      await finger2.moveTo(center + const Offset(30, 0));
      await frame();
      await finger1.up();
      await finger2.up();
      await frame();
      expect(state().zoom, greaterThan(1.5));
      await tester.dragFrom(center, const Offset(12, 0));
      await frame();
      final shared = (state().zoom, state().x, state().y);
      final before = state().position as int;
      await tester.tap(find.byTooltip('Воспроизвести'));
      await until(
        () => state().position > before + 600,
        'Real video did not advance',
      );
      final playingCalls = calls
          .where(
            (c) =>
                c['method'] == 'control' &&
                (c['args'] as Map)['playing'] == true,
          )
          .map((c) => c['args'] as Map)
          .toList();
      expect(
        playingCalls.take(2).where((c) => c['audio'] == true),
        hasLength(1),
      );
      final atSwitch = state().position as int;
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await frame();
      expect(state().playing, isTrue);
      expect((state().zoom, state().x, state().y), shared);
      expect((state().position as int) - atSwitch, inInclusiveRange(-100, 600));
      expect(find.text('Копия'), findsOneWidget);
      await capture('video-copy-playing');
      await tester.tap(find.byTooltip('Пауза'));
      await frame();
      expect(state().playing, isFalse);
      await capture('video-copy-paused');
      await close();

      await open(video: false, missing: true);
      expect(find.textContaining('Нет доступа'), findsOneWidget);
      await capture('missing-original');
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await frame();
      expect(find.byType(Image), findsOneWidget);
      await capture('available-copy');
      await close();
      expect(tester.takeException(), isNull);
      await File('${output.path}/result.json').writeAsString(
        jsonEncode({
          'status': 'passed',
          'case': label,
          'textScale': scale,
          'physicalSize': [
            tester.view.physicalSize.width,
            tester.view.physicalSize.height,
          ],
          'devicePixelRatio': tester.view.devicePixelRatio,
          'captures': captures,
          'nativeControls': [
            for (final c in calls.where((c) => c['method'] == 'control'))
              c['args'],
          ],
        }),
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (var n = 0; n < 3; n++) {
        await frame();
      }
      messenger.setMockMethodCallHandler(viewer, null);
      await fixture.delete(recursive: true);
    }
  }, skip: !enabled || !Platform.isAndroid);
}
