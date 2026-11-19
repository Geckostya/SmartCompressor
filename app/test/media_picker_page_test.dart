import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/media_catalog.dart';
import 'package:smart_compressor/media_picker_page.dart';

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await tester.pumpAndSettle();
  }
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      target,
      150,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 100,
    );
  }
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
  await tester.tap(target);
}

class FakeCatalog extends MediaCatalog {
  CatalogAccess granted = const CatalogAccess(images: 'full', videos: 'full');
  int requests = 0;
  bool fail = false;
  bool failResolve = false;
  bool changed = false;
  @override
  Future<List<Map<String, Object?>>> resolve(
    List<String> uris, {
    bool Function()? cancelled,
  }) async {
    if (failResolve) throw StateError("gone");
    return uris.map((uri) => <String, Object?>{"uri": uri}).toList();
  }

  @override
  Future<CatalogAccess> access() async => granted;
  @override
  Future<CatalogAccess> requestAccess() async {
    requests++;
    return granted;
  }

  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async {
    if (fail) throw StateError('test');
    return CatalogPage(
      items: kind == MediaKind.video
          ? []
          : List.generate(
              25,
              (i) => MediaEntry(
                uri: 'content://test/$i',
                name: changed ? 'Обновлено $i.jpg' : 'Фото $i.jpg',
                mime: 'image/jpeg',
                bytes: changed ? 10485760 : (i == 0 ? null : 1000000),
              ),
            ),
      hasMore: false,
    );
  }

  @override
  Future<Uint8List?> thumbnail(String uri) async => null;
}

class RepeatedCatalog extends FakeCatalog {
  final offsets = <int>[];
  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async {
    offsets.add(offset);
    return const CatalogPage(
      items: [
        MediaEntry(
          uri: 'content://repeat/1',
          name: 'Repeat.jpg',
          mime: 'image/jpeg',
        ),
      ],
      hasMore: true,
    );
  }
}

class LongNameCatalog extends FakeCatalog {
  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async => const CatalogPage(
    items: [
      MediaEntry(
        uri: 'content://long/1',
        name: 'Очень_длинное_имя_фотографии_с_семейной_прогулки_у_моря.jpg',
        mime: 'image/jpeg',
        bytes: 12582912,
      ),
    ],
    hasMore: false,
  );
}

