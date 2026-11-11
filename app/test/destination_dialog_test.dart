import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/destination_dialog.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  bool failVolumes = false;
  late List<Map<String, String>> mounted;

  setUp(() {
    failVolumes = false;
    mounted = [
      {'id': 'external_primary', 'name': 'Устройство'},
      {'id': '1234-abcd', 'name': 'Карта памяти'},
    ];
    messenger.setMockMethodCallHandler(AppSettings.channel, (call) async {
      expect(call.method, 'galleryVolumes');
      if (failVolumes) throw PlatformException(code: 'unavailable');
      return mounted;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(AppSettings.channel, null));

  Future<void> open(
    WidgetTester tester, {
    required void Function(Future<GalleryDestination?>) result,
    GalleryDestination current = GalleryDestination.photos,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => result(
                showGalleryDestination(
                  context,
                  current: current,
                  mime: 'image/jpeg',
                ),
              ),
              child: const Text('Изменить'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Изменить'));
    await tester.pumpAndSettle();
  }

  for (final variant in [
    (size: const Size(360, 800), scale: 1.0, keyboard: 0.0),
    (size: const Size(320, 568), scale: 2.0, keyboard: 220.0),
    (size: const Size(1280, 800), scale: 2.0, keyboard: 0.0),
  ]) {
    testWidgets(
      'destination with keyboard remains reachable: ${variant.size}',
      (tester) async {
        tester.view.physicalSize = variant.size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = variant.scale;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        Future<GalleryDestination?>? decision;
        await open(tester, result: (value) => decision = value);

        final selectors = find.byType(DropdownButtonFormField<String>);
        await tester.ensureVisible(selectors.first);
        await tester.pumpAndSettle();
        await tester.tap(selectors.first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Карта памяти').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(selectors.last);
        await tester.pumpAndSettle();
        await tester.tap(selectors.last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('DCIM').last);
        await tester.pumpAndSettle();

        final album = find.byKey(const Key('destination-album'));
        await tester.ensureVisible(album);
        await tester.pumpAndSettle();
        await tester.enterText(album, '../небезопасно');
        tester.view.viewInsets = FakeViewPadding(bottom: variant.keyboard);
        await tester.pumpAndSettle();
        final save = find.byKey(const Key('save-destination'));
        expect(save.hitTestable(), findsOneWidget);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text('Место для фото'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(album);
        await tester.pumpAndSettle();
        await tester.enterText(album, 'Отпуск 2026');
        await tester.pumpAndSettle();
        expect(tester.state<FormFieldState<String>>(album).hasError, isFalse);
        expect(save.hitTestable(), findsOneWidget);
        await tester.tap(save);
        await tester.pumpAndSettle();
        final selected = await decision!;
        expect(selected?.volume, '1234-abcd');
        expect(selected?.relative, 'DCIM/Отпуск 2026/');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('missing volume and failed enumeration have explicit recovery', (
    tester,
  ) async {
    mounted = [
      {'id': 'external_primary', 'name': 'Устройство'},
    ];
    failVolumes = true;
    Future<GalleryDestination?>? decision;
    await open(
      tester,
      current: const GalleryDestination(
        volume: '1234-abcd',
        parent: 'DCIM',
        album: 'Отпуск',
      ),
      result: (value) => decision = value,
    );
    final save = find.byKey(const Key('save-destination'));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.text('Повторить'), findsOneWidget);
    failVolumes = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.textContaining('Подключите прежний'), findsOneWidget);
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Устройство').last);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(await decision!, isNull);
  });
}
