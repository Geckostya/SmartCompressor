import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/media_viewer.dart';

import '../integration_test/support/jpeg_fixture.dart';

void main() {
  const channel = MethodChannel('smartcompressor/viewer');
  final calls = <MethodCall>[];
  var missingOriginal = false;
  var allMissing = false;
  var ready = true;
  var framesDiffer = false;
  var aspectWide = false;
  var panoramic = false;
  Completer<void>? stateReply;
  final positions = <String, int>{};
  setUp(() {
    calls.clear();
    missingOriginal = false;
    allMissing = false;
    ready = true;
    framesDiffer = false;
    aspectWide = false;
    panoramic = false;
    stateReply = null;
    positions.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          final args = call.arguments as Map;
          switch (call.method) {
            case 'open':
              if (allMissing ||
                  missingOriginal &&
                      args['uri'] == 'content://fixture/source') {
                throw PlatformException(code: 'access');
              }
              return {
                'session': args['uri'],
                'width': 320,
                'height': panoramic
                    ? 16
                    : aspectWide
                    ? 180
                    : 240,
                if (args['mime'] == 'video/mp4') 'texture': 10,
              };
            case 'photo':
              return base64Decode(jpegQuadrantsBase64);
            case 'state':
              await stateReply?.future;
              return {
                'durationMs': ready ? 4000 : 0,
                'positionMs': positions[args['session']] ?? 500,
                'ptsUs':
                    framesDiffer && args['session'] == 'content://fixture/copy'
                    ? 650000
                    : 500000,
                'ready': ready,
                'width': 320,
                'height': panoramic
                    ? 16
                    : aspectWide
                    ? 180
                    : 240,
              };
            case 'control':
              if (args['positionMs'] case final int at) {
                positions[args['session'] as String] = at;
              }
              return null;
            case 'close':
              return null;
            default:
              fail('Unexpected viewer command ${call.method}');
          }
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  Widget page({
    bool video = false,
    double scale = 1,
    double bottomInset = 0,
    List<String>? externalCalls,
    bool externalFails = false,
  }) => MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        padding: EdgeInsets.only(bottom: bottomInset),
      ),
      child: MediaViewerPage(
        title: 'Сравнение',
        sources: [
          ViewerSource(
            uri: 'content://fixture/source',
            label: 'Оригинал',
            mime: video ? 'video/mp4' : 'image/jpeg',
            sha256: 'a' * 64,
            external: externalCalls == null
                ? null
                : () async {
                    externalCalls.add('source');
                    if (externalFails) throw StateError('fixture');
                  },
          ),
          ViewerSource(
            uri: 'content://fixture/copy',
            label: 'Копия',
            mime: video ? 'video/mp4' : 'image/jpeg',
            sha256: 'b' * 64,
            external: externalCalls == null
                ? null
                : () async {
                    externalCalls.add('copy');
                    if (externalFails) throw StateError('fixture');
                  },
          ),
        ],
      ),
    ),
  );
  Future<void> settlePhotos(WidgetTester tester) async {
    // Native ROI bytes are decoded before both panes commit the same viewport.
    // Let the real image codec complete outside the fake test clock.
    for (var pass = 0; pass < 30; pass++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('closing video before its first state reply stops polling', (
    tester,
  ) async {
    final reply = stateReply = Completer<void>();
    await tester.pumpWidget(page(video: true));
    await tester.pump();
    expect(calls.where((call) => call.method == 'state'), hasLength(1));

    await tester.pumpWidget(const SizedBox.shrink());
    reply.complete();
    await tester.pump();
    expect(calls.where((call) => call.method == 'close'), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'narrow photo switching retains linked zoom and releases both sessions',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page());
      await settlePhotos(tester);
      await tester.tap(find.byTooltip('Приблизить'));
      await tester.pump(const Duration(milliseconds: 100));
      await settlePhotos(tester);
      final photo = calls.where((call) => call.method == 'photo').toList();
      expect((photo[photo.length - 1].arguments as Map)['zoom'], 1.5);
      expect((photo[photo.length - 2].arguments as Map)['zoom'], 1.5);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pumpAndSettle();
      expect(find.text('1,5×'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(calls.where((call) => call.method == 'close'), hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'missing original retains usable saved copy and large text fits',
    (tester) async {
      missingOriginal = true;
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page(scale: 2));
      await settlePhotos(tester);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  testWidgets('video uses one audible source and shared seek and pause', (
    tester,
  ) async {
    await tester.pumpWidget(page(video: true));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pump();
    final controls = calls
        .where((call) => call.method == 'control')
        .map((call) => call.arguments as Map)
        .toList();
    expect(
      controls.take(2).where((args) => args['audio'] == true),
      hasLength(1),
    );
    expect(controls.take(2).every((args) => args['playing'] == true), isTrue);
    await tester.tap(find.byType(Slider));
    await tester.pump();
    final seeks = calls
        .where((call) => call.method == 'control')
        .map((call) => call.arguments as Map)
        .where((args) => args['positionMs'] != null)
        .toList();
    expect(seeks, hasLength(2));
    expect(seeks[0]['positionMs'], seeks[1]['positionMs']);
    expect(seeks.every((args) => args['playing'] == false), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
    'four perimeter arrows keep video centered at 320px and 200% text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(page(video: true, scale: 2));
      await tester.pump(const Duration(milliseconds: 500));
      for (final side in ['up', 'down', 'left', 'right']) {
        final arrow = find.byKey(ValueKey('pan-$side'));
        expect(arrow, findsOneWidget);
        expect(tester.getSize(arrow).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(arrow).height, greaterThanOrEqualTo(48));
        expect(tester.widget<InkWell>(arrow).onTap, isNull);
      }
      final video = tester.getRect(find.byType(Texture));
      expect(tester.getRect(find.byKey(const Key('pan-up'))).top, video.top);
      expect(
        tester.getRect(find.byKey(const Key('pan-down'))).bottom,
        video.bottom,
      );
      expect(
        tester.getRect(find.byKey(const Key('pan-left'))).left,
        video.left,
      );
      expect(
        tester.getRect(find.byKey(const Key('pan-right'))).right,
        video.right,
      );
      await tester.tap(find.byTooltip('Приблизить'));
      await tester.pump(const Duration(milliseconds: 150));
      for (final side in ['left', 'right', 'up', 'down']) {
        await tester.tap(find.byKey(ValueKey('pan-$side')));
        await tester.pump(const Duration(milliseconds: 100));
        final transform = tester.widget<Transform>(
          find
              .ancestor(
                of: find.byType(Texture),
                matching: find.byType(Transform),
              )
              .first,
        );
        final delta = transform.transform.getTranslation();
        if (side == 'left') expect(delta.x, greaterThan(0));
        if (side == 'up') expect(delta.y, greaterThan(0));
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  for (final variant in [
    (320.0, 568.0, 2.0),
    (360.0, 800.0, 1.0),
    (412.0, 892.0, 1.0),
  ]) {
    testWidgets('mobile dock safe area and edge hit regions $variant', (
      tester,
    ) async {
      aspectWide = true;
      tester.view.physicalSize = Size(variant.$1, variant.$2);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        page(video: true, scale: variant.$3, bottomInset: 34),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final canvas = tester.getRect(find.byKey(const Key('viewer-canvas-0')));
      final dock = tester.getRect(find.byKey(const Key('viewer-dock')));
      expect(dock.top, greaterThanOrEqualTo(canvas.bottom));
      // Dock paint reaches the gesture inset; interactive slots stay above it.
      expect(dock.bottom, variant.$2);
      expect(
        tester.getRect(find.byKey(const Key('viewer-switch-version'))).bottom,
        lessThanOrEqualTo(variant.$2 - 34),
      );
      expect(
        tester.getRect(find.byKey(const Key('viewer-external'))).bottom,
        lessThanOrEqualTo(variant.$2 - 34),
      );
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byIcon(Icons.arrow_upward), findsNothing);
      expect(find.byIcon(Icons.arrow_forward), findsNothing);
      expect(find.byIcon(Icons.expand_less), findsOneWidget);
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      final regions = [
        for (final side in ['up', 'down', 'left', 'right'])
          tester.getRect(find.byKey(ValueKey('pan-$side'))),
      ];
      for (final region in regions) {
        expect(region.width, greaterThanOrEqualTo(48));
        expect(region.height, greaterThanOrEqualTo(48));
        expect(region.contains(canvas.center), isFalse);
      }
      for (var a = 0; a < regions.length; a++) {
        for (var b = a + 1; b < regions.length; b++) {
          expect(regions[a].overlaps(regions[b]), isFalse);
        }
      }
      final transport = tester.getRect(
        find.byKey(const Key('viewer-transport')),
      );
      expect(transport.contains(tester.getCenter(find.byType(Slider))), isTrue);
      expect(
        transport.contains(tester.getCenter(find.byTooltip('Воспроизвести'))),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  testWidgets(
    'whole strips pan, pinch and center drag survive version switch while playing',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(video: true));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('Приблизить'));
      await tester.pump();
      final dynamic state = tester.state(find.byType(MediaViewerPage));
      final beforeX = state.x;
      final top = tester.getRect(find.byKey(const Key('pan-up')));
      await tester.tapAt(top.topLeft + const Offset(4, 4));
      await tester.pump();
      expect(state.x, beforeX);
      expect(state.y, lessThan(.5));
      await tester.tap(find.byTooltip('Сбросить'));
      await tester.pump();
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
      await tester.pump();
      await finger1.moveTo(center - const Offset(36, 0));
      await finger2.moveTo(center + const Offset(36, 0));
      await tester.pump();
      await finger1.up();
      await finger2.up();
      await tester.pump();
      expect(state.zoom, greaterThan(1));
      final panBefore = state.x;
      await tester.dragFrom(center, const Offset(18, 0));
      await tester.pump();
      expect(state.x, lessThan(panBefore));
      await tester.tap(find.byTooltip('Воспроизвести'));
      await tester.pump();
      final viewport = (state.zoom, state.x, state.y, state.position);
      final controls = calls.where((c) => c.method == 'control').length;
      for (var n = 0; n < 2; n++) {
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await tester.pump();
        expect((state.zoom, state.x, state.y, state.position), viewport);
        expect(state.playing, isTrue);
        expect(find.text(n == 0 ? 'Копия' : 'Оригинал'), findsOneWidget);
      }
      expect(calls.where((c) => c.method == 'control').length, controls);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'photo dock omits transport and external action uses current version explicitly',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final opened = <String>[];
      await tester.pumpWidget(page(externalCalls: opened));
      await settlePhotos(tester);
      expect(find.byType(Slider), findsNothing);
      expect(find.byTooltip('Воспроизвести'), findsNothing);
      expect(opened, isEmpty);
      await tester.tap(find.byKey(const Key('viewer-external')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('viewer-external')));
      await tester.pump();
      expect(opened, ['source', 'copy']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'unavailable decoder and unknown duration leave honest disabled video controls',
    (tester) async {
      ready = false;
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(video: true, scale: 2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.play_arrow),
            )
            .onPressed,
        isNull,
      );
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
      expect(find.text('0:00 / 0:00'), findsNothing);
      expect(find.byTooltip('0:00 / —'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      allMissing = true;
      await tester.pumpWidget(page(video: true, scale: 2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Нет доступа'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.add))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('viewer-external')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pump();
      expect(find.textContaining('Нет доступа'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'wide desktop keeps both linked panes and visible version labels',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page());
      await settlePhotos(tester);
      expect(find.byType(Image), findsNWidgets(2));
      expect(find.text('Оригинал'), findsOneWidget);
      expect(find.text('Копия'), findsOneWidget);
      expect(find.byKey(const Key('viewer-switch-version')), findsNothing);
      final left = tester.getRect(find.byKey(const Key('viewer-canvas-0')));
      final right = tester.getRect(find.byKey(const Key('viewer-canvas-1')));
      expect(left.center.dy, right.center.dy);
      expect(left.right, lessThanOrEqualTo(right.left));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'large text desync warning keeps the dock reachable without covering media',
    (tester) async {
      framesDiffer = true;
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(video: true, scale: 2));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Моменты кадров отличаются'), findsOneWidget);
      final dynamic state = tester.state(find.byType(MediaViewerPage));
      await tester.ensureVisible(
        find.byKey(const Key('viewer-switch-version')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pump();
      expect(state.selected, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets('switching either label keeps dock and media geometry stable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(page(video: true));
    await tester.pump(const Duration(milliseconds: 500));
    final original = tester.getRect(find.byKey(const Key('viewer-canvas-0')));
    final dock = tester.getRect(find.byKey(const Key('viewer-dock')));
    await tester.tap(find.byKey(const Key('viewer-switch-version')));
    await tester.pump();
    expect(tester.getRect(find.byKey(const Key('viewer-canvas-1'))), original);
    expect(tester.getRect(find.byKey(const Key('viewer-dock'))), dock);
    await tester.tap(find.byKey(const Key('viewer-switch-version')));
    await tester.pump();
    expect(tester.getRect(find.byKey(const Key('viewer-canvas-0'))), original);
    expect(tester.getRect(find.byKey(const Key('viewer-dock'))), dock);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('panoramic photo retains all four accessible perimeter actions', (
    tester,
  ) async {
    panoramic = true;
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(page(scale: 2));
    await settlePhotos(tester);
    for (final side in ['up', 'down', 'left', 'right']) {
      final arrow = find.byKey(ValueKey('pan-$side'));
      expect(tester.getSize(arrow), const Size(48, 48));
      expect(tester.widget<IconButton>(arrow).onPressed, isNull);
    }
    await tester.tap(find.byTooltip('Приблизить'));
    await settlePhotos(tester);
    await tester.tap(find.byKey(const Key('pan-left')));
    await settlePhotos(tester);
    final dynamic state = tester.state(find.byType(MediaViewerPage));
    expect(state.x, lessThan(.5));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
    'external video failure pauses both streams and keeps in-app recovery',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final opened = <String>[];
      await tester.pumpWidget(
        page(video: true, externalCalls: opened, externalFails: true),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byTooltip('Воспроизвести'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('viewer-external')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(opened, ['source']);
      final controls = calls
          .where((c) => c.method == 'control')
          .map((c) => c.arguments as Map)
          .toList();
      expect(
        controls.reversed.take(2).every((c) => c['playing'] == false),
        isTrue,
      );
      expect(find.text('Внешний просмотр недоступен'), findsOneWidget);
      expect(find.byType(MediaViewerPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pump();
      expect(find.text('Копия'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'missing visible original cannot start hidden copy audio; switching recovers',
    (tester) async {
      missingOriginal = true;
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(page(video: true));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.play_arrow),
            )
            .onPressed,
        isNull,
      );
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
      expect(calls.where((c) => c.method == 'control'), isEmpty);
      await tester.tap(find.byKey(const Key('viewer-switch-version')));
      await tester.pump();
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.play_arrow),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byTooltip('Воспроизвести'));
      await tester.pump();
      final controls = calls
          .where((c) => c.method == 'control')
          .map((c) => c.arguments as Map)
          .toList();
      expect(controls, hasLength(1));
      expect(controls.single['session'], 'content://fixture/copy');
      expect(controls.single['audio'], isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'short landscape keeps mobile switch and usable edge strips $scale',
      (tester) async {
        aspectWide = true;
        tester.view.physicalSize = const Size(800, 312);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(page(video: true, scale: scale));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(const Key('viewer-switch-version')), findsOneWidget);
        final canvas = tester.getRect(find.byKey(const Key('viewer-canvas-0')));
        expect(canvas.height, greaterThanOrEqualTo(120));
        final regions = [
          for (final side in ['up', 'down', 'left', 'right'])
            tester.getRect(find.byKey(ValueKey('pan-$side'))),
        ];
        for (final rect in regions) {
          expect(rect.shortestSide, greaterThanOrEqualTo(44));
          expect(rect.contains(canvas.center), isFalse);
        }
        for (var a = 0; a < regions.length; a++) {
          for (var b = a + 1; b < regions.length; b++) {
            expect(regions[a].overlaps(regions[b]), isFalse);
          }
        }
        await tester.tap(find.byTooltip('Приблизить'));
        await tester.pump();
        await tester.tap(find.byKey(const Key('pan-right')));
        await tester.pump();
        final dynamic state = tester.state(find.byType(MediaViewerPage));
        final viewport = (state.zoom, state.x, state.y);
        await tester.tap(find.byKey(const Key('viewer-switch-version')));
        await tester.pump();
        expect((state.zoom, state.x, state.y), viewport);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  }
}