void main() {
  testWidgets(
    'permission is requested only by explicit action; fallback stays available',
    (tester) async {
      final catalog = FakeCatalog()
        ..granted = const CatalogAccess(images: 'denied', videos: 'denied');
      await tester.pumpWidget(
        MaterialApp(home: MediaPickerPage(catalog: catalog)),
      );
      await tester.pumpAndSettle();
      expect(catalog.requests, 0);
      expect(find.text('Выбрать через Android'), findsOneWidget);
      await tapVisible(tester, find.text('Открыть галерею'));
      await tester.pumpAndSettle();
      expect(catalog.requests, 1);
    },
  );
  testWidgets('selection persists across filters and has unknown size', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: FakeCatalog())),
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Фото 0.jpg'));
    await tester.pumpAndSettle();
    expect(find.textContaining('+ неизвестный размер'), findsOneWidget);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Видео'));
    await tester.pumpAndSettle();
    expect(find.text('Фото 0.jpg'), findsNothing);
    await tapVisible(tester, find.text('Выбранные (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Фото 0.jpg'), findsOneWidget);
    await tapVisible(tester, find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Сбросить выбор?'), findsOneWidget);
    await tapVisible(tester, find.text('Остаться'));
    await tester.pumpAndSettle();
    expect(find.text('Выбранные (1)'), findsOneWidget);
  });
  testWidgets('retry recovers initial error', (tester) async {
    final catalog = FakeCatalog()..fail = true;
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: catalog)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Повторить'), findsOneWidget);
    catalog.fail = false;
    await tapVisible(tester, find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.text('Фото 0.jpg'), findsOneWidget);
  });
  testWidgets('large text on short phone has no overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 480);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: FakeCatalog())),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('continue returns selection through guarded route', (
    tester,
  ) async {
    MediaPickerResult? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await Navigator.push<MediaPickerResult>(
                context,
                MaterialPageRoute(
                  builder: (_) => MediaPickerPage(catalog: FakeCatalog()),
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tapVisible(tester, find.text('Open'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Фото 0.jpg'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Продолжить'));
    await tester.pumpAndSettle();
    expect(result?.entries.single.uri, 'content://test/0');
    expect(result?.resolved.single, {
      'uri': 'content://test/0',
      'name': 'Фото 0.jpg',
    });
  });
  testWidgets('more than twenty choices survive lifecycle refresh', (
    tester,
  ) async {
    final catalog = FakeCatalog();
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: catalog)),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 21; i++) {
      final target = find.text('Фото $i.jpg');
      await tester.scrollUntilVisible(
        target,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tapVisible(tester, target);
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('Выбрано: 21 ·'), findsOneWidget);
    catalog.granted = const CatalogAccess(images: 'denied', videos: 'denied');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.textContaining('Выбрано: 21 ·'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Выбранные (21)'),
      -300,
      scrollable: find.byType(Scrollable).first,
    );
    await tapVisible(tester, find.text('Выбранные (21)'));
    await tester.pumpAndSettle();
    expect(find.text('Фото 0.jpg'), findsOneWidget);
  });
  testWidgets('unavailable source keeps selection for correction', (
    tester,
  ) async {
    final catalog = FakeCatalog()..failResolve = true;
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: catalog)),
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Фото 0.jpg'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text('Продолжить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Не все файлы доступны.'), findsOneWidget);
    expect(find.text('Выбранные (1)'), findsOneWidget);
    expect(find.text('Фото 0.jpg'), findsOneWidget);
  });

  testWidgets('provider repeating page stops and explains incomplete list', (
    tester,
  ) async {
    final catalog = RepeatedCatalog();
    await tester.pumpWidget(
      MaterialApp(home: MediaPickerPage(catalog: catalog)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Показать ещё'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tapVisible(tester, find.text('Показать ещё'));
    await tester.pumpAndSettle();
    expect(catalog.offsets, [0, 1]);
    expect(find.text('Показать ещё'), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 800));
    await tester.pumpAndSettle();
    expect(find.textContaining('Список изменился'), findsOneWidget);
  });
  testWidgets(
    'refresh updates matching selection metadata without dropping unmatched',
    (tester) async {
      final catalog = FakeCatalog();
      await tester.pumpWidget(
        MaterialApp(home: MediaPickerPage(catalog: catalog)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Выбранные (0)'), findsNothing);
      await tapVisible(tester, find.text('Фото 0.jpg'));
      await tester.pumpAndSettle();
      catalog.changed = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Обновлено 0.jpg'), findsOneWidget);
      expect(find.textContaining('Выбрано: 1 · 10.0 МиБ'), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Видео'));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.text('Выбранные (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Обновлено 0.jpg'), findsOneWidget);
      expect(
        find.text(
          'Данные из прошлого выбора. Доступ проверим перед продолжением.',
        ),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'history row has one merged selection control and separate details',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaPickerPage(
              catalog: RepeatedCatalog(),
              history: const {
                'content://repeat/1': CatalogHistory(
                  label: 'Есть запись о сжатии',
                  detail: 'Наличие прежней копии сейчас не проверено.',
                ),
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final tile = find.byType(Checkbox).first;
        final node = tester.getSemantics(tile);
        expect(
          node.getSemanticsData().flagsCollection.isChecked,
          isNot(ui.CheckedState.none),
        );
        expect(
          node.getSemanticsData().flagsCollection.isChecked,
          ui.CheckedState.isFalse,
        );
        expect(
          node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
        expect(node.getSemanticsData().label, contains('Repeat.jpg'));
        expect(find.byType(Checkbox), findsOneWidget);
        expect(
          find.text('Наличие прежней копии сейчас не проверено.'),
          findsNothing,
        );
        await tapVisible(tester, find.text('Об истории файла'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.textContaining('Наличие прежней копии сейчас не проверено.'),
          findsOneWidget,
        );
        await tapVisible(tester, find.text('Понятно'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Выбрано: 0 ·'), findsOneWidget);
        await tapVisible(tester, find.text('Repeat.jpg'));
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(tile)
              .getSemanticsData()
              .flagsCollection
              .isChecked,
          ui.CheckedState.isTrue,
        );
      } finally {
        handle.dispose();
      }
    },
  );
  testWidgets(
    '320px at200% supports long filename history sorting and selection',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaPickerPage(
            catalog: LongNameCatalog(),
            history: const {
              'content://long/1': CatalogHistory(
                label: 'Есть запись о сжатии',
                detail: 'Наличие прежней копии сейчас не проверено.',
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      Future<void> reveal(Finder target) async {
        for (
          var i = 0;
          i < 40 && target.hitTestable().evaluate().isEmpty;
          i++
        ) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -100),
          );
          await tester.pumpAndSettle();
        }
        expect(target.hitTestable(), findsOneWidget);
      }

      final dropdown = find.byType(DropdownButtonFormField<MediaSort>);
      await reveal(dropdown);
      await tapVisible(tester, dropdown);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tapVisible(tester, find.text('Сначала новые').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await reveal(find.byType(Checkbox));
      await tapVisible(tester, find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Выбрано: 1 · 12.0 МиБ'), findsOneWidget);
      await reveal(find.text('Об истории файла'));
      await tapVisible(tester, find.text('Об истории файла'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tapVisible(tester, find.text('Понятно'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  if (Platform.environment['SC_PICKER_PREVIEW'] case final String output) {
    testWidgets('render synthetic picker previews on Linux host', (
      tester,
    ) async {
      final sdk = Platform.environment['FLUTTER_ROOT']!;
      await tester.runAsync(() async {
        for (final font in [
          ('Roboto', 'Roboto-Regular.ttf'),
          ('MaterialIcons', 'MaterialIcons-Regular.otf'),
        ]) {
          final loader = FontLoader(font.$1)
            ..addFont(
              File('$sdk/bin/cache/artifacts/material_fonts/${font.$2}')
                  .readAsBytes()
                  .then(ByteData.sublistView),
            );
          await loader.load();
        }
      });
      final directory = Directory(output)..createSync(recursive: true);
      for (final variant in [(800.0, 1.0), (480.0, 2.0)]) {
        for (final denied in [false, true]) {
          tester.view.physicalSize = Size(360, variant.$1);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = variant.$2;
          final catalog = FakeCatalog();
          if (denied) {
            catalog.granted = const CatalogAccess(
              images: 'denied',
              videos: 'denied',
            );
          }
          await tester.pumpWidget(
            RepaintBoundary(
              key: const Key('capture'),
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: ThemeData(
                  useMaterial3: true,
                  fontFamily: 'Roboto',
                  colorScheme: ColorScheme.fromSeed(
                    seedColor: const Color(0xff40604b),
                  ),
                  scaffoldBackgroundColor: const Color(0xfff4f2eb),
                ),
                home: MediaPickerPage(
                  catalog: catalog,
                  history: const {
                    'content://test/0': CatalogHistory(
                      label: 'Есть запись о сжатии',
                      detail: 'По этому адресу раньше сжимали файл. Наличие прежней копии сейчас не проверено.',
                    ),
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const Key('capture')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File(
              '${directory.path}/picker-${variant.$1.toInt()}-${variant.$2}-${denied ? "denied" : "populated"}-linux.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
          if (variant.$2 == 2) {
            await tester.drag(
              find.byType(CustomScrollView),
              const Offset(0, -500),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.runAsync(() async {
              final image = await boundary.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await File(
                '${directory.path}/picker-480-2.0-${denied ? "denied" : "populated"}-scrolled-linux.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          await tester.pumpWidget(const SizedBox.shrink());
        }
      }
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
  }
}
