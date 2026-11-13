import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late int storageReads;

  setUp(() {
    root = Directory.systemTemp.createTempSync('sc-navigation-');
    storageReads = 0;
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'storageRoot') {
        storageReads++;
        return root.path;
      }
      return null;
    });
    final records = [
      for (final row in [
        ('a', 'checking', 'Проверяем.jpg'),
        ('b', 'queued', 'Первый.jpg'),
        ('c', 'queued', 'Второй.jpg'),
      ])
        jsonEncode({
          'id': row.$1 * 32,
          'phase': row.$2,
          'name': row.$3,
          'uri': 'content://fixture/${row.$1}',
          'mime': 'image/jpeg',
        }),
    ];
    File('${root.path}/jobs.jsonl')
        .writeAsStringSync('${records.join('\n')}\n');
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(progress, null);
    root.deleteSync(recursive: true);
  });

  testWidgets(
    'interrupted selection and queued batch keep recovery and ownership',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          home: const LocalWorkspace(),
        ),
      );
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (find.text('Сверить и продолжить').evaluate().isNotEmpty) break;
      }
      expect(find.text('Сверить и продолжить'), findsOneWidget);
      expect(find.text('Первый.jpg'), findsNothing);
      expect(storageReads, 1);
      for (final section in [1, 2, 3, 1]) {
        await tester.tap(
          find.byKey(ValueKey('workspace-destination-$section')),
        );
        await tester.pumpAndSettle();
        expect(storageReads, 1);
        expect(tester.takeException(), isNull);
      }
      expect(find.text('Файлов: 2  ·  Сохранено: 0'), findsOneWidget);
      expect(find.text('Сверить и продолжить'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pick-media')), findsOneWidget);
      expect(storageReads, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('checking can be cancelled from selection after confirmation', (
    tester,
  ) async {
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode({'id': 'c' * 32, 'phase': 'ready', 'name': 'Ранее выбранный.jpg', 'uri': 'content://fixture/previous', 'mime': 'image/jpeg', 'sourceBytes': 1000, 'sourceSha256': 'd' * 64})}\n',
    );
    final staging = Completer<Map<String, Object?>>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(media, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'catalogAccess':
          return {'images': 'denied', 'videos': 'denied'};
        case 'pick':
          return [
            for (final name in ['Первый.jpg', 'Второй.jpg'])
              {
                'uri': 'content://fixture/$name',
                'name': name,
                'mime': 'image/jpeg',
                'bytes': 1000,
              },
          ];
        case 'stage':
          return staging.future;
        case 'cancel':
          staging.completeError(
            PlatformException(code: 'cancelled', message: 'Отменено'),
          );
          return null;
        default:
          return null;
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: const LocalWorkspace(),
      ),
    );
    Future<void> pumpUntil(bool Function() ready) async {
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        if (ready()) return;
      }
      fail('Timed out waiting for fixture state');
    }

    await pumpUntil(
      () =>
          tester
              .widget<FilledButton>(find.byKey(const Key('pick-media')))
              .onPressed !=
          null,
    );
    await tester.tap(find.byKey(const Key('pick-media')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать через Android'));
    await pumpUntil(() => calls.any((call) => call.method == 'stage'));
    expect(find.byKey(const Key('pick-media')), findsOneWidget);
    final cancel = find.widgetWithText(OutlinedButton, 'Отменить очередь');
    expect(cancel, findsOneWidget);
    await tester.tap(cancel);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Продолжить работу'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.where((call) => call.method == 'cancel'), isEmpty);
    expect(staging.isCompleted, isFalse);
    await tester.tap(cancel);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, 'Отменить очередь'));
    await pumpUntil(() => staging.isCompleted);
    await pumpUntil(() => find.text('Отменить очередь').evaluate().isEmpty);
    // Wait for the durable cancellation and release to finish before disposal.
    await pumpUntil(() => calls.any((call) => call.method == 'release'));
    expect(calls.where((call) => call.method == 'cancel'), hasLength(1));
    expect(calls.where((call) => call.method == 'stage'), hasLength(1));
    expect(calls.where((call) => call.method == 'encode'), isEmpty);
    final priorRecords = File('${root.path}/jobs.jsonl')
        .readAsLinesSync()
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .expand(
          (row) => row['items'] is List
              ? (row['items'] as List).cast<Map<String, dynamic>>()
              : [row],
        )
        .where((row) => row['id'] == 'c' * 32);
    expect(priorRecords.last['phase'], 'ready');
    await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
    await tester.pump();
    await pumpUntil(() => find.text('Отменено').evaluate().length == 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
