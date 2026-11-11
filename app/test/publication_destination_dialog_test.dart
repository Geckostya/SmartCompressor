import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/destination_dialog.dart';
import 'package:smart_compressor/gallery_destination.dart';

void main() {
  for (final item in [
    (const Size(320, 568), 0.0),
    (const Size(360, 800), 300.0),
    (const Size(1280, 800), 0.0),
  ]) {
    testWidgets(
      'existing-copy destination remains actionable at ${item.$1} / 200%',
      (tester) async {
        tester.view.physicalSize = item.$1;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        GalleryDestination? result;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(2),
                viewInsets: EdgeInsets.only(bottom: item.$2),
              ),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await showGalleryDestination(
                      context,
                      current: GalleryDestination.photos,
                      mime: 'image/jpeg',
                      changingAttempt: true,
                      loadVolumes: () async => [
                        {'id': 'external_primary', 'name': 'Устройство'},
                      ],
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
        expect(find.textContaining('Меняем место только'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const Key('save-destination')));
        await tester.tap(find.byKey(const Key('save-destination')));
        await tester.pumpAndSettle();
        expect(result, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
