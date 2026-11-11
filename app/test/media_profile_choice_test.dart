import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_profile_choice.dart';

void main() {
  for (final variant in [
    (size: const Size(320, 568), scale: 2.0, reduced: true),
    (size: const Size(1280, 800), scale: 2.0, reduced: false),
  ]) {
    testWidgets(
      'independent profiles have labeled keyboard controls: ${variant.size}',
      (tester) async {
        tester.view.physicalSize = variant.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final semantics = tester.ensureSemantics();
        try {
          var photo = false;
          var video = true;
          await tester.pumpWidget(
            MaterialApp(
              theme: SmartCompressorApp.theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(variant.scale),
                  disableAnimations: variant.reduced,
                ),
                child: child!,
              ),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, change) => SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MediaProfileChoice(
                          photo: true,
                          compact: photo,
                          onChanged: (value) => change(() => photo = value),
                        ),
                        const SizedBox(height: 18),
                        MediaProfileChoice(
                          photo: false,
                          compact: video,
                          onChanged: (value) => change(() => video = value),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          expect(find.bySemanticsLabel('Фото: Качество'), findsOneWidget);
          expect(find.bySemanticsLabel('Видео: Меньший файл'), findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(photo, isTrue);
          expect(video, isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(photo, isTrue);
          expect(video, isFalse);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
}
