import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/destination_dialog.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/sha256.dart';

import 'jpeg_stream_test.dart' as jpeg;
import 'support/thumbnail_video_fixture.dart';
import 'support/workspace_ready.dart';

const channel = MethodChannel('smartcompressor/media');

class PublicationFixture {
  PublicationFixture(
    this.root,
    this.id,
    this.attempt,
    this.bytes,
    this.staged,
    this.encoded,
    this.mime,
  );
  final String root, id, attempt, mime;
  final List<int> bytes;
  final Map<String, Object?> staged, encoded;
  GalleryDestination target(String album) => GalleryDestination(
    parent: mime == 'image/jpeg' ? 'Pictures' : 'Movies',
    album: album,
  );
  Map<String, Object?> request(GalleryDestination destination) => {
    'id': id,
    'attempt': attempt,
    'mime': mime,
    'displayName': mime == 'image/jpeg' ? 'Recovery.jpg' : 'Recovery.mp4',
    'destination': destination.toJson(),
  };
  File get output => File(
    '$root/media/$id/result-$attempt.${mime == 'image/jpeg' ? 'jpg' : 'mp4'}',
  );
  File get ledger => File('$root/media/$id/publication-$attempt.json');
  Future<String> reserve(GalleryDestination target) => channel
      .invokeMethod<String>('reservePublication', {
        ...request(target),
        'allowCreate': true,
      })
      .then((v) => v!);
  Future<Map<String, Object?>> publish(GalleryDestination target, String uri) =>
      channel
          .invokeMapMethod<String, Object?>('publish', {
            ...request(target),
            'publicationUri': uri,
            'resultSha256': encoded['sha256'],
          })
          .then((v) => v!);
  Future<Map<String, Object?>> change(
    String operation,
    GalleryDestination old,
    GalleryDestination next, {
    String? uri,
    bool checkSource = false,
  }) => channel
      .invokeMapMethod<String, Object?>('changePublicationDestination', {
        ...request(old),
        'operation': operation,
        'nextDestination': next.toJson(),
        'publicationUri': uri,
        'resultSha256': encoded['sha256'],
        if (checkSource)
          'verifyPrepared': {
            'sourceSha256': staged['sha256'],
            'countFrames': false,
            'keepPhotoMetadata': false,
          },
      })
      .then((v) => v!);
  Future<bool> present(String uri) async {
    try {
      return await channel.invokeMethod<bool>('matches', {
            'uri': uri,
            'sha256': encoded['sha256'],
          }) ==
          true;
    } on PlatformException {
      return false;
    }
  }
}

