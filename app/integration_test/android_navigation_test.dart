import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/settings_page.dart';

/// Fresh-emulator navigation smoke with real native channels. No media picker,
/// preference writes, pairing, encoding, publication or deletion is requested.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');
  const evidenceName = String.fromEnvironment(
    'SC_ANDROID_NAVIGATION_EVIDENCE',
    defaultValue: 'android-navigation-evidence',
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets('Android navigation and Back preserve workspace at ${scale}x', (
      tester,
    ) async {
      expect(RegExp(r'^[a-z0-9-]+$').hasMatch(evidenceName), isTrue);
      final root = await channel.invokeMethod<String>('storageRoot');
      expect(root, isNotNull);
      final journal = File('$root/jobs.jsonl');
      final journalExisted = journal.existsSync();
      final beforeJournal = journalExisted
          ? journal.readAsBytesSync()
          : <int>[];
      final beforePreferences = await channel.invokeMethod<String>(
        'readPreferences',
      );
      final beforePeer = await channel.invokeMethod<String>('readPeer');
      // Check booleans, not raw values: a failed precondition must not print
      // personal journal entries or saved pairing credentials into CI logs.
      expect(
        beforeJournal.isEmpty && beforePeer == null,
        isTrue,
        reason: 'Run only in a fresh, unpaired test installation',
      );
      final boundary = GlobalKey();
      final evidence = Directory('$root/$evidenceName');

      Future<void> waitFor(bool Function() ready) async {
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (ready()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        fail('Native workspace did not reach the expected state');
      }

      Future<void> capture(String section) async {
        await tester.pumpAndSettle();
        final render =
            boundary.currentContext!.findRenderObject()
                as RenderRepaintBoundary;
        final image = await render.toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          evidence.createSync(recursive: true);
          final file = File('${evidence.path}/android-$section-${scale}x.png');
          await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
          debugPrint('ANDROID_NAVIGATION_SCREENSHOT ${file.path}');
        } finally {
          image.dispose();
        }
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => RepaintBoundary(
              key: boundary,
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
            ),
            home: const LocalWorkspace(),
          ),
        );
        final pick = find.byKey(const Key('pick-media'));
        await waitFor(
          () =>
              pick.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(pick).onPressed != null,
        );
        expect(find.byKey(const Key('pick-media')), findsOneWidget);
        final workspace = tester.state(find.byType(LocalWorkspace));
        await capture('selection');
        SettingsPage? firstSettings;
        for (final index in [1, 2, 3, 1, 2, 3]) {
          final destination = find.byKey(
            ValueKey('workspace-destination-$index'),
          );
          await tester.ensureVisible(destination);
          await tester.tap(destination);
          await tester.pumpAndSettle();
          expect(tester.state(find.byType(LocalWorkspace)), same(workspace));
          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.text(
                const ['', 'Задания', 'Компьютеры', 'Настройки'][index],
              ),
            ),
            findsOneWidget,
          );
          if (index == 3) {
            final settings = tester.widget<SettingsPage>(
              find.byType(SettingsPage),
            );
            await waitFor(() => settings.settings.ready);
            expect(settings.settings.error, isNull);
            expect(settings.jobs.error, isNull);
            expect(settings.jobs.items, isEmpty);
            if (firstSettings != null) {
              expect(settings.settings, same(firstSettings.settings));
              expect(settings.jobs, same(firstSettings.jobs));
            }
            firstSettings = settings;
          }
          expect(tester.takeException(), isNull);
          await capture(const ['', 'jobs', 'computers', 'settings'][index]);
          // Dispatch the framework's platform Back route in the real Android
          // runtime. This is not a physical button/gesture injection test.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('pick-media')), findsOneWidget);
          expect(find.byType(BackButton), findsNothing);
          expect(tester.state(find.byType(LocalWorkspace)), same(workspace));
          expect(tester.takeException(), isNull);
        }
        expect(
          await channel.invokeMethod<String>('readPreferences') ==
              beforePreferences,
          isTrue,
          reason: 'Navigation must not rewrite preferences',
        );
        expect(
          await channel.invokeMethod<String>('readPeer') == beforePeer,
          isTrue,
          reason: 'Navigation must not change pairing',
        );
        expect(journal.existsSync(), journalExisted);
        if (journalExisted) {
          expect(journal.readAsBytesSync().isEmpty, isTrue);
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
    }, skip: !Platform.isAndroid);
  }
}
