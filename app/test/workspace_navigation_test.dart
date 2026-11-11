import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/workspace_navigation.dart';

void main() {
  for (final size in [const Size(320, 568), const Size(1280, 800)]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('all destinations remain reachable at $size / $scale', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        var selected = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: WorkspaceNavigation(
                  selectedIndex: selected,
                  onSelected: (index) => setState(() => selected = index),
                  labels: const ['Сжать', 'Задания', 'Компьютеры', 'Настройки'],
                  icons: const [
                    Icons.compress,
                    Icons.list,
                    Icons.computer,
                    Icons.settings,
                  ],
                  child: ListView(children: [Text('Раздел $selected')]),
                ),
              ),
            ),
          ),
        );
        for (final index in [1, 2, 3, 0, 0, 1]) {
          final destination = find.byKey(
            ValueKey('workspace-destination-$index'),
          );
          expect(destination.hitTestable(), findsOneWidget);
          await tester.tap(destination);
          await tester.pumpAndSettle();
          expect(find.text('Раздел $index'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  }
  testWidgets('zero size and short keyboard viewport remain safe', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.shrink(
            child: WorkspaceNavigation(
              selectedIndex: 0,
              onSelected: (_) {},
              labels: const ['Сжать', 'Задания'],
              icons: const [Icons.compress, Icons.list],
              child: const Text('content'),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceNavigation(
            selectedIndex: 0,
            onSelected: (index) => selected = index,
            labels: const ['Сжать', 'Задания'],
            icons: const [Icons.compress, Icons.list],
            child: ListView(children: const [Text('content')]),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Разделы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Задания'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });
}
