import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/history_dialogs.dart';
import 'package:smart_compressor/main.dart';

void main() {
  testWidgets('desktop sections preserve storage without enabling reception', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('sc-workspace-');
    final storage = CompanionStorage(
      settingsDirectory: Directory('${root.path}/settings'),
      defaultRoot: '${root.path}/data',
      worker: '',
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(storage.close);
      storage.dispose();
      root.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await storage.initialize();
      await storage.useDefault();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: CompanionEntry(storage: storage),
      ),
    );
    expect(find.text('Спутник SmartCompressor'), findsOneWidget);
    final server = storage.server;
    for (final index in [1, 2, 3, 0, 3]) {
      await tester.tap(find.byKey(ValueKey('workspace-destination-$index')));
      await tester.pump();
      expect(storage.server, same(server));
      expect(storage.server!.online, isFalse);
      expect(tester.takeException(), isNull);
    }
    expect(find.text('Хранилище и работа ПК'), findsOneWidget);
  });

  testWidgets('blocked desktop cards explain phone recovery at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final root = Directory.systemTemp.createTempSync('sc-recovery-hints-');
    final data = Directory('${root.path}/data')..createSync();
    File('${data.path}/journal.jsonl').writeAsStringSync(
      '${[
        for (final entry in [('a', 'storage_wait'), ('b', 'failed')]) jsonEncode({
            'job': {'id': entry.$1 * 32, 'state': entry.$2, 'error': 'no_space', 'mime': 'image/jpeg', 'bytes': 5},
          }),
      ].join('\n')}\n',
    );
    final storage = CompanionStorage(
      settingsDirectory: Directory('${root.path}/settings'),
      defaultRoot: data.path,
      worker: '',
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(storage.close);
      storage.dispose();
      root.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await storage.initialize();
      await storage.useDefault();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: CompanionEntry(storage: storage),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
    await tester.pumpAndSettle();
    final resume = find.textContaining('и нажмите «Сверить и продолжить»');
    await tester.scrollUntilVisible(
      resume,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(resume, findsOneWidget);
    final retry = find.textContaining(
      'это запустит новую попытку с исходником',
    );
    await tester.scrollUntilVisible(
      retry,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(retry, findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(storage.server!.online, isFalse);
  });

  testWidgets('large text and the keyboard keep invitation actions reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showCompanionInvitation(context),
              child: const Text('Компьютер'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Компьютер'));
    await tester.pumpAndSettle();

    final field = find.byKey(const Key('computer-invitation'));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    expect(field.hitTestable(), findsOneWidget);
    await tester.enterText(field, 'example');
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Назад').hitTestable(), findsOneWidget);
    expect(find.text('Подключить').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Назад'));
    await tester.pumpAndSettle();
    expect(find.text('Подключить компьютер'), findsNothing);
  });

  testWidgets('read-only history skips the clear button during traversal', (
    tester,
  ) async {
    Future<HistoryAction?>? decision;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  decision = showHistoryTools(context, 2, allowClear: false),
              child: const Text('История'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('История'));
    await tester.pumpAndSettle();
    expect(find.text('Очистить историю'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await decision, HistoryAction.report);
  });

  testWidgets('companion exit defaults to keeping the receiver open', (
    tester,
  ) async {
    Future<bool?>? decision;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => decision = confirmCompanionExit(context),
              child: const Text('Запрос выхода'),
            ),
          ),
        ),
      ),
    );

    Future<void> open() async {
      await tester.tap(find.text('Запрос выхода'));
      await tester.pumpAndSettle();
      expect(find.text('Закрыть спутник?'), findsOneWidget);
    }

    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(await decision, isFalse);

    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(await decision, isNull);

    await open();
    await tester.tap(find.text('Закрыть спутник'));
    await tester.pumpAndSettle();
    expect(await decision, isTrue);
  });
}
