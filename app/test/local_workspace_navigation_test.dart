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
      expect(find.text('Сжать фото и видео'), findsOneWidget);
      expect(storageReads, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
