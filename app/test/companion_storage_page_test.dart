import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_storage_page.dart';

void main() {
  const platform = MethodChannel('smartcompressor/companion');
  for (final item in [
    (const Size(360, 800), 1.0),
    (const Size(360, 800), 2.0),
    (const Size(1280, 800), 2.0),
  ]) {
    testWidgets(
      'storage settings remain reachable at ${item.$1} / ${item.$2}',
      (tester) async {
        final root = Directory.systemTemp.createTempSync('sc-block2-widgets-');
        final owned = root.resolveSymbolicLinksSync();
        final storage = CompanionStorage(
          settingsDirectory: Directory('${root.path}/settings'),
          defaultRoot: '${root.path}/data',
          worker: '',
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          platform,
          (call) async => switch (call.method) {
            'getStartup' => {'enabled': false, 'conflict': false},
            'chooseStorageFolder' => null,
            _ => null,
          },
        );
        addTearDown(() async {
          messenger.setMockMethodCallHandler(platform, null);
          await storage.close();
          if (root.resolveSymbolicLinksSync() != owned) {
            throw StateError('Fixture path changed');
          }
          root.deleteSync(recursive: true);
        });
        await tester.runAsync(() async {
          await storage.initialize();
          await storage.useDefault();
        });
        tester.view.physicalSize = item.$1;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(item.$2)),
              child: child!,
            ),
            home: CompanionStoragePage(storage: storage),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Рабочая папка'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Сохранить настройки'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Сохранить настройки'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(storage.error, isNull);
        await tester.scrollUntilVisible(
          find.text('Очистить завершённые рабочие файлы'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
