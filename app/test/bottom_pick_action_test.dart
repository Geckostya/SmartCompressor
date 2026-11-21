import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const events = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  var picks = 0;
  setUp(() {
    root = Directory.systemTemp.createTempSync('sc-bottom-pick-');
    picks = 0;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'catalogAccess':
          return {'images': 'denied', 'videos': 'denied'};
        case 'pick':
          picks++;
          return null;
        default:
          return null;
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(events, null);
    root.deleteSync(recursive: true);
  });
  Future<void> ready(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (tester
              .widget<FilledButton>(find.byKey(const Key('pick-media')))
              .onPressed !=
          null) {
        return;
      }
    }
    fail('Picker did not become ready');
  }

  for (final longList in [false, true]) {
    testWidgets(
      'Android pinned pick stays above navigation and exposes last row long=$longList',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        if (longList) {
          File('${root.path}/jobs.jsonl').writeAsStringSync(
            '${[
              for (var i = 0; i < 12; i++) jsonEncode({'id': i.toRadixString(16).padLeft(32, 'a'), 'phase': 'queued', 'queueOrder': i, 'name': 'Queued $i.jpg', 'uri': 'content://fixture/$i', 'mime': 'image/jpeg'}),
              for (var i = 0; i < 12; i++) jsonEncode({'id': i.toRadixString(16).padLeft(32, 'b'), 'phase': 'saved', 'completedOrder': i, 'name': 'Saved $i.jpg', 'uri': 'content://fixture/s$i', 'mime': 'image/jpeg'}),
              jsonEncode({'id': 'c' * 32, 'phase': 'failed', 'failedAt': 'encoding', 'name': 'Failed.jpg'}),
              jsonEncode({'id': 'd' * 32, 'phase': 'skipped', 'name': 'Excluded.jpg'}),
            ].join('\n')}\n',
          );
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme.copyWith(
              platform: TargetPlatform.android,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                padding: const EdgeInsets.only(bottom: 24),
              ),
              child: child!,
            ),
            home: const LocalWorkspace(),
          ),
        );
        await ready(tester);
        final pick = find.byKey(const Key('pick-media'));
        expect(pick, findsOneWidget);
        expect(find.byKey(const Key('pick-media-footer')), findsOneWidget);
        final initial = tester.getRect(pick);
        expect(initial.height, greaterThanOrEqualTo(48));
        final navigation = tester.getRect(
          find.byKey(const Key('workspace-destination-1')),
        );
        expect(initial.bottom, lessThanOrEqualTo(navigation.top));
        if (longList) {
          await tester.tap(find.byKey(const Key('workspace-destination-1')));
          await tester.pumpAndSettle();
          expect(find.text('Failed.jpg'), findsNothing);
          expect(find.text('Excluded.jpg'), findsNothing);
          final last = find.text('Queued 11.jpg');
          await tester.scrollUntilVisible(
            last,
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(last);
          await tester.pumpAndSettle();
          expect(last.hitTestable(), findsOneWidget);
          expect(tester.getRect(last).bottom, lessThan(initial.top));
          expect(tester.getRect(pick), initial);
          await tester.scrollUntilVisible(
            find.byKey(const Key('jobs-saved')),
            -500,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.byKey(const Key('jobs-saved')));
          await tester.pumpAndSettle();
          final saved = find.text('Saved 0.jpg');
          await tester.scrollUntilVisible(
            saved,
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.ensureVisible(saved);
          await tester.pumpAndSettle();
          expect(tester.getRect(saved).bottom, lessThan(initial.top));
          expect(tester.getRect(pick), initial);
        }
        await tester.tap(pick);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Выбрать через Android'));
        await tester.pumpAndSettle();
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(picks, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
}
