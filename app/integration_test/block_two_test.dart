import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_limits.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/sha256.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/companion');
  String worker() =>
      '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
  CompanionStorage make(Directory root) => CompanionStorage(
    settingsDirectory: Directory('${root.path}/settings'),
    defaultRoot: '${root.path}/data',
    worker: worker(),
  );

  testWidgets(
    'Windows quota admission and pinned identity survive a verified store transfer',
    (tester) async {
      await tester.runAsync(() async {
        final root = Directory.systemTemp.createTempSync('sc-block2-native-');
        final owned = root.resolveSymbolicLinksSync();
        var storage = make(root);
        CompanionClient? client;
        try {
          await storage.initialize();
          expect(await storage.useDefault(), isTrue);
          var server = storage.server!;
          server.renameComputer('ПК для проверки хранилища');
          await server.start(InternetAddress.loopbackIPv4);
          final invite = CompanionInvitation.parse(server.invite());
          final peer = invite.peer.withPhoneName('Телефон для проверки');
          client = CompanionClient(peer);
          await client.pair(invite.code);
          final pairingId = server.pairingId;
          expect(
            await storage.saveOptions(
              limits: const CompanionLimits(
                quotaBytes: 512 * mebibyte,
                reserveBytes: 64 * mebibyte,
              ),
              keepAwake: true,
              deliveredDays: 7,
            ),
            isTrue,
          );
          expect((await client.capabilities())['reserveBytes'], 64 * mebibyte);
          client.close();
          client = null;
          await server.close();
          final id = 'a' * 32;
          final manifest = <String, dynamic>{
            'item': id,
            'attempt': id,
            'mime': 'image/jpeg',
            'profile': 'compact',
            'bytes': 256 * mebibyte,
            'sha256': Sha256.of([1]),
            'keepPhotoMetadata': false,
          };
          File('${storage.value.root}/journal.jsonl').writeAsStringSync(
            '${jsonEncode({
              'job': {...manifest, 'id': id, 'owner': Sha256.of(ascii.encode(peer.token)), 'state': 'awaiting_input'},
            })}\n',
            mode: FileMode.append,
            flush: true,
          );
          expect(await storage.reopen(), isTrue);
          server = storage.server!;
          await server.start(InternetAddress.loopbackIPv4);
          client = CompanionClient(peer.withAddress(server.address!.authority));
          expect((await client.capabilities())['quotaAvailable'], 0);
          final next = {
            ...manifest,
            'item': 'b' * 32,
            'attempt': 'b' * 32,
            'bytes': 5,
          };
          await expectLater(
            client.prepare('b' * 32, next),
            throwsA(
              isA<CompanionError>().having(
                (e) => e.code,
                'code',
                'companion_quota',
              ),
            ),
          );
          await server.cancelJob(id);
          final accepted = await client.prepare('b' * 32, next);
          expect(accepted['state'], 'awaiting_input');
          await server.cancelJob('b' * 32);
          client.close();
          client = null;
          await server.stop();
          final dest = Directory('${root.path}/destination')..createSync();
          expect(await storage.chooseParent(dest.path), isTrue);
          server = storage.server!;
          expect(server.pairingId, pairingId);
          expect(server.phoneName, 'Телефон для проверки');
          expect(server.computerName, 'ПК для проверки хранилища');
          await storage.close();
          storage = make(root);
          await storage.initialize();
          server = storage.server!;
          expect(storage.value.limits.quotaBytes, 512 * mebibyte);
          expect(storage.value.keepAwake, isTrue);
          await server.start(InternetAddress.loopbackIPv4);
          client = CompanionClient(peer.withAddress(server.address!.authority));
          await client.capabilities();
          expect(server.pairingId, pairingId);
        } finally {
          client?.close();
          await storage.close();
          if (root.resolveSymbolicLinksSync() != owned) {
            throw StateError('Fixture path changed');
          }
          root.deleteSync(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'Windows releases sleep prevention and restores its own startup setting',
    (tester) async {
      final before = (await channel.invokeMapMethod<String, Object?>(
        'getStartup',
      ))!;
      try {
        expect(await channel.invokeMethod<bool>('setKeepAwake', true), isTrue);
        expect(await channel.invokeMethod<bool>('getKeepAwake'), isTrue);
        expect(
          await channel.invokeMethod<bool>('setKeepAwake', false),
          isFalse,
        );
        if (before['enabled'] == false && before['conflict'] == false) {
          expect(
            (await channel.invokeMapMethod<String, Object?>(
              'setStartup',
              true,
            ))!['enabled'],
            isTrue,
          );
          expect(
            (await channel.invokeMapMethod<String, Object?>(
              'getStartup',
            ))!['enabled'],
            isTrue,
          );
        }
      } finally {
        await channel.invokeMethod<bool>('setKeepAwake', false);
        if (before['enabled'] == false && before['conflict'] == false) {
          await channel.invokeMapMethod<String, Object?>('setStartup', false);
          expect(
            (await channel.invokeMapMethod<String, Object?>(
              'getStartup',
            ))!['enabled'],
            isFalse,
          );
        }
      }
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'native D05 first setup, options and missing-root recovery are visible',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('sc-block2-screen-');
      final owned = root.resolveSymbolicLinksSync();
      var storage = make(root);
      final boundary = GlobalKey();
      Future<void> frame(String name) async {
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('${root.path}/$name.png');
          await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
          debugPrint('BLOCK2_SCREENSHOT ${file.path}');
        } finally {
          image.dispose();
        }
      }

      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => RepaintBoundary(
              key: boundary,
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(2)),
                child: child!,
              ),
            ),
            home: CompanionEntry(storage: storage),
          ),
        );
        await tester.pumpAndSettle();
        final storageDestination = find.byKey(
          const ValueKey('workspace-destination-3'),
        );
        await tester.ensureVisible(storageDestination);
        await tester.tap(storageDestination);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Хранилище и работа ПК'),
          300,
          scrollable: find
              .descendant(
                of: find.byKey(const PageStorageKey('companion-3')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(find.text('Хранилище и работа ПК'));
        await tester.pumpAndSettle();
      }

      try {
        await tester.runAsync(storage.initialize);
        await show();
        expect(find.text('Использовать предложенную папку'), findsOneWidget);
        await frame('initial-setup');
        await tester.tap(find.text('Использовать предложенную папку'));
        await tester.pumpAndSettle();
        expect(storage.value.storeId, isNotNull);
        await tester.scrollUntilVisible(
          find.byType(TextFormField).first,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).first, '2048');
        await tester.enterText(find.byType(TextFormField).at(1), '64');
        await tester.scrollUntilVisible(
          find.text('Сохранить настройки'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Сохранить настройки'));
        await tester.pumpAndSettle();
        expect(storage.value.limits.quotaBytes, 2048 * mebibyte);
        await frame('configured-options');
        await tester.scrollUntilVisible(
          find.text('Очистить завершённые рабочие файлы'),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await frame('lifecycle-and-cleanup');
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(storage.close);
        final old = storage.value.root;
        Directory(old).renameSync('${root.path}/detached');
        storage = make(root);
        await tester.runAsync(storage.initialize);
        await show();
        expect(storage.error, isNotNull);
        expect(Directory(old).existsSync(), isFalse);
        await frame('missing-root');
        await tester.pumpWidget(const SizedBox());
      } finally {
        await storage.close();
        // Keep only named screenshots as evidence; this directory contains synthetic data.
        if (root.resolveSymbolicLinksSync() != owned) {
          throw StateError('Fixture path changed');
        }
        debugPrint('BLOCK2_ARTIFACT_ROOT ${root.path}');
      }
    },
    skip: !Platform.isWindows,
  );
}