Future<void> fixture(
  Future<void> Function(PublicationFixture) body, {
  bool video = false,
}) async {
  final root = (await channel.invokeMethod<String>('storageRoot'))!;
  final id = jpeg.identifier(), attempt = jpeg.identifier();
  final dir = Directory('$root/media/fixture-$id')..createSync(recursive: true);
  final extension = video ? 'mp4' : 'jpg';
  final bytes = video
      ? base64Decode(thumbnailVideoFixtures[0]!)
      : jpeg.orientedJpeg(6);
  final input = File('${dir.path}/input.$extension')
    ..writeAsBytesSync(bytes, flush: true);
  try {
    final staged = (await channel.invokeMapMethod<String, Object?>('stage', {
      'id': id,
      'uri': Uri(
        scheme: 'content',
        host: 'com.example.smart_compressor.media',
        path: '/working_media/fixture-$id/input.$extension',
      ).toString(),
    }))!;
    final Map<String, Object?> encoded;
    if (video) {
      final paths = (await channel.invokeMapMethod<String, Object?>(
        'remotePaths',
        {
          'id': id,
          'attempt': attempt,
          'sourceSha256': staged['sha256'],
          'bytes': bytes.length,
          'resultSha256': Sha256.of(bytes),
        },
      ))!;
      File(paths['scratch'] as String).writeAsBytesSync(bytes, flush: true);
      encoded = (await channel.invokeMapMethod<String, Object?>(
        'verifyReturn',
        {
          'id': id,
          'attempt': attempt,
          'sourceSha256': staged['sha256'],
          'resultSha256': Sha256.of(bytes),
          'bytes': bytes.length,
        },
      ))!;
    } else {
      encoded = (await channel.invokeMapMethod<String, Object?>('encode', {
        'id': id,
        'attempt': attempt,
        'sourceSha256': staged['sha256'],
        'compact': true,
        'keepPhotoMetadata': false,
      }))!;
    }
    await body(
      PublicationFixture(
        root,
        id,
        attempt,
        bytes,
        staged,
        encoded,
        video ? 'video/mp4' : 'image/jpeg',
      ),
    );
    expect(Sha256.of(input.readAsBytesSync()), Sha256.of(bytes));
  } finally {
    await channel.invokeMethod<void>('release', {'id': id});
    input.deleteSync();
    dir.deleteSync();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('cancel a queued retry while the head uses the Android encoder', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = (await channel.invokeMethod<String>('storageRoot'))!;
      final store = await Directory.systemTemp.createTemp('sc-queue-test-');
      final fixture = Directory('$root/media/fixture-${jpeg.identifier()}')
        ..createSync(recursive: true);
      final bytes = jpeg.orientedJpeg(6);
      Map<String, Object?> source(String name) {
        File('${fixture.path}/$name').writeAsBytesSync(bytes);
        return {
          'uri':
              'content://com.example.smart_compressor.media'
              '/working_media/${fixture.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}/$name',
          'name': name,
          'mime': 'image/jpeg',
          'bytes': bytes.length,
        };
      }

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const codec = StandardMethodCodec();
      final reachedEncoder = Completer<void>();
      final encodeHead = Completer<void>();
      final encoded = <Object?>[];
      Map<Object?, Object?>? nativeResult;
      final jobs = LocalJobs();
      final ids = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'storageRoot') return store.path;
        if (call.method == 'encode') {
          final id = (call.arguments as Map)['id'];
          encoded.add(id);
          if (encoded.length == 1) {
            throw PlatformException(code: 'encode_failed');
          }
          if (!reachedEncoder.isCompleted) reachedEncoder.complete();
          await encodeHead.future;
        }
        final reply = await messenger.delegate.send(
          channel.name,
          codec.encodeMethodCall(call),
        );
        if (reply == null) throw MissingPluginException();
        final result = codec.decodeEnvelope(reply);
        if (call.method == 'encode') {
          nativeResult = result as Map<Object?, Object?>;
        }
        return result;
      });
      Future<void> start({bool wait = true}) => jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: true,
        waitForCompletion: wait,
      );
      Future<void> finishHead() async {
        if (!encodeHead.isCompleted) encodeHead.complete();
        for (var i = 0; i < 500 && jobs.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      try {
        await jobs.initialize();
        await jobs.selectResolvedCatalog([source('Retry.jpg')]);
        ids.add(jobs.items.single.id);
        await start();
        final failed = jobs.items.single;
        expect(failed.phase, LocalPhase.failed);
        expect(failed.attempt, isNotNull);

        await jobs.selectResolvedCatalog([source('Head.jpg')]);
        final head = jobs.items.last.id;
        ids.add(head);
        await start(wait: false);
        await reachedEncoder.future.timeout(const Duration(seconds: 15));
        await jobs.retry(failed, waitForCompletion: false);
        expect(jobs.items.first.phase, LocalPhase.queued);
        await jobs.cancelItem(jobs.items.first);
        expect(jobs.items.first.phase, LocalPhase.cancelled);
        expect(jobs.activeId, head);
        await finishHead();
        expect(jobs.busy, isFalse);
        expect(encoded, ids);
        expect(
          jobs.items.last.phase,
          isIn([LocalPhase.review, LocalPhase.saved]),
        );
        expect(jobs.items.last.data['resultSha256'], nativeResult?['sha256']);
        expect(nativeResult?['sha256'], matches(r'^[0-9a-f]{64}$'));
      } finally {
        await finishHead();
        jobs.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        for (final id in ids) {
          await channel.invokeMethod<void>('release', {'id': id});
        }
        await fixture.delete(recursive: true);
        await store.delete(recursive: true);
      }
    });
  }, skip: !Platform.isAndroid);

  for (final video in [false, true]) {
    testWidgets(
      'native hidden ${video ? 'returned MP4' : 'JPEG'} changes destination without changing prepared bytes',
      (tester) async {
        await tester.runAsync(
          () => fixture((f) async {
            final old = f.target('SC3_Old_${f.id}'),
                next = f.target('SC3_New_${f.id}');
            final uri = await f.reserve(old),
                before = Sha256.of(f.output.readAsBytesSync()),
                op = jpeg.identifier();
            expect(
              (await f.change(op, old, next, uri: uri))['status'],
              'changed',
            );
            expect(Sha256.of(f.output.readAsBytesSync()), before);
            final saved = await f.reserve(next);
            expect(saved, isNot(uri));
            expect((await f.publish(next, saved))['location'], next.relative);
            expect(await f.present(saved), isTrue);
            expect(await f.present(uri), isFalse);
            expect(await f.reserve(next), saved);
          }, video: video),
        );
      },
      skip: !Platform.isAndroid,
    );
  }

  testWidgets('already visible copy is adopted in its real location', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture((f) async {
        final old = f.target('SC3_Visible_${f.id}'),
            next = f.target('SC3_Unused_${f.id}');
        final uri = await f.reserve(old);
        await f.publish(old, uri);
        final result = await f.change(jpeg.identifier(), old, next, uri: uri);
        expect(result['status'], 'published');
        expect(result['uri'], uri);
        expect(result['location'], old.relative);
        expect(await f.reserve(old), uri);
        expect(await f.present(uri), isTrue);
      }),
    );
  }, skip: !Platform.isAndroid);

  testWidgets(
    'known unallocated missing volume can be replaced; unknown legacy outcome stays blocked',
    (tester) async {
      await tester.runAsync(
        () => fixture((f) async {
          final old = GalleryDestination(
            volume: 'missing-sc3-volume',
            parent: 'Pictures',
            album: 'SC3_Absent',
          );
          final next = f.target('SC3_Available_${f.id}');
          await expectLater(
            f.reserve(old),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'destination_unavailable',
              ),
            ),
          );
          expect(jsonDecode(f.ledger.readAsStringSync())['phase'], 'idle');
          expect(
            (await f.change(jpeg.identifier(), old, next))['status'],
            'changed',
          );
          final uri = await f.reserve(next);
          await f.publish(next, uri);
          expect(await f.present(uri), isTrue);
        }),
      );
      await tester.runAsync(
        () => fixture((f) async {
          f.ledger.deleteSync();
          final old = GalleryDestination(
            volume: 'missing-sc3-volume',
            parent: 'Pictures',
            album: 'SC3_Unknown',
          );
          final next = f.target('SC3_Blocked_${f.id}');
          await expectLater(
            f.change(jpeg.identifier(), old, next),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'destination_unavailable',
              ),
            ),
          );
          expect(jsonDecode(f.ledger.readAsStringSync())['phase'], 'unknown');
          expect(Sha256.of(f.output.readAsBytesSync()), f.encoded['sha256']);
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets('replay after hidden-row retirement reuses one new reservation', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture((f) async {
        final old = f.target('SC3_CrashOld_${f.id}'),
            next = f.target('SC3_CrashNew_${f.id}');
        final uri = await f.reserve(old),
            previous = f.ledger.readAsBytesSync(),
            op = jpeg.identifier();
        await f.change(op, old, next, uri: uri);
        final marker = File(
          '${f.root}/media/${f.id}/publication-move-${f.attempt}-$op.json',
        );
        final state = jsonDecode(marker.readAsStringSync()) as Map;
        // Reachable crash boundary: old row deleted, next atomic step not committed yet.
        f.ledger.writeAsBytesSync(previous, flush: true);
        state['step'] = 'prepared';
        marker.writeAsStringSync(jsonEncode(state), flush: true);
        expect((await f.change(op, old, next, uri: uri))['status'], 'changed');
        final saved = await f.reserve(next);
        expect((await f.change(op, old, next, uri: uri))['status'], 'changed');
        expect(await f.reserve(next), saved);
        await f.publish(next, saved);
        expect(await f.present(saved), isTrue);
        expect(await f.present(uri), isFalse);
      }),
    );
  }, skip: !Platform.isAndroid);

  testWidgets(
    'cancel remains possible if the prepared file disappeared during a failed move',
    (tester) async {
      await tester.runAsync(
        () => fixture((f) async {
          final old = f.target('SC3_Cancel_${f.id}'),
              next = f.target('SC3_CancelNew_${f.id}');
          final uri = await f.reserve(old), op = jpeg.identifier();
          f.output.deleteSync();
          await expectLater(
            f.change(op, old, next, uri: uri),
            throwsA(isA<PlatformException>()),
          );
          await channel.invokeMethod<void>('cancelPublication', {
            'id': f.id,
            'attempt': f.attempt,
          });
          await expectLater(
            f.change(op, old, next, uri: uri),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'publication_cancelled',
              ),
            ),
          );
          expect(await f.present(uri), isFalse);
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets('bounded invalid reservation journal is never treated as fresh', (
    tester,
  ) async {
    await tester.runAsync(
      () => fixture((f) async {
        f.ledger.writeAsStringSync('x' * (16384 + 1), flush: true);
        await expectLater(
          f.reserve(f.target('SC3_Invalid_${f.id}')),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'publication_conflict',
            ),
          ),
        );
        expect(Sha256.of(f.output.readAsBytesSync()), f.encoded['sha256']);
      }),
    );
  }, skip: !Platform.isAndroid);

  testWidgets(
    'Android queue changes a failed publication through the real destination dialog',
    (tester) async {
      String? originalUri;
      await tester.runAsync(
        () => fixture((f) async {
          final target = f.target('SC3_Original_${f.id}');
          final uri = await f.reserve(target);
          await f.publish(target, uri);
          originalUri = uri;
        }),
      );
      final root = (await channel.invokeMethod<String>('storageRoot'))!;
      final id = jpeg.identifier(), attempt = jpeg.identifier();
      final journal = File('$root/jobs.jsonl');
      final previous = journal.existsSync() ? journal.readAsBytesSync() : null;
      final old = GalleryDestination(
        parent: 'Pictures',
        album: 'SC3_UI_Old_$id',
      );
      final next = GalleryDestination(parent: 'DCIM', album: 'SC3_UI_New_$id');
      late Map<String, Object?> staged, encoded;
      late String hidden;
      final boundary = GlobalKey();
      try {
        await tester.runAsync(() async {
          staged = (await channel.invokeMapMethod<String, Object?>('stage', {
            'id': id,
            'uri': originalUri,
          }))!;
          encoded = (await channel.invokeMapMethod<String, Object?>('encode', {
            'id': id,
            'attempt': attempt,
            'sourceSha256': staged['sha256'],
            'compact': true,
            'keepPhotoMetadata': false,
          }))!;
          hidden = (await channel.invokeMethod<String>('reservePublication', {
            'id': id,
            'attempt': attempt,
            'mime': 'image/jpeg',
            'displayName': 'Прерванное сохранение.jpg',
            'destination': old.toJson(),
            'allowCreate': true,
          }))!;
          journal.writeAsStringSync(
            '${jsonEncode({'id': id, 'attempt': attempt, 'uri': originalUri, 'name': 'Прерванное сохранение.jpg', 'mime': 'image/jpeg', 'phase': 'failed', 'failedAt': 'publishing', 'error': 'Запись была прервана', 'errorCode': 'publish_failed', 'sourceSha256': staged['sha256'], 'sourceBytes': staged['bytes'], 'resultSha256': encoded['sha256'], 'outputBytes': encoded['bytes'], 'publicationValidation': 2, 'publicationUri': hidden, 'publicationManaged': true, 'destination': old.toJson()})}\n',
            flush: true,
          );
        });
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
            home: const LocalWorkspace(),
          ),
        );
        await waitForWorkspaceReady(tester);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
        await tester.pumpAndSettle();
        final failedJobs = find.byKey(const Key('jobs-failed'));
        final jobsList = find.descendant(
          of: find.byKey(const PageStorageKey('workspace-1')),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(failedJobs, 120, scrollable: jobsList);
        await tester.ensureVisible(failedJobs);
        await tester.pumpAndSettle();
        await tester.tap(failedJobs.hitTestable());
        await tester.pumpAndSettle();
        expect(find.text('Удалить оригинал…'), findsNothing);
        // A built card action can still be below the viewport, behind the
        // persistent navigation. Scroll until its actual tap target is exposed.
        final changeDestination = find.byKey(
          ValueKey('change-destination-$id'),
        );
        for (
          var step = 0;
          step < 30 && changeDestination.hitTestable().evaluate().isEmpty;
          step++
        ) {
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -150),
          );
          await tester.pumpAndSettle();
        }
        expect(changeDestination.hitTestable(), findsOneWidget);
        await tester.tap(changeDestination.hitTestable());
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('destination-album')),
          next.album,
        );
        // Keep Pictures, using the selected album to exercise the actual native publication.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('save-destination')));
        List<Map> currentRecords() => journal
            .readAsLinesSync()
            .map((s) => jsonDecode(s) as Map)
            .where((j) => j['id'] == id)
            .toList();
        final recordsBeforeSave = currentRecords().length;
        await tester.tap(find.byKey(const Key('save-destination')));
        await tester.pumpAndSettle();
        // Settled animations do not mean that checkDestination or native
        // publication has completed. The initial record is already failed;
        // require a new terminal record before checking the real outcome.
        final waiting = Stopwatch()..start();
        var records = currentRecords();
        while ((records.length <= recordsBeforeSave ||
                !{'saved', 'failed'}.contains(records.last['phase'])) &&
            waiting.elapsed < const Duration(seconds: 45)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          records = currentRecords();
        }
        final saved = records.last;
        expect(saved['phase'], 'saved', reason: jsonEncode(records));
        expect(saved['attempt'], attempt);
        expect(saved['resultSha256'], encoded['sha256']);
        expect((saved['destination'] as Map)['album'], next.album);
        expect(saved['destinationChange'], isNull);
        expect(
          await channel.invokeMethod<bool>('matches', {
            'uri': saved['savedUri'],
            'sha256': encoded['sha256'],
          }),
          isTrue,
        );
        expect(
          await channel.invokeMethod<bool>('matches', {
            'uri': originalUri,
            'sha256': staged['sha256'],
          }),
          isTrue,
        );
        final image =
            await (boundary.currentContext!.findRenderObject()
                    as RenderRepaintBoundary)
                .toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final frame = File('${Directory.systemTemp.path}/sc3-queue-$id.png');
          frame.writeAsBytesSync(bytes!.buffer.asUint8List(), flush: true);
          debugPrint('BLOCK3_SCREENSHOT ${frame.path}');
        } finally {
          image.dispose();
        }
        debugPrint('BLOCK3_RESULT ${jsonEncode(saved)}');
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await channel.invokeMethod<void>('release', {'id': id});
        if (previous == null) {
          if (journal.existsSync()) journal.deleteSync();
        } else {
          journal.writeAsBytesSync(previous, flush: true);
        }
      }
    },
    skip: !Platform.isAndroid,
  );

  testWidgets(
    'Windows renderer displays the existing-copy destination dialog',
    (tester) async {
      final boundary = GlobalKey();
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
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showGalleryDestination(
                  context,
                  current: GalleryDestination.photos,
                  mime: 'image/jpeg',
                  changingAttempt: true,
                  loadVolumes: () async => [
                    {'id': 'external_primary', 'name': 'Устройство'},
                  ],
                ),
                child: const Text('Изменить место'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Изменить место'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Меняем место только'), findsOneWidget);
      final image =
          await (boundary.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final file = File(
          '${Directory.systemTemp.path}/sc3-windows-${jpeg.identifier()}.png',
        );
        file.writeAsBytesSync(bytes!.buffer.asUint8List(), flush: true);
        debugPrint('BLOCK3_SCREENSHOT ${file.path}');
      } finally {
        image.dispose();
      }
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'legacy publication source recovery keeps the prepared codec attempt',
    (tester) async {
      await tester.runAsync(
        () => fixture((f) async {
          final old = f.target('SC3_SourceOld_${f.id}'),
              next = f.target('SC3_SourceNew_${f.id}');
          final uri = await f.reserve(old), operation = jpeg.identifier();
          File('${f.root}/media/${f.id}/original').deleteSync();
          await expectLater(
            f.change(operation, old, next, uri: uri, checkSource: true),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'source_changed',
              ),
            ),
          );
          expect(await f.reserve(old), uri);
          final source = Uri(
            scheme: 'content',
            host: 'com.example.smart_compressor.media',
            path: '/working_media/fixture-${f.id}/input.jpg',
          ).toString();
          await expectLater(
            channel.invokeMethod<Object?>('stage', {
              'id': f.id,
              'uri': source,
              'expectedDigest': '0' * 64,
            }),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'source_mismatch',
              ),
            ),
          );
          await channel.invokeMethod<Object?>('stage', {
            'id': f.id,
            'uri': source,
            'expectedDigest': f.staged['sha256'],
          });
          expect(
            (await f.change(
              operation,
              old,
              next,
              uri: uri,
              checkSource: true,
            ))['status'],
            'changed',
          );
          expect(Sha256.of(f.output.readAsBytesSync()), f.encoded['sha256']);
          final saved = await f.reserve(next);
          await f.publish(next, saved);
          expect(await f.present(saved), isTrue);
        }),
      );
    },
    skip: !Platform.isAndroid,
  );

  testWidgets('a removed direct source is reported as source_missing', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = (await channel.invokeMethod<String>('storageRoot'))!;
      final id = jpeg.identifier();
      final fixture = Directory('$root/media/fixture-$id')
        ..createSync(recursive: true);
      final input = File('${fixture.path}/input.jpg')
        ..writeAsBytesSync(jpeg.orientedJpeg(6), flush: true);
      final uri =
          'content://com.example.smart_compressor.media'
          '/working_media/fixture-$id/input.jpg';
      try {
        final source = await channel.invokeMapMethod<String, Object?>(
          'prepareMetadata',
          {'id': id, 'uri': uri},
        );
        expect(source?['requiresWorkingCopy'], isFalse);
        input.deleteSync();
        await expectLater(
          channel.invokeMethod<void>('prepareUse', {'id': id, 'copy': false}),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'source_missing',
            ),
          ),
        );
      } finally {
        await channel.invokeMethod<void>('release', {'id': id});
        fixture.deleteSync(recursive: true);
      }
    });
  }, skip: !Platform.isAndroid);

  testWidgets(
    'prepare pending destination intent for cold restart of the normal app',
    (tester) async {
      await tester.runAsync(() async {
        String? source;
        await fixture((f) async {
          final destination = f.target('SC3_ColdSource_${f.id}');
          source = await f.reserve(destination);
          await f.publish(destination, source!);
        });
        final root = (await channel.invokeMethod<String>('storageRoot'))!;
        final id = jpeg.identifier(),
            attempt = jpeg.identifier(),
            operation = jpeg.identifier();
        final old = GalleryDestination(
          parent: 'Pictures',
          album: 'SC3_ColdOld_$id',
        );
        final next = GalleryDestination(
          parent: 'Pictures',
          album: 'SC3_ColdNew_$id',
        );
        final staged = (await channel.invokeMapMethod<String, Object?>(
          'stage',
          {'id': id, 'uri': source},
        ))!;
        final encoded = (await channel.invokeMapMethod<String, Object?>(
          'encode',
          {
            'id': id,
            'attempt': attempt,
            'sourceSha256': staged['sha256'],
            'compact': true,
            'keepPhotoMetadata': false,
          },
        ))!;
        final request = {
          'id': id,
          'attempt': attempt,
          'mime': 'image/jpeg',
          'displayName': 'Холодное восстановление.jpg',
          'destination': old.toJson(),
        };
        final hidden = await channel.invokeMethod<String>(
          'reservePublication',
          {...request, 'allowCreate': true},
        );
        final journal = File('$root/jobs.jsonl');
        final before = File('$root/sc3-before-restart.jsonl');
        before.writeAsBytesSync(
          journal.existsSync() ? journal.readAsBytesSync() : [],
          flush: true,
        );
        final pending = {
          'id': id,
          'attempt': attempt,
          'uri': source,
          'name': request['displayName'],
          'mime': 'image/jpeg',
          'phase': 'publishing',
          'sourceSha256': staged['sha256'],
          'sourceBytes': staged['bytes'],
          'resultSha256': encoded['sha256'],
          'outputBytes': encoded['bytes'],
          'publicationValidation': 2,
          'publicationUri': hidden,
          'publicationManaged': true,
          'destination': old.toJson(),
          'destinationChange': {
            'operation': operation,
            'destination': next.toJson(),
          },
        };
        journal.writeAsStringSync('${jsonEncode(pending)}\n', flush: true);
        final moved = await channel.invokeMapMethod<String, Object?>(
          'changePublicationDestination',
          {
            ...request,
            'operation': operation,
            'nextDestination': next.toJson(),
            'publicationUri': hidden,
            'resultSha256': encoded['sha256'],
          },
        );
        expect(moved!['status'], 'changed');
        // Deliberately leave the durable Dart intent before its completion record.
        debugPrint(
          'BLOCK3_COLD_READY ${jsonEncode({...pending, 'root': root, 'originalSha256': staged['sha256']})}',
        );
      });
    },
    skip: !Platform.isAndroid || !const bool.fromEnvironment('SC_COLD_PREPARE'),
  );
}
