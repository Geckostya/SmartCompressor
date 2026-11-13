import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart' as app;
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_server.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/workspace_ready.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('launches into the platform entry point', (tester) async {
    try {
      app.main();
      await tester.pumpAndSettle();
      if (Platform.isAndroid) {
        await waitForWorkspaceReady(tester);
        expect(find.text('Сжать фото и видео'), findsOneWidget);
        expect(find.text('Выбрать фото и видео'), findsOneWidget);
        // Probe the real serialized native channel before another test stages
        // a fixture. This must not race startup's readPeer operation.
        await const MethodChannel('smartcompressor/media')
            .invokeMethod<String>('readPeer');
      } else {
        expect(find.text('Спутник SmartCompressor'), findsOneWidget);
      }
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets(
    'cleared history frees capacity and preserves delivery and cancellation',
    (tester) async {
      await tester.runAsync(() async {
        final root = Directory.systemTemp.createTempSync('sc-capacity-test-');
        final ownedRoot = root.resolveSymbolicLinksSync();
        final worker =
            '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
        var server = CompanionServer(root: root, worker: worker);
        CompanionClient? client;
        final retained = File('${root.path}/${'0' * 32}/result.jpg');
        final retainedHash = Sha256.of([1, 2, 3]);
        final fresh = 'e' * 32;
        final cancelled = 'f' * 32;

        Map<String, dynamic> manifest(String id) => {
          'item': id,
          'attempt': id,
          'mime': 'image/jpeg',
          'profile': 'compact',
          'bytes': 5,
          'sha256': Sha256.of([1, 2, 3, 4, 5]),
          'keepPhotoMetadata': false,
        };

        try {
          await server.start(InternetAddress.loopbackIPv4);
          final invitation = CompanionInvitation.parse(server.invite());
          client = CompanionClient(invitation.peer);
          await client.pair(invitation.code);
          client.close();
          client = null;
          await server.close();

          // Seed terminal storage records. Only admission and retries use them.
          final owner = Sha256.of(ascii.encode(invitation.peer.token));
          final rows = StringBuffer();
          for (var i = 0; i < 2048; i++) {
            final id = i.toRadixString(16).padLeft(32, '0');
            rows.writeln(
              jsonEncode({
                'job': {
                  'id': id,
                  'owner': owner,
                  'bytes': 0,
                  'state': 'cancelled',
                  if (i == 0) ...{
                    ...manifest(id),
                    'state': 'delivered',
                    'resultBytes': 3,
                    'resultSha256': retainedHash,
                    'publication': id,
                  },
                },
              }),
            );
          }
          retained.createSync(recursive: true);
          retained.writeAsBytesSync([1, 2, 3]);
          File('${root.path}/journal.jsonl').writeAsStringSync(
            rows.toString(),
            mode: FileMode.append,
            flush: true,
          );
          server = CompanionServer(root: root, worker: worker);
          await server.start(InternetAddress.loopbackIPv4);
          client = CompanionClient(
            invitation.peer.withAddress(server.address!.authority),
          );
          await expectLater(
            client.prepare(fresh, manifest(fresh)),
            throwsA(
              isA<CompanionError>().having(
                (error) => error.code,
                'code',
                'companion_quota',
              ),
            ),
          );

          server.clearHistory(server.clearableHistory);
          expect(server.jobs, hasLength(2048));
          expect(server.visibleJobs.single['retainedBytes'], 3);
          expect(retained.readAsBytesSync(), [1, 2, 3]);
          expect(
            await client.prepare(fresh, manifest(fresh)),
            containsPair('state', 'awaiting_input'),
          );
          expect(
            await client.cancel(cancelled),
            containsPair('state', 'cancelled'),
          );
          expect(
            await client.prepare(cancelled, manifest(cancelled)),
            containsPair('state', 'cancelled'),
          );

          final receipt = {
            'item': '0' * 32,
            'attempt': '0' * 32,
            'publication': '0' * 32,
            'bytes': 3,
            'sha256': retainedHash,
          };
          server.clearResult('0' * 32);
          client.close();
          client = null;
          await server.close();
          server = CompanionServer(root: root, worker: worker);
          await server.start(InternetAddress.loopbackIPv4);
          client = CompanionClient(
            invitation.peer.withAddress(server.address!.authority),
          );
          expect(
            await client.receipt('0' * 32, receipt),
            containsPair('state', 'delivered'),
          );
          expect(
            await client.status(fresh),
            containsPair('state', 'awaiting_input'),
          );
          expect(
            await server.cancelJob(fresh),
            containsPair('state', 'cancelled'),
          );
          expect(
            await client.status(fresh),
            containsPair('state', 'cancelled'),
          );
          expect(
            await client.status(cancelled),
            containsPair('state', 'cancelled'),
          );
          expect(server.jobs, hasLength(2050));
          expect(retained.existsSync(), isFalse);
        } finally {
          client?.close();
          await server.close();
          if (root.resolveSymbolicLinksSync() != ownedRoot) {
            throw StateError('Test storage path changed');
          }
          root.deleteSync(recursive: true);
        }
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets('a matching late receipt reconciles a cancelled prepared result', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = Directory.systemTemp.createTempSync('sc-late-receipt-');
      final ownedRoot = root.resolveSymbolicLinksSync();
      final worker =
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
      var server = CompanionServer(root: root, worker: worker);
      CompanionClient? client;
      final ready = 'a' * 32;
      final unfinished = 'b' * 32;
      final digest = Sha256.of([1, 2, 3]);
      final result = File('${root.path}/$ready/result.jpg');

      Map<String, Object?> receipt(String id) => {
        'item': id,
        'attempt': id,
        'publication': id,
        'bytes': 3,
        'sha256': digest,
      };

      try {
        await server.start(InternetAddress.loopbackIPv4);
        final invitation = CompanionInvitation.parse(server.invite());
        client = CompanionClient(invitation.peer);
        await client.pair(invitation.code);
        client.close();
        client = null;
        await server.close();

        final owner = Sha256.of(ascii.encode(invitation.peer.token));
        final rows = [
          for (final id in [ready, unfinished])
            jsonEncode({
              'job': {
                'id': id,
                'owner': owner,
                'item': id,
                'attempt': id,
                'mime': 'image/jpeg',
                'profile': 'compact',
                'bytes': 5,
                'sha256': Sha256.of([1, 2, 3, 4, 5]),
                'state': id == ready ? 'ready' : 'awaiting_input',
                if (id == ready) ...{'resultBytes': 3, 'resultSha256': digest},
              },
            }),
        ];
        result.createSync(recursive: true);
        result.writeAsBytesSync([1, 2, 3]);
        File('${root.path}/journal.jsonl').writeAsStringSync(
          '${rows.join('\n')}\n',
          mode: FileMode.append,
          flush: true,
        );
        server = CompanionServer(root: root, worker: worker);
        await server.start(InternetAddress.loopbackIPv4);
        client = CompanionClient(
          invitation.peer.withAddress(server.address!.authority),
        );
        expect(await client.cancel(ready), containsPair('state', 'cancelled'));
        expect(result.existsSync(), isFalse);
        expect(
          await client.receipt(ready, receipt(ready)),
          containsPair('state', 'delivered'),
        );
        expect(
          server.jobs.singleWhere((job) => job['id'] == ready)['retainedBytes'],
          0,
        );
        // A tiny pending input reserves the advertised output floor, rather
        // than the new global maximum of 4 GiB for every small job.
        expect(server.reservedBytes, 256 * 1024 * 1024 + 5);
        expect(
          await client.receipt(ready, receipt(ready)),
          containsPair('resultCleared', true),
        );

        await client.cancel(unfinished);
        expect(server.reservedBytes, 0);
        for (final invalid in [
          {...receipt(unfinished), 'bytes': null, 'sha256': null},
          receipt(unfinished),
          {...receipt(ready), 'sha256': '0' * 64},
          {...receipt(ready), 'publication': unfinished},
        ]) {
          final id = invalid['item'] as String;
          await expectLater(
            client.receipt(id, invalid),
            throwsA(
              isA<CompanionError>().having(
                (error) => error.code,
                'code',
                'receipt_mismatch',
              ),
            ),
          );
        }

        client.close();
        client = null;
        await server.close();
        server = CompanionServer(root: root, worker: worker);
        await server.start(InternetAddress.loopbackIPv4);
        client = CompanionClient(
          invitation.peer.withAddress(server.address!.authority),
        );
        expect(
          await client.receipt(ready, receipt(ready)),
          containsPair('state', 'delivered'),
        );
        expect(
          await client.status(unfinished),
          containsPair('state', 'cancelled'),
        );
        expect(result.existsSync(), isFalse);
      } finally {
        client?.close();
        await server.close();
        if (root.resolveSymbolicLinksSync() != ownedRoot) {
          throw StateError('Test storage path changed');
        }
        root.deleteSync(recursive: true);
      }
    });
  }, skip: !Platform.isWindows);

  testWidgets('Windows cancels an active return before the phone resumes', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = Directory.systemTemp.createTempSync(
        'sc-local-return-cancel-',
      );
      final ownedRoot = root.resolveSymbolicLinksSync();
      final worker =
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
      var server = CompanionServer(root: root, worker: worker);
      CompanionClient? client;
      HttpClient? download;
      StreamIterator<List<int>>? received;
      final id = 'c' * 32;
      final result = File('${root.path}/$id/result.mp4');

      try {
        await server.start(InternetAddress.loopbackIPv4);
        final invitation = CompanionInvitation.parse(server.invite());
        client = CompanionClient(invitation.peer);
        await client.pair(invitation.code);
        client.close();
        client = null;
        await server.close();

        // Prepared transport fixture; media encoding has its own real-file probes.
        result.createSync(recursive: true);
        final output = result.openSync(mode: FileMode.write);
        final chunk = List<int>.filled(64 * 1024, 7);
        final hash = Sha256();
        try {
          for (var index = 0; index < 512; index++) {
            output.writeFromSync(chunk);
            hash.add(chunk);
          }
          output.flushSync();
        } finally {
          output.closeSync();
        }
        final bytes = result.lengthSync();
        File('${root.path}/journal.jsonl').writeAsStringSync(
          '${jsonEncode({
            'job': {
              'id': id,
              'owner': Sha256.of(ascii.encode(invitation.peer.token)),
              'item': id,
              'attempt': id,
              'mime': 'video/mp4',
              'profile': 'compact',
              'bytes': 5,
              'sha256': Sha256.of([1, 2, 3, 4, 5]),
              'state': 'ready',
              'resultBytes': bytes,
              'resultSha256': hash.close(),
            },
          })}\n',
          mode: FileMode.append,
          flush: true,
        );
        server = CompanionServer(root: root, worker: worker);
        await server.start(InternetAddress.loopbackIPv4);
        final peer = invitation.peer.withAddress(server.address!.authority);
        download = HttpClient(
          context: SecurityContext(withTrustedRoots: false),
        );
        download.findProxy = (_) => 'DIRECT';
        download.badCertificateCallback = (certificate, host, port) =>
            host == peer.address.host &&
            port == peer.address.port &&
            Sha256.of(certificate.der) == peer.pin;
        final request = await download.getUrl(
          peer.address.resolve('/v1/jobs/$id/result'),
        );
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${peer.token}',
        );
        final response = await request.close();
        expect(response.statusCode, HttpStatus.ok);
        received = StreamIterator(response);
        expect(await received.moveNext(), isTrue);
        expect(received.current.length, lessThan(bytes));
        final returning = server.jobs.single;
        expect(returning['returning'], isTrue);
        expect(CompanionServer.canCancelJob(returning), isTrue);

        final cancelled = await server
            .cancelJob(id)
            .timeout(const Duration(seconds: 10));
        expect(cancelled['state'], 'cancelled');
        expect(result.existsSync(), isFalse);
        expect(server.reservedBytes, 0);
        expect(server.jobs.single['returning'], isNot(true));
        expect(server.hasActiveWork, isFalse);
        expect(await server.cancelJob(id), containsPair('state', 'cancelled'));

        download.close(force: true);
        await received.cancel();
        received = null;
        await server.close();
        server = CompanionServer(root: root, worker: worker);
        server.loadStorage();
        expect(server.jobs.single['state'], 'cancelled');
        expect(server.reservedBytes, 0);
      } finally {
        download?.close(force: true);
        await received?.cancel();
        client?.close();
        await server.close();
        if (root.resolveSymbolicLinksSync() != ownedRoot) {
          throw StateError('Test storage path changed');
        }
        root.deleteSync(recursive: true);
      }
    });
  }, skip: !Platform.isWindows);
}
