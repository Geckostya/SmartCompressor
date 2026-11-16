import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('journal consistency', () {
    final item = 'a' * 32;
    final previous = 'b' * 32;
    late Directory root;
    late File journal;
    late File working;
    late LocalJobs jobs;

    String record(String id, String phase) =>
        '${jsonEncode({'id': id, 'phase': phase, 'name': 'Фото.jpg'})}\n';

    setUp(() async {
      root = await Directory.systemTemp.createTemp('sc-journal-test-');
      journal = File('${root.path}/jobs.jsonl');
      working = File('${root.path}/media/$item/original');
      await working.create(recursive: true);
      await working.writeAsBytes([1, 2, 3]);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        switch (call.method) {
          case 'checkDestination':
            return null;
          case 'storageRoot':
            return root.path;
          case 'readPeer':
            return null;
          default:
            fail('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });
      jobs = LocalJobs();
      addTearDown(jobs.dispose);
    });

    for (final situation in ['missing', 'torn', 'older']) {
      test('preserves working files when the journal is $situation', () async {
        final prior = switch (situation) {
          'torn' => '{"id":"$item"',
          'older' => record(previous, 'failed'),
          _ => null,
        };
        if (prior != null) await journal.writeAsString(prior);
        await jobs.initialize();

        expect(jobs.canReadHistory, isFalse);
        expect(jobs.items, isEmpty);
        expect(jobs.error, contains('Журнал'));
        expect(await journal.exists(), prior != null);
        if (prior != null) expect(await journal.readAsString(), prior);
        expect(await working.readAsBytes(), [1, 2, 3]);

        await journal.writeAsString(record(item, 'ready'));
        await jobs.initialize();
        expect(jobs.canReadHistory, isTrue);
        expect(jobs.items.single.id, item);
        expect(jobs.items.single.phase, LocalPhase.ready);
      });
    }

    for (final situation in ['missing', 'truncated', 'replaced']) {
      test('rejects a write to a $situation open journal', () async {
        final intact = record(item, 'ready') + record(previous, 'failed');
        await journal.writeAsString(intact);
        await jobs.initialize();
        expect(jobs.canReadHistory, isTrue);

        final altered = situation == 'truncated'
            ? record(item, 'ready')
            : intact.replaceFirst(previous, 'c' * 32);
        if (situation == 'missing') {
          await journal.delete();
        } else {
          await journal.writeAsString(altered);
        }
        expect(await jobs.diagnosticReport(), isNull);
        await jobs.clearHistory({previous});
        expect(jobs.canReadHistory, isFalse);
        expect(jobs.error, contains('Журнал'));
        expect(jobs.visibleItems.map((item) => item.id), [item, previous]);
        expect(await journal.exists(), situation != 'missing');
        if (situation != 'missing') {
          expect(await journal.readAsString(), altered);
        }
        expect(await working.readAsBytes(), [1, 2, 3]);

        await journal.writeAsString(intact);
        await jobs.initialize();
        await jobs.clearHistory({previous});
        expect(jobs.visibleItems.single.id, item);
        expect(await journal.readAsString(), contains('hiddenHistory'));
      });
    }
  });

  test(
    'pending pairing stays unavailable until confirmed and stored',
    () async {
      final root = await Directory.systemTemp.createTemp('sc-pairing-test-');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      final peer = {
        'address': 'https://127.0.0.1:43851',
        'pin': 'a' * 64,
        'token': 'b' * 43,
        'pending': true,
      };
      var removals = 0;
      var stores = 0;
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        switch (call.method) {
          case 'checkDestination':
            return null;
          case 'storageRoot':
            return root.path;
          case 'readPeer':
            return jsonEncode(peer);
          case 'removePeer':
            removals++;
            return null;
          case 'storePeer':
            final value = jsonDecode(call.arguments['value'] as String) as Map;
            expect(value['pending'], isTrue);
            expect(value.containsKey('code'), isFalse);
            stores++;
            throw PlatformException(code: 'no_space');
          default:
            fail('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });

      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      expect(jobs.pendingComputer, '127.0.0.1:43851');
      expect(jobs.computer, isNull);
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
        onComputer: true,
      );
      expect(jobs.error, contains('подключите компьютер'));
      await jobs.forgetComputer();
      expect(jobs.pendingComputer, isNull);
      expect(removals, 1);

      final payload = base64Url.encode(
        utf8.encode(
          jsonEncode({
            'address': peer['address'],
            'pin': peer['pin'],
            'code': 'c' * 43,
          }),
        ),
      );
      await jobs.pairComputer('sc1.$payload');
      expect(stores, 1);
      expect(jobs.error, contains('Телефон не смог сохранить сопряжение'));
      expect(jobs.pendingComputer, isNull);
      expect(jobs.computer, isNull);
    },
  );

  test(
    'mixed selection retains reasons and encodes only included files',
    () async {
      final root = await Directory.systemTemp.createTemp('sc-selection-test-');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      var selections = 0;
      final staged = <String>[];
      final encoded = <String>[];
      final released = <String>[];

      Map<String, Object?> photo(String name) => {
        'uri': 'content://test/$name',
        'name': name,
        'mime': 'image/jpeg',
        'bytes': 10,
      };

      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        final args = call.arguments as Map?;
        switch (call.method) {
          case 'checkDestination':
            return null;
          case 'storageRoot':
            return root.path;
          case 'readPeer':
          case 'endForegroundWork':
            return null;
          case 'pick':
            selections++;
            if (selections == 1) return <Object?>[];
            if (selections == 2) {
              return [
                photo('keep.jpg'),
                photo('omit.jpg'),
                photo('damaged.jpg'),
                photo('unsupported.jpg'),
                photo('unavailable.jpg'),
              ];
            }
            expect(args, {'multiple': false});
            return [photo('replacement.jpg')];
          case 'prepareMetadata':
          case 'stage':
            final uri = args!['uri'] as String;
            staged.add(uri);
            final code = switch (uri.split('/').last) {
              'damaged.jpg' => 'invalid_media',
              'unsupported.jpg' => 'unsupported_media',
              'unavailable.jpg' => 'access',
              _ => null,
            };
            if (code != null) {
              throw PlatformException(code: code, message: code);
            }
            return {'mime': 'image/jpeg', 'bytes': 10, 'sha256': 'a' * 64};
          case 'prepareUse':
            return {
              'mime': 'image/jpeg',
              'bytes': 10,
              'sha256': 'a' * 64,
              'sourceMode': 'direct',
            };
          case 'release':
            released.add(args!['id'] as String);
            return null;
          case 'beginForegroundWork':
            return true;
          case 'encode':
            encoded.add(args!['id'] as String);
            return {'bytes': 15, 'sha256': 'b' * 64, 'smaller': false};
          default:
            fail('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });

      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      await jobs.select();
      expect(jobs.items, isEmpty);
      await jobs.select();

      LocalItem item(String name) =>
          jobs.items.singleWhere((x) => x.name == name);
      for (final name in [
        'damaged.jpg',
        'unsupported.jpg',
        'unavailable.jpg',
      ]) {
        expect(item(name).needsSourceSelection, isTrue);
        expect(item(name).canExclude, isTrue);
      }
      await jobs.retry(item('unsupported.jpg'));
      expect(staged, hasLength(5));
      await jobs.exclude(item('unsupported.jpg'));
      await jobs.exclude(item('unavailable.jpg'));
      await jobs.exclude(item('omit.jpg'));
      await jobs.reselectSource(item('damaged.jpg'));

      final excluded = [
        item('unsupported.jpg'),
        item('unavailable.jpg'),
        item('omit.jpg'),
        item('damaged.jpg'),
      ];
      expect(excluded.every((x) => x.excludedFromSelection), isTrue);
      expect(excluded.map((x) => x.error), [
        'unsupported_media',
        'access',
        null,
        'invalid_media',
      ]);
      expect(released, containsAll(excluded.map((x) => x.id)));
      expect(item('replacement.jpg').phase, LocalPhase.ready);

      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
      );
      expect(encoded, [item('keep.jpg').id, item('replacement.jpg').id]);
      expect(item('keep.jpg').phase, LocalPhase.review);
      expect(item('replacement.jpg').phase, LocalPhase.review);
    },
  );

  test('all-invalid video preflight records individual failure without starting encode', () async {
    final root = await Directory.systemTemp.createTemp('sc-local-capability-');
    final journal = File('${root.path}/jobs.jsonl');
    final initial = [
      {
        'id': 'b' * 32,
        'phase': 'ready',
        'name': '4k.mp4',
        'mime': 'video/mp4',
        'uri': 'content://test/video',
        'width': 3840,
        'height': 2160,
      },
    ].map(jsonEncode).join('\n');
    await journal.writeAsString('$initial\n');

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const media = MethodChannel('smartcompressor/media');
    const progress = MethodChannel('smartcompressor/media/progress');
    final methods = <String>[];
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      methods.add(call.method);
      switch (call.method) {
        case 'checkDestination':
          return null;
        case 'storageRoot':
          return root.path;
        case 'readPeer':
          return null;
        case 'checkLocalVideo':
          expect(call.arguments, {'id': 'b' * 32});
          throw PlatformException(
            code: 'local_video_size_unsupported',
            message: 'Выберите сжатие на ПК.',
          );
        default:
          fail('Unexpected media operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(media, null);
      messenger.setMockMethodCallHandler(progress, null);
      root.deleteSync(recursive: true);
    });

    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    methods.clear();

    await jobs.start(
      photoCompact: false,
      videoCompact: false,
      keepPhotoMetadata: false,
    );

    expect(methods, ['checkDestination', 'checkLocalVideo']);
    expect(jobs.error, isNull);
    expect(jobs.items.map((item) => item.phase), [LocalPhase.failed]);
    expect(jobs.items.single.data['errorCode'], 'local_video_size_unsupported');
    expect(jobs.items.single.data['error'], 'Выберите сжатие на ПК.');
    expect(await journal.readAsString(), isNot('$initial\n'));
  });

  test(
    'photo comparison checks both digests and uses the current copy URI',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'sc-photo-comparison-',
      );
      final saved = {
        'id': 'a' * 32,
        'phase': 'saved',
        'name': 'photo.jpg',
        'mime': 'image/jpeg',
        'uri': 'content://test/original',
        'savedUri': 'content://test/published',
        'sourceSha256': 'b' * 64,
        'resultSha256': 'c' * 64,
      };
      final review = {
        ...saved,
        'id': 'd' * 32,
        'phase': 'review',
        'attempt': 'e' * 32,
        'savedUri': null,
      };
      final journal = File('${root.path}/jobs.jsonl');
      final initialJournal = '${jsonEncode(saved)}\n${jsonEncode(review)}\n';
      await journal.writeAsString(initialJournal);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      final previewRequests = <Object?>[];
      final copy = Uint8List.fromList([1, 2, 3]);
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        switch (call.method) {
          case 'checkDestination':
            return null;
          case 'storageRoot':
            return root.path;
          case 'readPeer':
          case 'release':
            return null;
          case 'preview':
            expect(call.arguments, {
              'id': review['id'],
              'attempt': review['attempt'],
            });
            return 'content://test/temporary';
          case 'photoPreview':
            previewRequests.add(call.arguments);
            if (call.arguments['uri'] == saved['uri']) {
              throw PlatformException(code: 'source_missing');
            }
            return copy;
          default:
            throw StateError('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });

      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();

      for (final item in jobs.items) {
        final images = await jobs.photoComparison(item);
        expect(images.original, isNull);
        expect(images.copy, copy);
      }
      expect(previewRequests, [
        {'uri': saved['uri'], 'sha256': saved['sourceSha256']},
        {'uri': saved['savedUri'], 'sha256': saved['resultSha256']},
        {'uri': review['uri'], 'sha256': review['sourceSha256']},
        {'uri': 'content://test/temporary', 'sha256': review['resultSha256']},
      ]);
      expect(await journal.readAsString(), initialJournal);
    },
  );

  test(
    'reconciles pending trash before releasing the native confirmation',
    () async {
      final root = await Directory.systemTemp.createTemp('sc-trash-recovery-');
      final journal = File('${root.path}/jobs.jsonl');
      final saved = {
        'id': 'a' * 32,
        'phase': 'saved',
        'name': 'photo.jpg',
        'mime': 'image/jpeg',
        'uri': 'content://test/original',
        'trashSource': 'content://test/target',
        'savedUri': 'content://test/published',
        'sourceSha256': 'b' * 64,
        'resultSha256': 'c' * 64,
      };
      final pending = {
        ...saved,
        'originalState': 'pending',
        'trashOperation': 'd' * 32,
      };
      await journal.writeAsString('${jsonEncode(pending)}\n');

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      final operations = <String>[];
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        switch (call.method) {
          case 'checkDestination':
            return null;
          case 'storageRoot':
            return root.path;
          case 'readPeer':
            return null;
          case 'reconcileTrash':
            operations.add(call.method);
            final request = (call.arguments['items'] as List).single as Map;
            expect(request['id'], saved['id']);
            expect(request['operation'], pending['trashOperation']);
            return [
              {'id': saved['id'], 'state': 'trashed', 'expires': 1796591674},
            ];
          case 'release':
            operations.add(call.method);
            final row = jsonDecode((await journal.readAsLines()).last) as Map;
            expect(row['originalState'], 'trashed');
            return null;
          default:
            throw StateError('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });

      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();

      expect(jobs.error, isNull);
      expect(operations, ['reconcileTrash', 'release']);
      expect(jobs.items.single.originalState, 'trashed');
      expect(jobs.items.single.data['trashExpires'], 1796591674);
    },
  );

  test(
    'background timeout leaves encoding resumable and retains its input',
    () async {
      final root = await Directory.systemTemp.createTemp('sc-background-');
      final journal = File('${root.path}/jobs.jsonl');
      final ready = jsonEncode({
        'id': 'a' * 32,
        'phase': 'ready',
        'name': 'input.mp4',
        'mime': 'video/mp4',
        'uri': 'content://fixture/video',
        'sourceSha256': 'b' * 64,
      });
      await journal.writeAsString('$ready\n');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const media = MethodChannel('smartcompressor/media');
      const progress = MethodChannel('smartcompressor/media/progress');
      final encoding = Completer<void>();
      final firstEncode = Completer<Object?>();
      final operations = <String>[];
      var encodes = 0;
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        operations.add(call.method);
        switch (call.method) {
          case 'checkDestination':
          case 'checkLocalVideo':
            return null;
          case 'storageRoot':
            return root.path;
          case 'beginForegroundWork':
            expect(call.arguments, {'local': true, 'remote': false});
            return true;
          case 'encode':
            if (encodes++ == 0) {
              encoding.complete();
              return firstEncode.future;
            }
            return {'smaller': false, 'sha256': 'c' * 64, 'bytes': 20};
          case 'readPeer':
          case 'endForegroundWork':
          case 'discard':
            return null;
          default:
            throw StateError('Unexpected media operation: ${call.method}');
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        root.deleteSync(recursive: true);
      });
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();

      final run = jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
      );
      await encoding.future;
      final attempt = jobs.items.single.attempt;
      const partial = '{"partial":';
      await journal.writeAsString(partial, mode: FileMode.append);
      final report = await jobs.diagnosticReport();
      expect(report?.eventCount, 3);
      expect(jobs.busy, isTrue);
      final journalFile = await journal.open(mode: FileMode.append);
      await journalFile.truncate((await journalFile.length()) - partial.length);
      await journalFile.close();
      await messenger.handlePlatformMessage(
        progress.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'workInterrupted': 'background_timeout',
        }),
        null,
      );
      firstEncode.completeError(PlatformException(code: 'cancelled'));
      await run;
      expect(jobs.needsResume, isTrue);
      expect(jobs.items.single.phase, LocalPhase.encoding);
      expect(jobs.items.single.attempt, attempt);
      expect(jobs.items.single.error, contains('лимит фоновой работы'));
      expect(jobs.error, isNull);
      final persisted = jsonDecode((await journal.readAsLines()).last) as Map;
      expect(persisted['errorCode'], 'background_timeout');
      expect(persisted['attempt'], attempt);
      final timeoutReport = await jobs.diagnosticReport();
      expect(timeoutReport?.json, contains('background_timeout'));
      expect(operations, isNot(contains('release')));
      expect(operations.last, 'endForegroundWork');

      await jobs.resume();
      expect(jobs.items.single.phase, LocalPhase.review);
      expect(jobs.items.single.attempt, isNot(attempt));
      expect(jobs.needsResume, isFalse);
      expect(
        operations.where((name) => name == 'endForegroundWork'),
        hasLength(2),
      );
    },
  );

  for (final verified in [false, true]) {
    test(
      verified
          ? 'reselected bytes must match to resume the original job'
          : 'unverified source is replaced by a separate job after selection',
      () async {
        final root = await Directory.systemTemp.createTemp('sc-source-');
        final journal = File('${root.path}/jobs.jsonl');
        final id = 'a' * 32;
        final digest = 'b' * 64;
        const original = 'content://original/file.jpg';
        const candidate = 'content://picker/file.jpg';
        final row = {
          'id': id,
          'phase': 'failed',
          'failedAt': verified ? 'encoding' : 'checking',
          'uri': original,
          'name': 'file.jpg',
          'errorCode': verified ? 'source_changed' : 'access',
          if (verified) 'sourceSha256': digest,
          if (verified) 'trashSource': 'content://media/image/1',
        };
        await journal.writeAsString('${jsonEncode(row)}\n');

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const media = MethodChannel('smartcompressor/media');
        const progress = MethodChannel('smartcompressor/media/progress');
        var cancelledPicker = true;
        var stageCalls = 0;
        var encodeCalls = 0;
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        messenger.setMockMethodCallHandler(media, (call) async {
          switch (call.method) {
            case 'checkDestination':
              return null;
            case 'storageRoot':
              return root.path;
            case 'readPeer':
            case 'release':
            case 'endForegroundWork':
              return null;
            case 'beginForegroundWork':
              return true;
            case 'pick':
              expect(call.arguments, {'multiple': false});
              return cancelledPicker
                  ? []
                  : [
                      {'uri': candidate, 'name': 'file.jpg'},
                    ];
            case 'prepareMetadata':
            case 'stage':
              final args = call.arguments as Map;
              expect(args['uri'], candidate);
              stageCalls++;
              if (verified) {
                expect(args['id'], id);
                expect(args['expectedDigest'], digest);
                if (stageCalls == 1) {
                  throw PlatformException(code: 'source_mismatch');
                }
                if (stageCalls == 2) {
                  throw PlatformException(code: 'no_space');
                }
              } else {
                expect(args['id'], isNot(id));
                expect(args.containsKey('expectedDigest'), isFalse);
              }
              return {'mime': 'image/jpeg', 'bytes': 200, 'sha256': digest};
            case 'encode':
              expect(call.arguments['id'], id);
              expect(call.arguments['sourceSha256'], digest);
              encodeCalls++;
              return {'smaller': false, 'sha256': 'c' * 64, 'bytes': 200};
            default:
              throw StateError('Unexpected media operation: ${call.method}');
          }
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(media, null);
          messenger.setMockMethodCallHandler(progress, null);
          root.deleteSync(recursive: true);
        });

        final jobs = LocalJobs();
        addTearDown(jobs.dispose);
        await jobs.initialize();
        final item = jobs.items.single;
        expect(item.needsSourceSelection, isTrue);

        await jobs.reselectSource(item);
        expect(jobs.items.single.data, row);
        expect(await journal.readAsLines(), hasLength(1));

        cancelledPicker = false;
        await jobs.reselectSource(item);
        if (verified) {
          expect(jobs.items.single.data['errorCode'], 'source_mismatch');
          expect(jobs.items.single.needsSourceSelection, isTrue);
          await jobs.reselectSource(item);
          expect(jobs.items.single.data['errorCode'], 'no_space');
          expect(jobs.items.single.needsSourceSelection, isTrue);
          expect(encodeCalls, 0);
          await jobs.reselectSource(item);
          final restored = jobs.items.single;
          expect(restored.phase, LocalPhase.review);
          expect(restored.id, id);
          expect(restored.uri, original);
          expect(restored.data['trashSource'], 'content://media/image/1');
          expect(encodeCalls, 1);
        } else {
          expect(jobs.items.first.excludedFromSelection, isTrue);
          expect(jobs.items.first.data['errorCode'], 'access');
          expect(jobs.items.last.phase, LocalPhase.ready);
          expect(jobs.items.last.uri, candidate);
          expect(jobs.items.last.id, isNot(id));
          final batch = jsonDecode((await journal.readAsLines())[1]) as Map;
          expect(batch['items'], hasLength(2));
          expect(encodeCalls, 0);
        }
      },
    );
  }

  for (final legacy in [false, true]) {
    test(
      legacy
          ? 'legacy publishing row requires reconciliation before allocation'
          : 'publishing durably records and reuses the MediaStore URI',
      () async {
        final root = await Directory.systemTemp.createTemp('sc-publication-');
        final journal = File('${root.path}/jobs.jsonl');
        const uri = 'content://media/external_primary/images/media/29';
        final record = jsonEncode({
          'id': 'a' * 32,
          'phase': legacy ? 'publishing' : 'review',
          'name': 'input.jpg',
          'mime': 'image/jpeg',
          'attempt': 'b' * 32,
          'resultSha256': 'c' * 64,
          if (!legacy) 'publicationValidation': 1,
        });
        await journal.writeAsString('$record\n');

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const media = MethodChannel('smartcompressor/media');
        const progress = MethodChannel('smartcompressor/media/progress');
        var reservations = 0;
        var publications = 0;
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        messenger.setMockMethodCallHandler(media, (call) async {
          switch (call.method) {
            case 'checkDestination':
              return null;
            case 'storageRoot':
              return root.path;
            case 'beginForegroundWork':
              return true;
            case 'reservePublication':
              reservations++;
              final row = jsonDecode((await journal.readAsLines()).last) as Map;
              expect(row['phase'], 'publishing');
              expect(call.arguments['allowCreate'], !legacy);
              expect(row['publicationUri'], isNull);
              if (legacy) throw PlatformException(code: 'publication_conflict');
              return uri;
            case 'publish':
              final row = jsonDecode((await journal.readAsLines()).last) as Map;
              expect(row['phase'], 'publishing');
              expect(row['publicationUri'], uri);
              expect(call.arguments['publicationUri'], uri);
              expect(call.arguments['verifyPrepared'], isA<Map>());
              if (publications++ == 0) {
                throw PlatformException(code: 'publish_failed');
              }
              return {
                'uri': uri,
                'name': 'renamed.jpg',
                'location': 'Pictures/',
              };
            case 'readPeer':
            case 'endForegroundWork':
            case 'release':
              return null;
            default:
              throw StateError('Unexpected media operation: ${call.method}');
          }
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(media, null);
          messenger.setMockMethodCallHandler(progress, null);
          root.deleteSync(recursive: true);
        });

        final jobs = LocalJobs();
        addTearDown(jobs.dispose);
        await jobs.initialize();
        if (legacy) {
          await jobs.resume();
          expect(jobs.items.single.phase, LocalPhase.failed);
          expect(jobs.items.single.data['errorCode'], 'publication_conflict');
          expect(publications, 0);
        } else {
          await jobs.keepCopy(jobs.items.single);
          expect(jobs.items.single.phase, LocalPhase.failed);
          final reopened = LocalJobs();
          addTearDown(reopened.dispose);
          await reopened.initialize();
          await reopened.retry(reopened.items.single);
          expect(reopened.items.single.phase, LocalPhase.saved);
          expect(reopened.items.single.savedUri, uri);
          expect(reopened.items.single.savedName, 'renamed.jpg');
          expect(publications, 2);
        }
        expect(reservations, 1);
      },
    );
  }

  test('retry rebuilds a legacy copy rejected before publication', () async {
    final root = await Directory.systemTemp.createTemp('sc-legacy-copy-');
    final journal = File('${root.path}/jobs.jsonl');
    final id = 'a' * 32;
    final oldAttempt = 'b' * 32;
    final sourceHash = 'c' * 64;
    const oldUri = 'content://media/external_primary/video/media/81';
    const newUri = 'content://media/external_primary/video/media/82';
    final record = jsonEncode({
      'id': id,
      'attempt': oldAttempt,
      'phase': 'publishing',
      'name': 'legacy.mp4',
      'mime': 'video/mp4',
      'sourceSha256': sourceHash,
      'resultSha256': 'd' * 64,
      'publicationUri': oldUri,
      'publicationValidation': 1,
    });
    await journal.writeAsString('$record\n');

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const media = MethodChannel('smartcompressor/media');
    const progress = MethodChannel('smartcompressor/media/progress');
    final steps = <String>[];
    String? newAttempt;
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      final arguments = call.arguments;
      switch (call.method) {
        case 'checkDestination':
          return null;
        case 'storageRoot':
          return root.path;
        case 'beginForegroundWork':
          return true;
        case 'readPeer':
        case 'endForegroundWork':
        case 'release':
          return null;
        case 'discardInvalidPublication':
          expect(arguments['id'], id);
          expect(arguments['attempt'], oldAttempt);
          expect(arguments['publicationUri'], oldUri);
          steps.add('discard');
          return null;
        case 'encode':
          expect(arguments['id'], id);
          expect(arguments['sourceSha256'], sourceHash);
          newAttempt = arguments['attempt'] as String;
          expect(newAttempt, isNot(oldAttempt));
          steps.add('encode');
          return {'smaller': true, 'sha256': 'e' * 64, 'bytes': 20};
        case 'reservePublication':
          expect(arguments['attempt'], newAttempt);
          expect(arguments['allowCreate'], isTrue);
          steps.add('reserve');
          return newUri;
        case 'publish':
          if (arguments['publicationUri'] == oldUri) {
            expect(arguments['verifyPrepared'], {
              'sourceSha256': sourceHash,
              'countFrames': true,
              'keepPhotoMetadata': false,
              'keepVideoMetadata': false,
            });
            steps.add('reject');
            throw PlatformException(code: 'publication_invalid');
          }
          expect(arguments['attempt'], newAttempt);
          expect(arguments['publicationUri'], newUri);
          expect(arguments['verifyPrepared'], isNull);
          steps.add('publish');
          return {'uri': newUri, 'name': 'legacy.mp4'};
        default:
          throw StateError('Unexpected media operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(media, null);
      messenger.setMockMethodCallHandler(progress, null);
      root.deleteSync(recursive: true);
    });

    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    await jobs.resume();
    expect(jobs.items.single.phase, LocalPhase.failed);
    expect(jobs.items.single.data['errorCode'], 'publication_invalid');
    expect(steps, ['reject']);

    final reopened = LocalJobs();
    addTearDown(reopened.dispose);
    await reopened.initialize();
    await reopened.retry(reopened.items.single);
    expect(reopened.items.single.id, id);
    expect(reopened.items.single.phase, LocalPhase.saved);
    expect(reopened.items.single.savedUri, newUri);
    expect(steps, ['reject', 'discard', 'encode', 'reserve', 'publish']);
  });

  test('selection and launch are restored as complete batches', () async {
    final root = await Directory.systemTemp.createTemp('sc-batch-');
    final journal = File('${root.path}/jobs.jsonl');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const media = MethodChannel('smartcompressor/media');
    const progress = MethodChannel('smartcompressor/media/progress');
    final uris = ['content://test/first', 'content://test/second'];
    List<String>? beforeLaunch;
    String? launchEntry;
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      switch (call.method) {
        case 'checkDestination':
          return null;
        case 'storageRoot':
          return root.path;
        case 'pick':
          return [
            for (final uri in uris)
              {'uri': uri, 'name': '${uri.split('/').last}.jpg'},
          ];
        case 'prepareMetadata':
        case 'stage':
          final entry = jsonDecode((await journal.readAsLines()).first) as Map;
          expect((entry['items'] as List).map((row) => row['uri']), uris);
          return {'mime': 'image/jpeg', 'sha256': 'a' * 64, 'bytes': 20};
        case 'prepareUse':
          return {
            'mime': 'image/jpeg',
            'sha256': 'a' * 64,
            'bytes': 20,
            'sourceMode': 'direct',
          };
        case 'beginForegroundWork':
          return true;
        case 'encode':
          launchEntry ??= (await journal.readAsLines())[beforeLaunch!.length];
          final entry = jsonDecode(launchEntry!) as Map;
          final rows = entry['items'] as List;
          expect(rows.map((row) => row['uri']), uris);
          expect(rows.map((row) => row['phase']), ['queued', 'queued']);
          expect(rows.map((row) => row['compact']), [true, true]);
          return {'smaller': false, 'sha256': 'b' * 64, 'bytes': 21};
        case 'readPeer':
        case 'endForegroundWork':
          return null;
        default:
          throw StateError('Unexpected media operation: ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(media, null);
      messenger.setMockMethodCallHandler(progress, null);
      root.deleteSync(recursive: true);
    });

    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    await jobs.select();
    expect(jobs.items.map((item) => item.phase), [
      LocalPhase.ready,
      LocalPhase.ready,
    ]);
    beforeLaunch = await journal.readAsLines();
    await jobs.start(
      photoCompact: true,
      videoCompact: true,
      keepPhotoMetadata: false,
    );
    expect(jobs.items.map((item) => item.phase), [
      LocalPhase.review,
      LocalPhase.review,
    ]);

    final prior = '${beforeLaunch.join('\n')}\n';
    final cut = launchEntry!.indexOf('},{') + 2;
    expect(cut, greaterThan(2));
    await journal.writeAsString(prior + launchEntry!.substring(0, cut));
    final interrupted = LocalJobs();
    addTearDown(interrupted.dispose);
    await interrupted.initialize();
    expect(await journal.readAsString(), prior);
    expect(interrupted.items.map((item) => item.phase), [
      LocalPhase.ready,
      LocalPhase.ready,
    ]);

    await journal.writeAsString('${launchEntry!}\n', mode: FileMode.append);
    final reopened = LocalJobs();
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.items.map((item) => item.phase), [
      LocalPhase.queued,
      LocalPhase.queued,
    ]);
    final report = (await reopened.diagnosticReport())!;
    final events = (jsonDecode(report.json) as Map)['events'] as List;
    expect(events.where((row) => row['phase'] == 'queued'), hasLength(2));
    expect(report.json, isNot(contains('content://test')));
  });

  for (final visible in [false, true]) {
    test(
      visible
          ? 'queue cancellation preserves a copy that has already been published'
          : 'queue cancellation clears a hidden publication and remaining work',
      () async {
        final root = await Directory.systemTemp.createTemp('sc-cancel-copy-');
        final journal = File('${root.path}/jobs.jsonl');
        const uri = 'content://media/external_primary/images/media/73';
        final ready = [
          for (final letter in ['a', 'b'])
            jsonEncode({
              'id': letter * 32,
              'phase': 'ready',
              'name': '$letter.jpg',
              'mime': 'image/jpeg',
              'sourceSha256': letter * 64,
            }),
        ].join('\n');
        await journal.writeAsString('$ready\n');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const media = MethodChannel('smartcompressor/media');
        const progress = MethodChannel('smartcompressor/media/progress');
        final publicationStarted = Completer<void>();
        final publication = Completer<Object?>();
        final releases = <String>[];
        var encodes = 0;
        var cancellationRequests = 0;
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        messenger.setMockMethodCallHandler(media, (call) async {
          switch (call.method) {
            case 'checkDestination':
              return null;
            case 'storageRoot':
              return root.path;
            case 'beginForegroundWork':
              return true;
            case 'encode':
              encodes++;
              return {'smaller': true, 'sha256': 'c' * 64, 'bytes': 20};
            case 'reservePublication':
              return uri;
            case 'publish':
              publicationStarted.complete();
              return publication.future;
            case 'cancelPublication':
              cancellationRequests++;
              expect(call.arguments['id'], 'a' * 32);
              expect(call.arguments['attempt'], isA<String>());
              return null;
            case 'release':
              releases.add(call.arguments['id'] as String);
              return null;
            case 'readPeer':
            case 'endForegroundWork':
              return null;
            default:
              throw StateError('Unexpected media operation: ${call.method}');
          }
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(media, null);
          messenger.setMockMethodCallHandler(progress, null);
          root.deleteSync(recursive: true);
        });

        final jobs = LocalJobs();
        addTearDown(jobs.dispose);
        await jobs.initialize();
        final run = jobs.start(
          photoCompact: false,
          videoCompact: false,
          keepPhotoMetadata: false,
        );
        await publicationStarted.future;
        expect(jobs.canCancel, isTrue);
        await jobs.cancel();
        expect(jobs.items.first.phase, LocalPhase.publishing);
        expect(jobs.items.last.phase, LocalPhase.cancelled);

        if (visible) {
          publication.complete({'uri': uri, 'name': 'a.jpg'});
        } else {
          publication.completeError(
            PlatformException(code: 'publication_cancelled'),
          );
        }
        await run;
        expect(
          jobs.items.first.phase,
          visible ? LocalPhase.saved : LocalPhase.cancelled,
        );
        expect(jobs.items.first.savedUri, visible ? uri : isNull);
        expect(cancellationRequests, 1);
        expect(encodes, 1);
        expect(releases, unorderedEquals(['a' * 32, 'b' * 32]));
      },
    );
  }
}
