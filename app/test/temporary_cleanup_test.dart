import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late String ownedRoot;
  late List<String> released;
  late Map<String, String> ids;
  String? failId;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sc-settings-cleanup-');
    ownedRoot = root.resolveSymbolicLinksSync();
    released = [];
    failId = null;
    ids = {};
    final rows = <Map<String, Object?>>[];
    for (final phase in [
      'saved',
      'skipped',
      'cancelled',
      'ready',
      'checking',
      'queued',
      'encoding',
      'sending',
      'onComputer',
      'receiving',
      'waiting',
      'review',
      'publishing',
      'failed',
      'cancelPending',
      'uncertain',
    ]) {
      final id = (rows.length + 1).toRadixString(16).padLeft(32, '0');
      ids[phase] = id;
      rows.add({
        'id': id,
        'phase': phase == 'uncertain' ? 'saved' : phase,
        'name': 'Fixture.jpg',
        'uri': 'content://fixture/source',
        if (phase == 'uncertain') 'originalState': 'uncertain',
        if (phase == 'cancelPending') 'peerKey': 'a' * 64,
      });
    }
    await File('${root.path}/jobs.jsonl').writeAsString(
      '${[
        ...rows.map(jsonEncode),
        jsonEncode({
          'hiddenHistory': [ids['skipped']],
        }),
      ].join('\n')}\n',
      flush: true,
    );
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'readPeer':
          return null;
        case 'release':
          final id = (call.arguments as Map)['id'] as String;
          released.add(id);
          if (id == failId) throw PlatformException(code: 'access');
          return null;
        default:
          fail('Unexpected operation ${call.method}');
      }
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(progress, null);
    if (root.resolveSymbolicLinksSync() != ownedRoot) {
      throw StateError('Fixture path changed');
    }
    await root.delete(recursive: true);
  });

  test(
    'cleanup includes hidden terminal records and preserves all live data',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      released.clear();
      final before = await File('${root.path}/jobs.jsonl').readAsBytes();
      expect(jobs.cleanableTemporaryJobs, 3);
      expect(await jobs.cleanCompletedTemporaryFiles(), (
        cleared: 3,
        failed: 0,
      ));
      expect(
        released,
        unorderedEquals([ids['saved'], ids['skipped'], ids['cancelled']]),
      );
      expect(released, isNot(contains(ids['uncertain'])));
      expect(await File('${root.path}/jobs.jsonl').readAsBytes(), before);
      expect(jobs.items, hasLength(16));
    },
  );

  test(
    'changed journal prevents cleanup from stale in-memory completion',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      released.clear();
      await File('${root.path}/jobs.jsonl').writeAsString(
        '{"external":true}\n',
        mode: FileMode.append,
        flush: true,
      );
      expect(await jobs.cleanCompletedTemporaryFiles(), isNull);
      expect(released, isEmpty);
      expect(jobs.error, contains('Журнал заданий'));
      expect(jobs.canReadHistory, isFalse);
    },
  );

  test('partial cleanup reports failure and can be repeated', () async {
    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    released.clear();
    failId = ids['saved'];
    expect(await jobs.cleanCompletedTemporaryFiles(), (cleared: 2, failed: 1));
    expect(released, hasLength(3));
    failId = null;
    expect(await jobs.cleanCompletedTemporaryFiles(), (cleared: 3, failed: 0));
    expect(
      jobs.items.singleWhere((item) => item.id == ids['saved']).phase,
      LocalPhase.saved,
    );
  });

  test(
    'an interior journal change is detected even with the same length and tail',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      released.clear();
      final journal = File('${root.path}/jobs.jsonl');
      final before = await journal.readAsString();
      final edited = before.replaceFirst('"phase":"saved"', '"phase":"ready"');
      expect(edited.length, before.length);
      await journal.writeAsString(edited, flush: true);
      expect(await jobs.cleanCompletedTemporaryFiles(), isNull);
      expect(released, isEmpty);
      expect(jobs.error, contains('Журнал заданий'));
    },
  );

  test(
    'streams a large UTF-8 batch, drops a torn tail and tracks new appends',
    () async {
      final journal = File('${root.path}/jobs.jsonl');
      final id = ids['saved']!;
      final name = 'Фото ${'я' * 40000}.jpg';
      final row = {
        'id': id,
        'phase': 'saved',
        'name': name,
        'uri': 'content://fixture/saved',
      };
      final committed = utf8.encode(
        '${jsonEncode({
          'items': [row],
        })}\r\n',
      );
      await journal.writeAsBytes([...committed, 0xe2, 0x82], flush: true);

      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      expect(jobs.items.single.name, name);
      expect(await journal.readAsBytes(), committed);
      expect(await jobs.setHistoryHidden({id}, true), isTrue);
      expect(jobs.visibleItems, isEmpty);
      expect(await jobs.cleanCompletedTemporaryFiles(), (
        cleared: 1,
        failed: 0,
      ));

      final bytes = await journal.readAsBytes();
      final edited = utf8.decode(bytes).replaceFirst('Фото', 'Копя');
      expect(utf8.encode(edited).length, bytes.length);
      await journal.writeAsString(edited, flush: true);
      released.clear();
      expect(await jobs.cleanCompletedTemporaryFiles(), isNull);
      expect(released, isEmpty);
    },
  );
}
