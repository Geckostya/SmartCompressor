import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late String owned;
  late File journal;
  late LocalJobs jobs;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) move;
  late bool cancelled;
  late Future<Object?> Function(MethodCall) restage;
  final id = 'a' * 32, attempt = 'b' * 32, digest = 'c' * 64;
  const old = GalleryDestination(parent: 'Pictures', album: 'Old');
  const next = GalleryDestination(parent: 'DCIM', album: 'Новая копия');
  const oldUri = 'content://media/external_primary/images/media/71';
  const newUri = 'content://media/external_primary/images/media/72';

  Map<String, Object?> record() => {
    'id': id,
    'attempt': attempt,
    'uri': 'content://fixture/original',
    'name': 'Исходник.jpg',
    'phase': 'failed',
    'failedAt': 'publishing',
    'mime': 'image/jpeg',
    'sourceSha256': 'd' * 64,
    'sourceBytes': 2000,
    'outputBytes': 1000,
    'resultSha256': digest,
    'publicationValidation': 2,
    'publicationManaged': true,
    'publicationUri': oldUri,
    'destination': old.toJson(),
    'savedUri': 'content://fixture/stale-unverified',
  };

  setUp(() async {
    root = Directory.systemTemp.createTempSync('sc-block3-journal-');
    owned = root.resolveSymbolicLinksSync();
    journal = File('${root.path}/jobs.jsonl')
      ..writeAsStringSync('${jsonEncode(record())}\n');
    calls = [];
    cancelled = false;
    move = (_) async => {'status': 'changed'};
    restage = (_) async => {'sha256': 'd' * 64};
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'pick':
          return [
            {
              'uri': 'content://fixture/restored',
              'name': 'Исходник.jpg',
              'mime': 'image/jpeg',
            },
          ];
        case 'stage':
          return restage(call);
        case 'storageRoot':
          return root.path;
        case 'readPeer':
        case 'checkDestination':
        case 'endForegroundWork':
        case 'release':
          return null;
        case 'beginForegroundWork':
          return true;
        case 'cancelPublication':
          cancelled = true;
          return null;
        case 'changePublicationDestination':
          final row = jsonDecode(journal.readAsLinesSync().last) as Map;
          expect(row['destinationChange'], isNotNull);
          expect(row['phase'], 'publishing');
          expect(row['attempt'], attempt);
          expect(row['resultSha256'], digest);
          if (cancelled) throw PlatformException(code: 'publication_cancelled');
          return move(call);
        case 'reservePublication':
          expect((call.arguments as Map)['destination'], next.toJson());
          return newUri;
        case 'publish':
          expect((call.arguments as Map)['publicationUri'], newUri);
          return {
            'uri': newUri,
            'name': 'Сохранённая.jpg',
            'location': next.relative,
          };
        default:
          fail('Unexpected operation: ${call.method}');
      }
    });
    jobs = LocalJobs();
    await jobs.initialize();
  });
  tearDown(() {
    jobs.dispose();
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(progress, null);
    if (root.resolveSymbolicLinksSync() != owned) {
      throw StateError('Fixture changed');
    }
    root.deleteSync(recursive: true);
  });

  test('change persists intent before native work, keeps codec attempt and blocks stale original URI', () async {
    expect(jobs.items.single.canReviewOriginal, isFalse);
    await jobs.changeDestination(jobs.items.single, next);
    final item = jobs.items.single;
    expect(item.phase, LocalPhase.saved);
    expect(item.attempt, attempt);
    expect(item.data['resultSha256'], digest);
    expect(item.savedUri, newUri);
    expect(item.destination.toJson(), next.toJson());
    expect(item.destinationChange, isNull);
    expect(
      calls.where((c) => c.method == 'changePublicationDestination'),
      hasLength(1),
    );
    expect(
      calls.any((c) => c.method == 'encode' || c.method == 'verifyReturn'),
      isFalse,
    );
  });

  test('lost change reply reuses the same operation after reopening and publishes once', () async {
    String? operation;
    var tries = 0;
    move = (call) async {
      final current = (call.arguments as Map)['operation'] as String;
      operation ??= current;
      expect(current, operation);
      if (tries++ == 0) {
        throw PlatformException(
          code: 'publish_failed',
          message: 'Сбой после фиксации смены',
        );
      }
      return {'status': 'changed'};
    };
    await jobs.changeDestination(jobs.items.single, next);
    expect(jobs.items.single.phase, LocalPhase.failed);
    expect(jobs.items.single.destinationChange, isNotNull);
    expect(jobs.items.single.canReviewOriginal, isFalse);
    expect(calls.any((c) => c.method == 'reservePublication'), isFalse);
    jobs.dispose();
    jobs = LocalJobs();
    await jobs.initialize();
    await jobs.retry(jobs.items.single);
    expect(jobs.items.single.phase, LocalPhase.saved);
    expect(jobs.items.single.savedUri, newUri);
    expect(calls.where((c) => c.method == 'publish'), hasLength(1));
    expect(tries, 2);
  });

  test(
    'already published old copy is adopted without allocating another',
    () async {
      move = (_) async => {
        'status': 'published',
        'uri': oldUri,
        'sha256': digest,
        'name': 'Прежняя.jpg',
        'location': old.relative,
      };
      await jobs.changeDestination(jobs.items.single, next);
      expect(jobs.items.single.phase, LocalPhase.saved);
      expect(jobs.items.single.savedUri, oldUri);
      expect(jobs.items.single.destination.toJson(), old.toJson());
      expect(
        calls.any(
          (c) => c.method == 'reservePublication' || c.method == 'publish',
        ),
        isFalse,
      );
    },
  );

  test(
    'unconfirmed native result does not permit deleting the original',
    () async {
      move = (_) async => {
        'status': 'published',
        'uri': oldUri,
        'sha256': 'e' * 64,
      };
      await jobs.changeDestination(jobs.items.single, next);
      expect(jobs.items.single.phase, LocalPhase.failed);
      expect(jobs.items.single.canReviewOriginal, isFalse);
      expect(jobs.items.single.destinationChange, isNotNull);
    },
  );

  test('journal failure prevents native retirement', () async {
    journal.renameSync('${root.path}/before.jsonl');
    await jobs.changeDestination(jobs.items.single, next);
    expect(jobs.error, isNotNull);
    expect(
      calls.any((c) => c.method == 'changePublicationDestination'),
      isFalse,
    );
    expect(jobs.items.single.destination.toJson(), old.toJson());
  });

  test(
    'failed change can be cancelled without allocating a new copy',
    () async {
      move = (_) async => throw PlatformException(code: 'publish_failed');
      await jobs.changeDestination(jobs.items.single, next);
      await jobs.cancelItem(jobs.items.single);
      expect(jobs.items.single.phase, LocalPhase.cancelled);
      expect(calls.any((c) => c.method == 'reservePublication'), isFalse);
    },
  );

  test(
    'saved and stale-attempt items cannot change publication destination',
    () async {
      final saved = LocalItem({
        ...record(),
        'phase': 'saved',
        'savedUri': newUri,
      });
      expect(saved.canChangeDestination, isFalse);
      await jobs.changeDestination(
        LocalItem({...record(), 'attempt': 'f' * 32}),
        next,
      );
      expect(
        calls.any((c) => c.method == 'changePublicationDestination'),
        isFalse,
      );
    },
  );

  test('reselecting the same source after a mismatch resumes publication with the same attempt', () async {
    final row = {
      ...record(),
      'errorCode': 'source_changed',
      'publicationValidation': 1,
      'destinationChange': {
        'operation': 'e' * 32,
        'destination': next.toJson(),
      },
    };
    journal.writeAsStringSync('${jsonEncode(row)}\n', flush: true);
    jobs.dispose();
    jobs = LocalJobs();
    await jobs.initialize();
    var tries = 0;
    restage = (call) async {
      expect((call.arguments as Map)['expectedDigest'], 'd' * 64);
      if (tries++ == 0) {
        throw PlatformException(code: 'source_mismatch');
      }
      return {'sha256': 'd' * 64};
    };
    await jobs.reselectSource(jobs.items.single);
    expect(jobs.items.single.phase, LocalPhase.failed);
    expect(jobs.items.single.data['failedAt'], 'publishing');
    expect(jobs.items.single.needsSourceSelection, isTrue);
    await jobs.reselectSource(jobs.items.single);
    expect(jobs.items.single.phase, LocalPhase.saved);
    expect(jobs.items.single.attempt, attempt);
    expect(
      calls.any((c) => c.method == 'encode' || c.method == 'verifyReturn'),
      isFalse,
    );
    expect(
      calls.where((c) => c.method == 'changePublicationDestination'),
      hasLength(1),
    );
  });
}
