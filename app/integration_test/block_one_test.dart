import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_server.dart';
import 'package:smart_compressor/device_identity_dialogs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/selection_thumbnail_view.dart';
import 'package:smart_compressor/selection_thumbnails.dart';

import 'selection_thumbnail_test.dart' as native;
import 'support/jpeg_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  native.main();

  testWidgets(
    'real Windows TLS pairing retains names and comparison ID across restart and revoke',
    (tester) async {
      await tester.runAsync(() async {
        final root = Directory.systemTemp.createTempSync('sc-block1-trust-');
        final worker =
            '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
        var server = CompanionServer(root: root, worker: worker);
        CompanionClient? client;
        try {
          await server.renameComputer('Рабочий ПК');
          await server.start(InternetAddress.loopbackIPv4);
          final invitation = CompanionInvitation.parse(server.invite());
          expect(invitation.peer.computerName, 'Рабочий ПК');
          final peer = invitation.peer.withPhoneName('Телефон Анны');
          expect(server.certificateDigest, peer.pin);
          client = CompanionClient(peer);
          await client.pair(invitation.code);
          expect(server.phoneName, 'Телефон Анны');
          expect(server.pairingId, peer.pairingId);
          await client.capabilities();
          client.close();
          client = null;
          await server.close();
          server = CompanionServer(root: root, worker: worker);
          await server.start(InternetAddress.loopbackIPv4);
          expect(server.computerName, 'Рабочий ПК');
          expect(server.phoneName, 'Телефон Анны');
          expect(server.pairingId, peer.pairingId);
          final moved = peer.withAddress(server.address!.authority);
          client = CompanionClient(moved);
          await client.capabilities();
          client.close();
          final invalid = CompanionClient(
            CompanionPeer(
              moved.address,
              '0' * 64,
              moved.token,
              computerName: moved.computerName,
              phoneName: moved.phoneName,
            ),
          );
          try {
            await expectLater(
              invalid.capabilities(),
              throwsA(isA<CompanionError>()),
            );
          } finally {
            invalid.close();
          }
          await server.revoke();
          expect(server.phoneName, isNull);
          expect(server.pairingId, isNull);
          await server.start(InternetAddress.loopbackIPv4);
          client = CompanionClient(peer.withAddress(server.address!.authority));
          await expectLater(
            client.capabilities(),
            throwsA(
              isA<CompanionError>().having(
                (e) => e.code,
                'code',
                'unauthorized',
              ),
            ),
          );
        } finally {
          client?.close();
          await server.close();
          root.deleteSync(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );

  for (final state in ['ready', 'missing', 'loading']) {
    testWidgets('native renderer selection and trust state $state', (
      tester,
    ) async {
      final boundary = GlobalKey();
      final store = SelectionThumbnails(
        load: (_, _) async =>
            state == 'ready' ? base64Decode(jpegQuadrantsBase64) : null,
      );
      final id = 'a' * 32, hash = 'b' * 64;
      final peer = CompanionPeer(
        Uri.parse('https://192.168.100.200:43851'),
        hash,
        'c' * 43,
        computerName: 'Рабочий компьютер Анны',
        phoneName: 'Телефон Анны',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(2)),
            child: child!,
          ),
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(15),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectionThumbnailView(
                        store: store,
                        id: id,
                        name: 'Длинное имя исходного фото.jpg',
                        mime: 'image/jpeg',
                        digest: state == 'loading' ? null : hash,
                        regenerate: state == 'missing'
                            ? () async => base64Decode(jpegQuadrantsBase64)
                            : null,
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Длинное имя исходного фото.jpg\nГотов к выбору профиля',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  DeviceIdentityDetails(
                    computerName: peer.computerName,
                    phoneName: peer.phoneName,
                    address: peer.address.authority,
                    certificateDigest: peer.pin,
                    pairingId: peer.pairingId,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (state == 'ready') expect(find.byType(Image), findsOneWidget);
      if (state == 'missing') {
        expect(find.byIcon(Icons.refresh), findsOneWidget);
      }
      expect(find.text('Отпечаток ПК'), findsOneWidget);
      expect(find.text('Код сопряжения'), findsOneWidget);
      expect(tester.takeException(), isNull);
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final dir = Directory.systemTemp.createTempSync('sc-block1-frame-');
        final file = File(
          '${dir.path}/${Platform.isAndroid ? 'android' : 'windows'}-$state.png',
        );
        await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
        // The path is an artifact marker in the integration runner log.
        debugPrint('BLOCK1_SCREENSHOT ${file.path}');
      } finally {
        image.dispose();
      }
      await tester.pumpWidget(const SizedBox());
      store.dispose();
    });
  }
}
