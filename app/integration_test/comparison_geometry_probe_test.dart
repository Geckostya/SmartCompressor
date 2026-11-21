import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_viewer.dart';

/// Native-font geometry only; mock sources intentionally isolate layout from
/// decoding. Real Android decoder/actions are covered by comparison_android_test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_GEOMETRY_REVIEW');
  const stable = bool.fromEnvironment('SC_GEOMETRY_REQUIRE_STABLE');
  const output = String.fromEnvironment('SC_GEOMETRY_OUTPUT');
  const channel = MethodChannel('smartcompressor/viewer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final variant in [
    (360.0, 800.0, 1.0),
    (412.0, 892.0, 1.0),
    (320.0, 568.0, 2.0),
  ]) {
    testWidgets('native font fixed dock geometry $variant', (tester) async {
      tester.view.physicalSize = Size(variant.$1, variant.$2);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var position = 0, duration = 1282000;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        return switch (call.method) {
          'open' => {
            'session': args['uri'],
            'texture': 10,
            'width': 1920,
            'height': 1080,
          },
          'state' => {
            'positionMs': position,
            'durationMs': duration,
            'ready': true,
            'ptsUs': position * 1000,
            'width': 1920,
            'height': 1080,
          },
          _ => null,
        };
      });
      final snapshots = <Map<String, Object?>>[];
      Map<String, List<double>> geometry() {
        final selected =
            (tester.state(find.byType(MediaViewerPage)) as dynamic).selected
                as int;
        List<double> rect(Finder find) {
          final r = tester.getRect(find);
          return [r.left, r.top, r.width, r.height];
        }

        return {
          'dock': rect(find.byKey(const Key('viewer-dock'))),
          'play': rect(find.byTooltip('Воспроизвести')),
          'seek': rect(find.byType(Slider)),
          'switch': rect(find.byKey(const Key('viewer-switch-version'))),
          'external': rect(find.byKey(const Key('viewer-external'))),
          'viewport': rect(find.byKey(ValueKey('viewer-canvas-$selected'))),
          if (find.byKey(const Key('viewer-stage')).evaluate().isNotEmpty)
            'stage': rect(find.byKey(const Key('viewer-stage'))),
        };
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(variant.$3)),
            child: MediaViewerPage(
              title: 'Сравнение',
              sources: [
                const ViewerSource(
                  uri: 'content://fixture/original',
                  label: 'Оригинал',
                  mime: 'video/mp4',
                ),
                ViewerSource(
                  uri: 'content://fixture/copy',
                  label: 'Копия',
                  mime: 'video/mp4',
                  external: () async {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final initial = geometry();
      snapshots.add({'step': 'initial-1.0', 'rects': initial});
      final dynamic state = tester.state(find.byType(MediaViewerPage));
      for (final zoom in [3.4, 9.9, 10.0, 1.0]) {
        state.setState(() {
          state.zoom = zoom;
          state.x = .5;
          state.y = .5;
        });
        await tester.pump(const Duration(milliseconds: 250));
        final rects = geometry();
        snapshots.add({'step': 'zoom-$zoom', 'rects': rects});
        if (stable) {
          expect(
            rects,
            initial,
            reason: 'Zoom must not move any dock/stage slot',
          );
        }
      }
      for (final now in [599000, 600000, 1281000]) {
        position = now;
        await tester.pump(const Duration(milliseconds: 250));
        final rects = geometry();
        snapshots.add({'step': 'time-$now', 'rects': rects});
        if (stable) {
          expect(rects, initial, reason: 'Time digits must not move controls');
        }
      }
      for (var n = 0; n < 2; n++) {
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await tester.pump(const Duration(milliseconds: 250));
        final rects = geometry();
        snapshots.add({'step': 'toggle-$n', 'rects': rects});
        if (stable) {
          expect(
            rects,
            initial,
            reason: 'Label and external availability must not move controls',
          );
        }
      }
      duration = 4000;
      position = 1000;
      await tester.pump(const Duration(milliseconds: 250));
      final short = geometry();
      snapshots.add({'step': 'short-duration', 'rects': short});
      if (stable) {
        expect(short, initial, reason: 'Duration must not move slots');
      }
      expect(tester.takeException(), isNull);
      final dir = await Directory(output).create(recursive: true);
      await File(
        '${dir.path}/${variant.$1.toInt()}-${variant.$3.toInt()}x.json',
      ).writeAsString(jsonEncode(snapshots));
      debugPrint(
        'SC_GEOMETRY ${jsonEncode({'variant': variant.toString(), 'snapshots': snapshots})}',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      messenger.setMockMethodCallHandler(channel, null);
    }, skip: !enabled || !Platform.isWindows);
  }
}
