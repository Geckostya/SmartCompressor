import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_storage_page.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/main.dart';

/// Native Windows renderer/channel smoke. This deliberately does not start a
/// receiver, encode media, change startup settings, or exercise real input.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'Windows navigation and storage Back preserve ownership at ${scale}x',
      (tester) async {
        final root = Directory.systemTemp.createTempSync(
          'sc-native-navigation-',
        );
        final ownedRoot = root.resolveSymbolicLinksSync();
        final worker = File(
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe',
        );
        final storage = CompanionStorage(
          settingsDirectory: Directory('${root.path}/settings'),
          defaultRoot: '${root.path}/data',
          worker: worker.path,
        );
        final boundary = GlobalKey();
        try {
          expect(
            worker.existsSync(),
            isTrue,
            reason: 'Native worker is bundled',
          );
          await tester.runAsync(() async {
            await storage.initialize();
            expect(await storage.useDefault(), isTrue);
            await storage.refreshSpace();
            expect(
              storage.freeBytes,
              isNotNull,
              reason: 'Bundled native worker can query fixture disk space',
            );
          });
          final server = storage.server!;
          final settings = File(
            '${root.path}/settings/companion-settings.json',
          );
          final originalSettings = settings.readAsBytesSync();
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
              home: CompanionEntry(storage: storage),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Спутник SmartCompressor'), findsOneWidget);
          for (final index in [1, 2, 3, 0, 1, 3]) {
            final destination = find.byKey(
              ValueKey('workspace-destination-$index'),
            );
            await tester.ensureVisible(destination);
            await tester.tap(destination);
            await tester.pumpAndSettle();
            expect(storage.server, same(server));
            expect(server.online, isFalse);
            expect(tester.takeException(), isNull);
          }
          final storageLink = find.text('Хранилище и работа ПК');
          await tester.ensureVisible(storageLink);
          await tester.tap(storageLink);
          await tester.pumpAndSettle();
          expect(find.byType(CompanionStoragePage), findsOneWidget);
          expect(storage.server, same(server));
          expect(server.online, isFalse);
          expect(tester.takeException(), isNull);

          // The page invokes the native getStartup channel without changing it.
          // Back dismisses the route, not the workspace/controller.
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          expect(find.byType(CompanionStoragePage), findsNothing);
          expect(find.text('Хранилище ПК'), findsOneWidget);
          expect(storage.server, same(server));
          expect(server.online, isFalse);
          expect(settings.readAsBytesSync(), orderedEquals(originalSettings));
          expect(tester.takeException(), isNull);

          final screenshots = Platform.environment['SC_NATIVE_PREVIEW_DIR'];
          if (screenshots != null && screenshots.isNotEmpty) {
            final directory = Directory(screenshots)
              ..createSync(recursive: true);
            final image =
                await (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage();
            try {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final file = File(
                '${directory.path}/windows-navigation-${scale}x.png',
              );
              await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
              debugPrint('WINDOWS_NAVIGATION_SCREENSHOT ${file.path}');
            } finally {
              image.dispose();
            }
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          await tester.runAsync(storage.close);
          storage.dispose();
          if (root.resolveSymbolicLinksSync() != ownedRoot) {
            throw StateError('Fixture directory changed');
          }
          root.deleteSync(recursive: true);
        }
      },
      skip: !Platform.isWindows,
    );
  }
}
