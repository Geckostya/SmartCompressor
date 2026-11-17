import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_report_dialogs.dart';

void main() {
  final photo = LocalItem({
    'id': 'a',
    'phase': 'ready',
    'name': 'Очень длинное имя снимка поездки 2026-11-07.jpg',
    'uri': 'content://fixture/photo',
    'mime': 'image/jpeg',
    'sourceBytes': 1000,
    'width': 640,
    'height': 400,
  });
  final video = LocalItem({
    'id': 'b',
    'phase': 'ready',
    'name': 'Видео.mp4',
    'uri': 'content://fixture/video',
    'mime': 'video/mp4',
    'sourceBytes': 2000,
    'width': 640,
    'height': 360,
    'hasAudio': true,
    'sourceMedia': {
      'schema': 1,
      'mime': 'video/mp4',
      'width': 640,
      'height': 360,
      'encodedWidth': 640,
      'encodedHeight': 360,
      'hasAudio': true,
      'hasDate': false,
      'hasLocation': false,
      'colorTagsConflict': true,
    },
  });
  testWidgets('HDR and MP3 conversion is explicit before Start at 200%', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final hevc = LocalItem({
      ...video.data,
      'sourceMedia': {
        ...(video.data['sourceMedia'] as Map).cast<String, Object?>(),
        'videoCodec': 'video/hevc',
        'audioCodec': 'audio/mpeg',
        'bitDepth': 10,
        'colorConversion': 'hdr-to-sdr',
        'colorTagsConflict': false,
      },
    });
    Future<bool>? decision;
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: const Key('review-hevc'),
              onPressed: () => decision = showCompressionReview(
                context,
                items: [hevc],
                preferences: const AppPreferences(),
                onComputer: false,
              ),
              child: const Text('Сводка'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('review-hevc')));
    await tester.pumpAndSettle();
    for (final label in [
      'HEVC/H.265 → MP4 · H.264',
      'MP3 → AAC, звук с потерями',
      'HDR → SDR',
    ]) {
      final row = find.textContaining(label);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      expect(tester.getRect(row).top, greaterThanOrEqualTo(0));
      expect(tester.getRect(row).bottom, lessThanOrEqualTo(568));
    }
    expect(
      find.byKey(const Key('confirm-launch')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.text('Назад'));
    await tester.pumpAndSettle();
    expect(await decision, isFalse);
    await tester.tap(find.byKey(const Key('review-hevc')));
    await tester.pumpAndSettle();
    final confirm = find.text('Сжать с преобразованием');
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(await decision, isTrue);
    expect(tester.takeException(), isNull);
  });

  for (final variant in [
    (size: const Size(320, 568), scale: 2.0),
    (size: const Size(360, 800), scale: 1.0),
    (size: const Size(1280, 800), scale: 2.0),
  ]) {
    testWidgets(
      'review can cancel or confirm exact profiles: ${variant.size}',
      (tester) async {
        tester.view.physicalSize = variant.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Future<bool>? decision;
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(variant.scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => decision = showCompressionReview(
                    context,
                    items: [photo, video],
                    preferences: const AppPreferences(
                      photoCompact: true,
                      videoCompact: false,
                    ),
                    onComputer: false,
                  ),
                  child: const Text('Проверить'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Проверить'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Исходники останутся'), findsOneWidget);
        expect(find.text('Параметр JPEG: 65/100, с потерями'), findsNothing);
        await tester.ensureVisible(find.text('Подробности сжатия').first);
        await tester.tap(find.text('Подробности сжатия').first);
        await tester.pumpAndSettle();
        expect(find.text('Параметр JPEG: 65/100, с потерями'), findsOneWidget);
        expect(
          find.textContaining('У MP4 и видеопотока разные параметры цвета.'),
          findsOneWidget,
        );
        final back = find.text('Назад');
        expect(back.hitTestable(), findsOneWidget);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(await decision, isFalse);
        await tester.tap(find.text('Проверить'));
        await tester.pumpAndSettle();
        final start = find.byKey(const Key('confirm-launch'));
        expect(start.hitTestable(), findsOneWidget);
        await tester.tap(start);
        await tester.pumpAndSettle();
        expect(await decision, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'legacy enlarged result admits missing measurements: ${variant.size}',
      (tester) async {
        tester.view.physicalSize = variant.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final result = LocalItem({
          ...photo.data,
          'phase': 'review',
          'outputBytes': 1500,
          'compact': false,
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(variant.scale)),
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showMediaResult(context, result),
                  child: const Text('Результат'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Результат'));
        await tester.pumpAndSettle();
        expect(
          find.text('Разница исходник − копия: -500 байт'),
          findsOneWidget,
        );
        expect(find.text('-50,0% от исходного размера'), findsOneWidget);
        expect(
          find.textContaining('параметры копии не сохранены'),
          findsNothing,
        );
        await tester.ensureVisible(find.text('Проверенная копия'));
        await tester.tap(find.text('Проверенная копия'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('параметры копии не сохранены'),
          findsOneWidget,
        );
        expect(find.text('Закрыть').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Закрыть'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
