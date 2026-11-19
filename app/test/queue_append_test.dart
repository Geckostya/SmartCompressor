import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/local_jobs.dart';

import '../integration_test/support/paused_file.dart';

// Exercise request cancellation through real sockets without a TLS fixture.
// Pairing and certificate pinning are covered by the native companion tests.
class _LoopbackOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _LoopbackClient(super.createHttpClient(null));
}

class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.client);

  final HttpClient client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      client.openUrl(method, url.replace(scheme: 'http'));

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isSetter ? null : super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');
  const events = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late LocalJobs jobs;
  late List<String> picked;
  late Map<String, String> sources;
  late List<String> encoded;
  late Map<String, Completer<void>> gates;
  late List<List<String>> trash;
  late List<MethodCall> calls;
  CompanionPeer? peer;
  String? missingSource;
  var failMetadataOnce = false;
  var opened = 0;

  Future<void> waitFor(bool Function() condition) async {
    final watch = Stopwatch()..start();
    while (!condition()) {
      if (watch.elapsedMilliseconds > 4000) {
        fail('Queue did not reach expected state: ${jobs.error}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<void> launch(Set<String> ids) => jobs.start(
    photoCompact: false,
    videoCompact: false,
    keepPhotoMetadata: false,
    expectedReadyIds: ids,
    waitForCompletion: false,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sc-fifo-');
    picked = ['first'];
    sources = {};
    encoded = [];
    gates = {};
    trash = [];
    opened = 0;
    calls = [];
    peer = null;
    missingSource = null;
    failMetadataOnce = false;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final args = (call.arguments as Map?) ?? {};
      final id = args['id'] as String?;
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'readPeer':
          return peer == null ? null : jsonEncode(peer!.toJson());
        case 'beginForegroundWork':
        case 'extendForegroundWork':
          return true;
        case 'endForegroundWork':
        case 'checkDestination':
        case 'release':
        case 'closeSource':
          return null;
        case 'cancel':
          gates[id]?.complete();
          return null;
        case 'pick':
          return [
            for (final name in picked)
              {
                'uri': 'content://fixture/$name',
                'name': '$name.jpg',
                'mime': name.endsWith('.mp4') ? 'video/mp4' : 'image/jpeg',
                'bytes': 1000,
              },
          ];
        case 'catalogResolve':
          return [
            for (final uri in (args['uris'] as List).reversed)
              {
                'uri': uri,
                'name': '$uri.jpg',
                'mime': 'image/jpeg',
                if ((uri as String).contains('invalid')) ...{
                  'errorCode': 'access',
                  'error': 'Choose this file again',
                },
              },
          ];
        case 'checkLocalVideo':
          if (sources[id]!.contains('bad')) {
            throw PlatformException(
              code: 'local_video_color_unsupported',
              message: 'Preserve color on PC',
            );
          }
          return null;
        case 'prepareMetadata':
          sources[id!] = args['uri'] as String;
          if ((args['uri'] as String).contains('bridge-broken')) {
            return 'invalid protocol response';
          }
          return {
            'mime': (args['uri'] as String).endsWith('.mp4')
                ? 'video/mp4'
                : 'image/jpeg',
            'bytes': 1000,
            'width': 64,
            'height': 40,
            'hasAudio': false,
            'requiresWorkingCopy': false,
          };
        case 'prepareUse':
          if (sources[id] == missingSource) {
            throw PlatformException(code: 'source_missing');
          }
          return {
            'mime': sources[id]!.endsWith('.mp4') ? 'video/mp4' : 'image/jpeg',
            'bytes': 1000,
            'width': 64,
            'height': 40,
            'hasAudio': false,
            'sha256': 'a' * 64,
            'sourceMode': 'direct',
            'trashSource':
                'content://media/external_primary/images/media/${sources.keys.toList().indexOf(id!) + 1}',
          };
        case 'encode':
          encoded.add(id!);
          if (failMetadataOnce) {
            failMetadataOnce = false;
            throw PlatformException(
              code: 'metadata_unsupported',
              message: 'Cannot read date/GPS safely',
            );
          }
          await (gates[id] = Completer<void>()).future;
          return {'bytes': 500, 'sha256': 'b' * 64, 'smaller': true};
        case 'reservePublication':
          return 'content://copy/$id';
        case 'publish':
          return {
            'uri': 'content://copy/$id',
            'name': '$id.jpg',
            'location': 'Pictures/SmartCompressor',
          };
        case 'matches':
          return true;
        case 'discard':
          return null;
        case 'open':
          opened++;
          return null;
        case 'checkTrash':
          return [
            for (final row in args['items'] as List)
              {'id': (row as Map)['id'], 'state': 'eligible'},
          ];
        case 'trashOriginals':
          final ids = [
            for (final row in args['items'] as List)
              (row as Map)['id'] as String,
          ];
          trash.add(ids);
          return [
            for (final value in ids) {'id': value, 'state': 'denied'},
          ];
        default:
          fail('Unexpected operation ${call.method}');
      }
    });
    jobs = LocalJobs();
    await jobs.initialize();
  });

  test(
    'a lost source after confirmation offers selection and leaves FIFO running',
    () async {
      picked = ['missing', 'second'];
      missingSource = 'content://fixture/missing';
      await jobs.select();
      final ids = jobs.items.map((item) => item.id).toList();
      await launch(ids.toSet());
      await waitFor(() => encoded.isNotEmpty);
      gates[ids.last]!.complete();
      await waitFor(() => !jobs.busy);

      final failed = jobs.items.first;
      expect(failed.phase, LocalPhase.failed);
      expect(failed.needsSourceSelection, isTrue);
      expect(jobs.items.last.phase, LocalPhase.saved);
      picked = ['replacement'];
      await jobs.reselectSource(failed);
      expect(jobs.items.last.name, 'replacement.jpg');
      expect(jobs.items.last.phase, LocalPhase.ready);
      expect(encoded, [ids.last]);
    },
  );

  test(
    'cancelling a remote job interrupts an overlapping batch preflight',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final preparing = Completer<void>();
      final preflighting = Completer<void>();
      var capabilitiesRequests = 0;
      server.listen((request) async {
        final parts = request.uri.pathSegments;
        if (parts.last == 'capabilities') {
          if (++capabilitiesRequests == 3) {
            preflighting.complete();
            return; // Hold the append preflight until the client aborts it.
          }
          request.response.write(
            jsonEncode({
              'version': companionProtocolVersion,
              'media': ['image/jpeg'],
              'profiles': ['quality'],
              'photoMetadata': ['strip'],
              'maxBytes': 10000,
              'available': 20000,
            }),
          );
        } else if (parts.last == 'cancel') {
          request.response.write(
            jsonEncode({'id': parts[2], 'state': 'cancelled'}),
          );
        } else {
          await request.drain<void>();
          preparing.complete();
          return; // This active request should be interrupted as well.
        }
        await request.response.close();
      });
      peer = CompanionPeer(
        Uri.parse('https://127.0.0.1:${server.port}'),
        'a' * 64,
        'b' * 43,
      );
      await jobs.initialize();

      Future<void> launchRemote() => jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
        keepVideoMetadata: false,
        waitForCompletion: false,
        onComputer: true,
      );

      await HttpOverrides.runWithHttpOverrides(() async {
        Future<void>? append;
        try {
          await jobs.select();
          await launchRemote();
          await preparing.future.timeout(const Duration(seconds: 4));
          picked = ['second'];
          await jobs.select();
          append = launchRemote();
          await preflighting.future.timeout(const Duration(seconds: 4));
          await jobs.cancel();
          await waitFor(() => jobs.items.first.phase == LocalPhase.cancelled);
          await append.timeout(const Duration(seconds: 4));
          expect(jobs.items.last.phase, LocalPhase.ready);
          expect(jobs.error, isNull);
          await waitFor(() => !jobs.busy);
        } finally {
          await server.close(force: true);
          await append;
        }
      }, _LoopbackOverrides());
    },
  );

  for (final append in [false, true]) {
    test(
      'mixed valid/color-invalid/valid enqueue is FIFO exactly once append=$append',
      () async {
        String? head;
        if (append) {
          await jobs.select();
          head = jobs.items.single.id;
          await launch({head});
          await waitFor(() => encoded.length == 1);
        }
        picked = ['valid-a.mp4', 'bad.mp4', 'valid-b.mp4'];
        await jobs.select();
        final selected = jobs.items
            .where((item) => item.phase == LocalPhase.ready)
            .toList();
        await jobs.start(
          photoCompact: false,
          videoCompact: true,
          keepPhotoMetadata: false,
          keepVideoMetadata: true,
          expectedReadyIds: selected.map((e) => e.id).toSet(),
          waitForCompletion: false,
        );
        final rejected = jobs.items.singleWhere(
          (e) => e.data['errorCode'] == 'local_video_color_unsupported',
        );
        expect(rejected.phase, LocalPhase.failed);
        expect(rejected.canReconfigure, true);
        expect(jobs.error, isNull);
        if (head != null) gates[head]!.complete();
        final valid = [selected.first.id, selected.last.id];
        await waitFor(() => encoded.contains(valid.first));
        gates[valid.first]!.complete();
        await waitFor(() => encoded.contains(valid.last));
        gates[valid.last]!.complete();
        await waitFor(() => !jobs.busy);
        expect(encoded, [?head, ...valid]);
        expect(
          jobs.items.where((e) => e.phase == LocalPhase.saved),
          hasLength(append ? 3 : 2),
        );
        expect(jobs.overallProgress.remaining, Duration.zero);
      },
    );
  }

  test('catalog error row preserves valid order and failed name without losing active queue', () async {
    await jobs.select();
    final head = jobs.items.single.id;
    await launch({head});
    await waitFor(() => encoded.length == 1);
    await jobs.selectCatalog(
      [
        'content://fixture/a',
        'content://fixture/invalid',
        'content://fixture/b',
      ],
      names: {'content://fixture/invalid': 'Missing.jpg'},
    );
    final appended = jobs.items.skip(1).toList();
    expect(appended.map((e) => e.phase), [
      LocalPhase.ready,
      LocalPhase.failed,
      LocalPhase.ready,
    ]);
    expect(appended[1].name, 'Missing.jpg');
    expect(jobs.activeId, head);
    await launch({appended.first.id, appended.last.id});
    gates[head]!.complete();
    await waitFor(() => encoded.length == 2);
    gates[appended.first.id]!.complete();
    await waitFor(() => encoded.length == 3);
    gates[appended.last.id]!.complete();
    await waitFor(() => !jobs.busy);
    expect(encoded, [head, appended.first.id, appended.last.id]);
  });

  test('explicit metadata retry appends once behind running and queued work and preserves options', () async {
    picked = ['metadata.mp4'];
    await jobs.select();
    final first = jobs.items.single.id;
    failMetadataOnce = true;
    await jobs.start(
      photoCompact: false,
      videoCompact: true,
      keepPhotoMetadata: false,
      keepVideoMetadata: true,
      expectedReadyIds: {first},
    );
    expect(jobs.items.first.phase, LocalPhase.failed);
    picked = ['second', 'third'];
    await jobs.select();
    final second = jobs.items[1].id, third = jobs.items[2].id;
    await launch({second, third});
    await waitFor(() => encoded.length == 2);
    final failed = jobs.items.first;
    await jobs.retry(failed, discardMetadata: true, waitForCompletion: false);
    await jobs.retry(failed, discardMetadata: true, waitForCompletion: false);
    gates[second]!.complete();
    await waitFor(() => encoded.length == 3);
    gates[third]!.complete();
    await waitFor(() => encoded.length == 4);
    final retryCall =
        calls.lastWhere((e) => e.method == 'encode').arguments as Map;
    expect(retryCall['compact'], isTrue);
    expect(retryCall['keepVideoMetadata'], isFalse);
    gates[first]!.complete();
    await waitFor(() => !jobs.busy);
    expect(encoded, [first, second, third, first]);
    expect(jobs.items.first.data['metadataDecision'], 'explicit-discard');
  });
  test(
    'batch-wide malformed bridge reply stops intake and preserves running work',
    () async {
      await jobs.select();
      final head = jobs.items.single.id;
      await launch({head});
      await waitFor(() => encoded.length == 1);
      picked = ['valid-a', 'bridge-broken', 'valid-b'];
      await jobs.select();
      expect(jobs.error, isNotNull);
      expect(jobs.activeId, head);
      expect(
        calls.where((e) => e.method == 'prepareMetadata'),
        hasLength(3),
        reason: 'head, valid-a, broken only',
      );
      expect(jobs.items[1].phase, LocalPhase.ready);
      expect(jobs.items.last.phase, LocalPhase.checking);
      gates[head]!.complete();
      await waitFor(() => !jobs.busy);
      expect(encoded, [head]);
    },
  );
  tearDown(() async {
    for (final gate in gates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    await waitFor(() => !jobs.busy);
    jobs.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(events, null);
    await root.delete(recursive: true);
  });

  test(
    'reload resumes persisted FIFO with retry behind earlier runnable jobs',
    () async {
      jobs.dispose();
      final records = [
        for (final entry in [('a', 3), ('b', 1), ('c', 2)])
          {
            'id': entry.$1 * 32,
            'phase': 'queued',
            'queueOrder': entry.$2,
            'name': '${entry.$1}.jpg',
            'uri': 'content://fixture/${entry.$1}',
            'mime': 'image/jpeg',
            'sourceSha256': 'a' * 64,
            'sourceBytes': 1000,
            'queueConfigured': true,
            'compact': entry.$1 == 'a',
            if (entry.$1 == 'a') ...{
              'retryPending': true,
              'failedAt': 'encoding',
              'retryErrorCode': 'metadata_unsupported',
            },
          },
      ];
      File('${root.path}/jobs.jsonl')
          .writeAsStringSync('${records.map(jsonEncode).join('\n')}\n');
      jobs = LocalJobs();
      await jobs.initialize();
      final resumed = jobs.resume();
      await waitFor(() => encoded.length == 1);
      expect(encoded.last, 'b' * 32);
      gates[encoded.last]!.complete();
      await waitFor(() => encoded.length == 2);
      expect(encoded.last, 'c' * 32);
      gates[encoded.last]!.complete();
      await waitFor(() => encoded.length == 3);
      expect(encoded.last, 'a' * 32);
      expect(
        (calls.lastWhere((e) => e.method == 'encode').arguments
            as Map)['compact'],
        true,
      );
      gates[encoded.last]!.complete();
      await resumed;
      expect(jobs.items.every((item) => item.phase == LocalPhase.saved), true);
    },
  );

  test(
    'queue cancellation includes a batch whose journal append is in flight',
    () async {
      final paused = Completer<void>();
      final finishWrite = Completer<void>();
      final path = '${root.path}/jobs.jsonl';
      jobs.dispose();
      await IOOverrides.runWithIOOverrides(
        () async {
          jobs = LocalJobs();
          await jobs.initialize();
          await jobs.select();
          final head = jobs.items.single.id;
          await launch({head});
          await waitFor(() => gates.containsKey(head));
          picked = ['second'];
          await jobs.select();
          final tail = jobs.items.last.id;
          final append = launch({tail});
          await paused.future;
          final cancellation = jobs.cancel();
          finishWrite.complete();
          await append;
          await cancellation;
          await waitFor(() => !jobs.busy);

          expect(jobs.items.map((item) => item.phase), [
            LocalPhase.cancelled,
            LocalPhase.cancelled,
          ]);
          await jobs.resume();
          expect(encoded, [head]);
        },
        PausedFileOverride(
          path,
          beforeWrite: (bytes) async {
            final row = jsonDecode(utf8.decode(bytes));
            if (row['phase'] == 'queued' && row['name'] == 'second.jpg') {
              paused.complete();
              await finishWrite.future;
            }
          },
        ),
      );
    },
  );

  test(
    'cancel a queued retry with an old attempt without interrupting the head',
    () async {
      await jobs.select();
      final retryId = jobs.items.single.id;
      failMetadataOnce = true;
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: true,
      );
      final failed = jobs.items.single;
      expect(failed.phase, LocalPhase.failed);
      expect(failed.attempt, isNotNull);

      picked = ['second'];
      await jobs.select();
      final head = jobs.items.last.id;
      await launch({head});
      await waitFor(() => gates.containsKey(head));
      await jobs.retry(failed, waitForCompletion: false);
      await jobs.cancelItem(jobs.items.first);
      final cancelled = jobs.items.first.phase;
      expect(jobs.activeId, head);
      gates[head]!.complete();
      // Drain the old behavior too, so an assertion cannot leave a mock encoder running.
      await waitFor(() => !jobs.busy || gates.containsKey(retryId));
      gates[retryId]?.complete();
      await waitFor(() => !jobs.busy);
      expect(cancelled, LocalPhase.cancelled);
      expect(encoded, [retryId, head]);
    },
  );

  test(
    'cancelling a queued tail leaves the head and remaining FIFO work running',
    () async {
      await jobs.select();
      final first = jobs.items.single.id;
      await launch({first});
      await waitFor(() => encoded.length == 1);
      picked = ['second', 'third'];
      await jobs.select();
      final second = jobs.items[1], third = jobs.items[2];
      await launch({second.id, third.id});
      await jobs.cancelItem(second);
      expect(jobs.items[1].phase, LocalPhase.cancelled);
      expect(jobs.activeId, first);
      gates[first]!.complete();
      await waitFor(() => encoded.length == 2);
      expect(encoded, [first, third.id]);
      gates[third.id]!.complete();
      await waitFor(() => !jobs.busy);
      expect(jobs.items[0].phase, LocalPhase.saved);
      expect(jobs.items[2].phase, LocalPhase.saved);
    },
  );

  test('append is FIFO; saved preview and explicit trash stay available while next encode runs', () async {
    await jobs.select();
    final first = jobs.items.single.id;
    expect(
      jobs.items.single.sourceSha256,
      isNull,
      reason: 'Selection does not require a full SHA',
    );
    await launch({first});
    await waitFor(() => encoded.length == 1);
    expect(jobs.canSelect, isTrue);
    picked = ['second'];
    await jobs.select();
    final second = jobs.items.last.id;
    expect(
      jobs.activeId,
      first,
      reason: 'Adding metadata must not steal active encode/cancel state',
    );
    await launch({second});
    expect(encoded, [first]);
    gates[first]!.complete();
    await waitFor(() => encoded.length == 2);
    expect(encoded, [first, second]);
    final saved = jobs.items.first;
    expect(saved.phase, LocalPhase.saved);
    final order = saved.data['completedOrder'];
    await jobs.open(saved, original: false);
    expect(opened, 1);
    expect(jobs.activeId, second);
    expect(await jobs.checkOriginals([saved]), {first: null});
    await jobs.trashOriginals([saved]);
    expect(trash, [
      [first],
    ], reason: 'Only the explicitly supplied selection reaches the OS request');
    expect(jobs.items.first.originalState, 'denied');
    expect(
      jobs.items.first.data['completedOrder'],
      order,
      reason: 'Trash does not create a new result',
    );
    gates[second]!.complete();
    await waitFor(() => !jobs.busy);
    expect(jobs.items.every((job) => job.phase == LocalPhase.saved), isTrue);
    expect(
      jobs.items.last.data['completedOrder'] as int,
      greaterThan(order as int),
    );
  });
}
