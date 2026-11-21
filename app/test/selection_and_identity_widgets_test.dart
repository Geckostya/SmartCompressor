import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/device_identity_dialogs.dart';
import 'package:smart_compressor/selection_thumbnail_view.dart';
import 'package:smart_compressor/selection_thumbnails.dart';

import '../integration_test/support/jpeg_fixture.dart';

void main() {
  final id = 'a' * 32, digest = 'b' * 64;
  final jpg = base64Decode(jpegQuadrantsBase64);

  testWidgets(
    'thumbnail waits, retries missing data and then shows the real image',
    (tester) async {
      final gate = Completer<Uint8List?>();
      final store = SelectionThumbnails(load: (_, _) => gate.future);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelectionThumbnailView(
              store: store,
              id: id,
              name: 'Фото.jpg',
              mime: 'image/jpeg',
              digest: digest,
              regenerate: () async => jpg,
            ),
          ),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      gate.complete(null);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip('Миниатюра недоступна. Повторить для Фото.jpg'),
      );
      for (var i = 0; i < 10 && find.byType(Image).evaluate().isEmpty; i++) {
        await tester.pump();
      }
      // Image codecs finish outside the widget-test clock. Await the actual
      // decoder before settling the visible loading indicator.
      final image = tester.widget<Image>(find.byType(Image));
      await tester.runAsync(
        () => precacheImage(image.image, tester.element(find.byType(Image))),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a changed source cannot display a late thumbnail from the previous one',
    (tester) async {
      final gate = Completer<Uint8List?>();
      final store = SelectionThumbnails(
        load: (_, hash) => hash == digest ? gate.future : Future.value(null),
      );
      addTearDown(store.dispose);
      Widget view(String hash) => MaterialApp(
        home: SelectionThumbnailView(
          store: store,
          id: id,
          name: 'Видео.mp4',
          mime: 'video/mp4',
          digest: hash,
        ),
      );
      await tester.pumpWidget(view(digest));
      await tester.pumpWidget(view('c' * 64));
      gate.complete(jpg);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.byTooltip('Миниатюра недоступна: Видео.mp4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(360, 800),
    const Size(1280, 800),
  ]) {
    testWidgets(
      'device identity stays readable and confirmation reachable at $size / 200%',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        bool? confirmed;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    confirmed = await confirmComputerIdentity(
                      context,
                      computerName: 'Рабочий компьютер с длинным названием',
                      address: '192.168.100.200:43851',
                      certificateDigest: digest,
                    );
                  },
                  child: const Text('Подключить'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Подключить'));
        await tester.pumpAndSettle();
        expect(find.text('Отпечаток ПК'), findsOneWidget);
        expect(find.byType(SelectableText), findsOneWidget);
        await tester.ensureVisible(find.text('Совпадает · подключить'));
        await tester.tap(find.text('Совпадает · подключить'));
        await tester.pumpAndSettle();
        expect(confirmed, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'device name validates without losing the dialog and saves entered name',
    (tester) async {
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await editDeviceName(
                    context,
                    title: 'Имя телефона',
                    initial: 'Телефон',
                  );
                },
                child: const Text('Изменить'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Изменить'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '   ');
      await tester.tap(find.text('Сохранить имя'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), 'Pixel Анны');
      await tester.tap(find.text('Сохранить имя'));
      await tester.pumpAndSettle();
      expect(result, 'Pixel Анны');
      expect(tester.takeException(), isNull);
    },
  );
}
