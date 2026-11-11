import 'package:astra_queue_preview/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Waits for the first usable viewport', (tester) async {
    tester.view.physicalSize = Size.zero;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(const GalleryPreview());
    expect(tester.takeException(), isNull);
    expect(find.text('Очередь'), findsNothing);
  });

  for (final width in [360.0, 412.0, 1280.0]) {
    testWidgets('Matches the gallery layout at ${width.toInt()} px', (
      tester,
    ) async {
      final compact = width < 500;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(const GalleryPreview());
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('420 МБ'), findsOneWidget);
      expect(find.text('54%'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('inspector')),
        compact ? findsNothing : findsOneWidget,
      );
      final tiles = [
        for (final name in ['tram', 'roof', 'tower', 'bridge', 'tile'])
          tester.getRect(find.byKey(ValueKey('tile-$name'))),
      ];
      expect(tiles.take(3).map((tile) => tile.top).toSet(), hasLength(1));
      expect(tiles.skip(3).map((tile) => tile.top).toSet(), hasLength(1));
      expect(tiles.map((tile) => tile.size).toSet(), hasLength(1));

      final height = compact ? 27.0 : 30.0;
      for (final file in files) {
        final name = file.photo;
        final tile = tester.getRect(find.byKey(ValueKey('tile-$name')));
        final media = tester.getRect(find.byKey(ValueKey('media-$name')));
        final status = tester.getRect(find.byKey(ValueKey('status-$name')));
        final inset = compact ? 6.0 : 8.0;
        expect(media.height, height);
        expect(status.height, height);
        expect(media.left - tile.left, closeTo(inset, .01));
        expect(status.left - tile.left, closeTo(inset, .01));
        expect(media.top - tile.top, closeTo(inset, .01));
        expect(tile.bottom - status.bottom, closeTo(inset, .01));
      }
    });
  }
}
