import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/main.dart';

void main() {
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'failed publication action is reachable at Android viewport $scale',
      (tester) async {
        final root = Directory.systemTemp.createTempSync(
          'sc-publication-action-',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        tester.view.physicalSize = const Size(411.43, 731.43);
        tester.view.devicePixelRatio = 1;
        final previousWarningPolicy =
            WidgetController.hitTestWarningShouldBeFatal;
        WidgetController.hitTestWarningShouldBeFatal = true;
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          messenger.setMockMethodCallHandler(media, null);
          messenger.setMockMethodCallHandler(progress, null);
          tester.view.reset();
          WidgetController.hitTestWarningShouldBeFatal = previousWarningPolicy;
          root.deleteSync(recursive: true);
        });
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'storageRoot') return root.path;
          if (call.method == 'galleryVolumes') {
            return [
              {'id': 'external_primary', 'name': 'Устройство'},
            ];
          }
          return null;
        });
        final id = 'a' * 32;
        File('${root.path}/jobs.jsonl').writeAsStringSync(
          '${jsonEncode({
            'id': id,
            'attempt': 'b' * 32,
            'uri': 'content://fixture/original',
            'name': 'Прерванное сохранение.jpg',
            'mime': 'image/jpeg',
            'phase': 'failed',
            'failedAt': 'publishing',
            'error': 'Запись была прервана',
            'errorCode': 'publish_failed',
            'sourceSha256': 'c' * 64,
            'sourceBytes': 8000000,
            'resultSha256': 'd' * 64,
            'outputBytes': 3000000,
            'publicationValidation': 2,
            'publicationUri': 'content://fixture/hidden',
            'publicationManaged': true,
            'destination': {'kind': 'gallery', 'volume': 'external_primary', 'parent': 'Pictures', 'album': 'SmartCompressor'},
          })}\n',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                padding: const EdgeInsets.only(top: 24, bottom: 24),
              ),
              child: child!,
            ),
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
        await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const Key('jobs-failed')),
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(find.byKey(const Key('jobs-failed')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('jobs-failed')));
        await tester.pumpAndSettle();
        final action = find.byKey(ValueKey('change-destination-$id'));
        for (
          var i = 0;
          i < 30 && action.hitTestable().evaluate().isEmpty;
          i++
        ) {
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -150),
          );
          await tester.pumpAndSettle();
        }
        expect(action.hitTestable(), findsOneWidget);
        await tester.tap(action.hitTestable());
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('destination-album')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
