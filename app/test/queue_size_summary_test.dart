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
  late String owned;

  setUp(() {
    root = Directory.systemTemp.createTempSync('sc-summary-');
    owned = root.resolveSymbolicLinksSync();
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      if (call.method == 'storageRoot') return root.path;
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(progress, null);
    if (root.resolveSymbolicLinksSync() != owned) {
      throw StateError('Fixture path changed');
    }
    root.deleteSync(recursive: true);
  });

  for (final scenario in [
    (sizes: [(913, 916)], expected: 'больше на 3 байт', unknown: false),
    (
      sizes: [(1000, 500), (1000, 1600)],
      expected: 'больше на 100 байт',
      unknown: false,
    ),
    (
      sizes: [(1000, 500), (1000, 1500)],
      expected: 'без изменения (0 байт)',
      unknown: false,
    ),
    (
      sizes: [(1000, 500), (null, 300)],
      expected: 'меньше на 500 байт',
      unknown: true,
    ),
    (sizes: [(null, null)], expected: 'нет данных', unknown: true),
    (
      sizes: [(5 * 1024 * 1024 * 1024, 1024)],
      expected: 'меньше на 5120.0 МиБ',
      unknown: false,
    ),
  ]) {
    testWidgets(
      'queue reports signed total and unknown sizes: ${scenario.expected}',
      (tester) async {
        final rows = [
          for (var i = 0; i < scenario.sizes.length; i++)
            {
              'id': i.toRadixString(16).padLeft(32, '0'),
              'attempt': 'a' * 32,
              'phase': 'saved',
              'mime': 'image/jpeg',
              'name': 'Фото $i.jpg',
              'uri': 'content://fixture/source/$i',
              'savedUri': 'content://fixture/result/$i',
              'sourceBytes': scenario.sizes[i].$1,
              'outputBytes': scenario.sizes[i].$2,
              'sourceSha256': 'b' * 64,
              'resultSha256': 'c' * 64,
            },
        ];
        File('${root.path}/jobs.jsonl').writeAsStringSync(
          rows.map((row) => '${jsonEncode(row)}\n').join(),
          flush: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            home: const LocalWorkspace(),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
        await tester.pump();
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find.textContaining('Разница размеров:').evaluate().isNotEmpty) {
            break;
          }
        }
        expect(
          find.text('Разница размеров: ${scenario.expected}.'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Без данных о размере:'),
          scenario.unknown ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }
}
