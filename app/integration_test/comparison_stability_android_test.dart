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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_STABLE_COMPARE');
  const label = String.fromEnvironment(
    'SC_STABLE_LABEL',
    defaultValue: '360-landscape',
  );
  const asset = String.fromEnvironment(
    'SC_STABLE_ASSET',
    defaultValue: 'landscape-long',
  );
  const scale = int.fromEnvironment('SC_STABLE_SCALE', defaultValue: 1);
  const outputFolder = String.fromEnvironment(
    'SC_COMPARE_OUTPUT_FOLDER',
    defaultValue: 'comparison-v9-qa',
  );
  const fixtureFolder = String.fromEnvironment(
    'SC_COMPARE_FIXTURE_FOLDER',
    defaultValue: 'comparison-v9-fixtures',
  );
  const hostCapture = bool.fromEnvironment('SC_REFERENCE_HOST_CAPTURE');
  const media = MethodChannel('smartcompressor/media');
  const viewer = MethodChannel('smartcompressor/viewer');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  testWidgets('real Android fixed comparison $label', (tester) async {
    final root = (await media.invokeMethod<String>('storageRoot'))!;
    final name =
        'fixture-stable-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
    final own = await Directory('$root/media/$name').create(recursive: true);
    final out = await Directory('$root/$outputFolder/$label')
        .create(recursive: true);
    final fixture = File('$root/$fixtureFolder/$asset.mp4');
    for (final name in ['host-ready', 'host-ack']) {
      final marker = File('${out.path}/$name');
      if (await marker.exists()) await marker.delete();
    }
    expect(
      await fixture.exists(),
      isTrue,
      reason: 'Only preloaded owned synthetic fixture is allowed',
    );
    final hash = Sha256();
    await for (final bytes in fixture.openRead()) {
      hash.add(bytes);
    }
    final digest = hash.close();
    for (final side in ['original', 'copy']) {
      await fixture.copy('${own.path}/$side.mp4');
    }
    final boundary = GlobalKey();
    final controls = <Map<Object?, Object?>>[];
    final nativeStates = <Object?>[];
    messenger.setMockMethodCallHandler(viewer, (call) async {
      if (call.method == 'control') {
        controls.add(Map<Object?, Object?>.from(call.arguments as Map));
      }
      final reply = await messenger.delegate.send(
        viewer.name,
        codec.encodeMethodCall(call),
      );
      if (reply == null) throw MissingPluginException();
      final value = codec.decodeEnvelope(reply);
      if (call.method == 'state') {
        nativeStates.add({
          'session': (call.arguments as Map)['session'],
          'value': value,
        });
      }
      return value;
    });
    dynamic state() => tester.state(find.byType(MediaViewerPage));
    Future<void> frame() => tester.pump(const Duration(milliseconds: 100));
    Future<void> until(bool Function() test, String reason) async {
      for (var n = 0; n < 120; n++) {
        // The decoder's clock is wall time, independent of tester.pump's clock.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await frame();
        if (test()) return;
      }
      await File('${out.path}/failure.json').writeAsString(
        jsonEncode({
          'reason': reason,
          'position': state().position,
          'playing': state().playing,
          'controls': controls,
          'native': nativeStates.reversed.take(12).toList(),
        }),
      );
      fail('$reason; position=${state().position}; playing=${state().playing}');
    }

    Map<String, List<double>> geometry() {
      final selected = state().selected as int;
      List<double> rect(Finder find) {
        final r = tester.getRect(find);
        return [r.left, r.top, r.width, r.height];
      }

      return {
        'dock': rect(find.byKey(const Key('viewer-dock'))),
        'play': rect(find.byKey(const Key('viewer-play'))),
        'seek': rect(find.byKey(const Key('viewer-seek'))),
        'switch': rect(find.byKey(const Key('viewer-switch-version'))),
        'external': rect(find.byKey(const Key('viewer-external'))),
        'stage': rect(find.byKey(const Key('viewer-stage'))),
        'viewport': rect(find.byKey(ValueKey('viewer-canvas-$selected'))),
      };
    }

    final snapshots = <Map<String, Object?>>[];
    late Map<String, List<double>> initial;
    Future<void> check(String step, {bool image = false}) async {
      await frame();
      final rects = geometry();
      expect(
        rects,
        initial,
        reason: '$step must preserve EXACT slot and stage rectangles',
      );
      expect(tester.takeException(), isNull);
      final dynamic s = state();
      snapshots.add({
        'step': step,
        'rects': rects,
        'zoom': s.zoom,
        'x': s.x,
        'y': s.y,
        'selected': s.selected,
        'position': s.position,
        'playing': s.playing,
        'pts': [for (final dynamic v in s.views as Iterable<dynamic>) v.pts],
      });
      if (image) {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final png = await render.toImage(pixelRatio: 1);
        final bytes = await png.toByteData(format: ui.ImageByteFormat.png);
        await File('${out.path}/$step.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        png.dispose();
      }
    }

    Future<void> pinch(double target) async {
      await tester.tap(find.byTooltip('Сбросить'));
      await frame();
      final center = tester.getCenter(
        find.byKey(const Key('viewer-gestures-0')),
      );
      final a = await tester.startGesture(
        center - const Offset(10, 0),
        pointer: 1,
      );
      final b = await tester.startGesture(
        center + const Offset(10, 0),
        pointer: 2,
      );
      await frame();
      await a.moveTo(center - Offset(10 * target, 0));
      await b.moveTo(center + Offset(10 * target, 0));
      await frame();
      await a.up();
      await b.up();
      await frame();
      expect(state().zoom, closeTo(target, .001));
    }

    try {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale.toDouble())),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showMediaViewer(
                    context,
                    title: 'Сравнение',
                    sources: [
                      ViewerSource(
                        uri:
                            'content://com.example.smart_compressor.media/working_media/$name/original.mp4',
                        label: 'Оригинал',
                        mime: 'video/mp4',
                        sha256: digest,
                      ),
                      ViewerSource(
                        uri:
                            'content://com.example.smart_compressor.media/working_media/$name/copy.mp4',
                        label: 'Копия',
                        mime: 'video/mp4',
                        sha256: digest,
                        external: () async {},
                      ),
                    ],
                  ),
                  child: const Text('Fixture'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Fixture'));
      await until(
        () => find.byType(MediaViewerPage).evaluate().isNotEmpty,
        'Viewer did not open',
      );
      await until(
        () => (state().views as Iterable<dynamic>).every(
          (dynamic v) => v.ready || v.error != null,
        ),
        'Native decoder timeout',
      );
      expect(
        (state().views as Iterable<dynamic>).every(
          (dynamic v) => v.ready && v.error == null,
        ),
        isTrue,
      );
      if (asset == 'landscape-long') expect(state().duration, 1282000);
      initial = geometry();
      await check('initial-1.0', image: true);
      if (hostCapture) {
        await pinch(1.4);
        tester.widget<Slider>(find.byType(Slider)).onChanged!(24000);
        await until(
          () => (state().views as Iterable<dynamic>).every(
            (dynamic v) =>
                v.ready &&
                v.pts != null &&
                ((v.pts as int) - 24000000).abs() < 50000,
          ),
          'Reference moment did not decode',
        );
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await check('reference-copy-1.4', image: true);
        await File('${out.path}/host-ready').writeAsString('ready');
        final watch = Stopwatch()..start();
        while (!await File('${out.path}/host-ack').exists() &&
            watch.elapsed < const Duration(minutes: 5)) {
          await frame();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(
          await File('${out.path}/host-ack').exists(),
          isTrue,
          reason: 'Host visual review acknowledgement missing',
        );
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await tester.tap(find.byTooltip('Сбросить'));
        await frame();
      }
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('viewer-external')))
            .onPressed,
        isNull,
      );
      for (final target in [3.4, 9.9, 10.0]) {
        if (target > (state().maxZoom as double)) continue;
        await pinch(target);
        await check('pinch-$target', image: target == 3.4 || target == 10.0);
      }
      for (final tip in ['Уменьшить', 'Сбросить', 'Приблизить']) {
        await tester.tap(find.byTooltip(tip));
        await frame();
        await check('button-$tip');
      }
      await pinch(3.4);
      for (final side in ['up', 'right', 'down', 'left']) {
        final area = find.byKey(ValueKey('pan-$side'));
        expect(tester.getSize(area).shortestSide, greaterThanOrEqualTo(44));
        await tester.tap(area);
        await frame();
        await check('pan-$side');
      }
      final view = (state().zoom, state().x, state().y);
      for (var n = 0; n < 2; n++) {
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await frame();
        expect((state().zoom, state().x, state().y), view);
        await check('toggle-$n', image: true);
      }
      for (final now
          in asset == 'landscape-long'
              ? [599000, 600000, 1281000]
              : [1000, 3000]) {
        tester.widget<Slider>(find.byType(Slider)).onChanged!(now.toDouble());
        await until(
          () => ((state().position as int) - now).abs() < 250,
          'Native exact seek did not settle',
        );
        await check('time-$now', image: now == 600000);
      }
      tester.widget<Slider>(find.byType(Slider)).onChanged!(2000);
      await until(
        () => ((state().position as int) - 2000).abs() < 250,
        'Start seek',
      );
      final before = state().position as int;
      await until(
        () =>
            tester
                .widget<IconButton>(find.byKey(const Key('viewer-play')))
                .onPressed !=
            null,
        'Both native decoders must be ready after seek before tapping Play',
      );
      await tester.tap(find.byKey(const Key('viewer-play')));
      await until(
        () => state().position > before + 600,
        'Video time did not advance',
      );
      await check('playing', image: true);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await frame();
      expect(state().playing, isTrue);
      await check('playing-copy', image: true);
      await tester.tap(find.byTooltip('Пауза'));
      await frame();
      await check('paused');
      final plays = controls
          .where((v) => v['playing'] == true)
          .take(2)
          .toList();
      expect(plays.where((v) => v['audio'] == true), hasLength(1));
      await File('${out.path}/geometry.json').writeAsString(
        jsonEncode({
          'status': 'passed',
          'case': label,
          'asset': asset,
          'duration': state().duration,
          'physicalSize': [
            tester.view.physicalSize.width,
            tester.view.physicalSize.height,
          ],
          'textScale': scale,
          'snapshots': snapshots,
          'nativeControls': controls,
        }),
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (var n = 0; n < 4; n++) {
        await frame();
      }
      messenger.setMockMethodCallHandler(viewer, null);
      await own.delete(recursive: true);
    }
  }, skip: !enabled || !Platform.isAndroid);
}
