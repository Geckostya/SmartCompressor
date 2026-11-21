import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media'),
      events = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late LocalJobs jobs;
  late List<MethodCall> calls;
  String state = 'denied';
  Map<String, Object?> row(String id, int copy, {String? pending}) => {
    'id': id * 32,
    'attempt': id * 32,
    'phase': 'saved',
    'mime': 'video/mp4',
    'name': 'Original.mp4',
    'uri': 'content://media/external_primary/video/media/1',
    'trashSource': 'content://media/external_primary/video/media/1',
    'sourceSha256': 'a' * 64,
    'resultSha256': id * 64,
    'savedUri': 'content://media/external_primary/video/media/$copy',
    'copyTrashState': ?pending,
  };
  setUp(() async {
    root = Directory.systemTemp.createTempSync('sc-owned-trash-');
    calls = [];
    state = 'denied';
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode(row('b', 2))}\n${jsonEncode(row('c', 3))}\n',
    );
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'release':
        case 'readPeer':
          return null;
        case 'checkTrash':
          return [
            for (final item in (call.arguments as Map)['items'] as List)
              {'id': (item as Map)['id'], 'state': 'eligible'},
          ];
        case 'trashOriginals':
        case 'reconcileTrash':
          return [
            for (final item in (call.arguments as Map)['items'] as List)
              {'id': (item as Map)['id'], 'state': state},
          ];
        default:
          fail(
            'No permanent-delete or unrelated bridge call is allowed: ${call.method}',
          );
      }
    });
    jobs = LocalJobs();
    await jobs.initialize();
  });
  tearDown(() {
    jobs.dispose();
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(events, null);
    root.deleteSync(recursive: true);
  });

  test(
    'one confirmed original trash updates both same-source result cards',
    () async {
      state = 'trashed';
      await jobs.trashOriginals([jobs.items.first]);
      expect(
        jobs.items.every((item) => item.originalState == 'trashed'),
        isTrue,
      );
      expect(jobs.items.every((item) => item.copyTrashState == null), isTrue);
      expect(
        (calls.singleWhere((e) => e.method == 'trashOriginals').arguments
            as Map)['items'],
        hasLength(1),
      );
    },
  );
  test('compressed-copy request targets only the chosen output; denial preserves both copies', () async {
    final selected = jobs.items.first;
    await jobs.trashCopy(selected);
    final request =
        (((calls.lastWhere((e) => e.method == 'trashOriginals').arguments
                        as Map)['items']
                    as List)
                .single
            as Map);
    expect(request['target'], selected.savedUri);
    expect(request['source'], selected.savedUri);
    expect(request['sourceHash'], selected.data['resultSha256']);
    expect(request['copyOnly'], true);
    expect(request['lossConfirmed'], true);
    expect(jobs.items.first.copyTrashState, 'denied');
    expect(jobs.items.last.copyTrashState, isNull);
    expect(jobs.items.every((item) => item.originalState == null), isTrue);
  });
  test('trashing one output after original trash retains the other output and its history', () async {
    state = 'trashed';
    await jobs.trashOriginals([jobs.items.first]);
    await jobs.trashCopy(jobs.items.first);
    expect(jobs.items.first.copyTrashState, 'trashed');
    expect(jobs.items.first.canReviewOriginal, false);
    expect(jobs.items.first.canTrashCopy, false);
    expect(jobs.items.last.copyTrashState, isNull);
    expect(jobs.items.last.canTrashCopy, true);
    expect(
      jobs.items.last.savedUri,
      'content://media/external_primary/video/media/3',
    );
    expect(jobs.items.every((item) => item.phase == LocalPhase.saved), true);
  });
  test('restart reconciles only pending output without creating another system prompt', () async {
    jobs.dispose();
    calls.clear();
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode(row('b', 2, pending: 'pending'))}\n${jsonEncode(row('c', 3))}\n',
    );
    state = 'trashed';
    jobs = LocalJobs();
    await jobs.initialize();
    expect(calls.where((e) => e.method == 'trashOriginals'), isEmpty);
    final request =
        (((calls.singleWhere((e) => e.method == 'reconcileTrash').arguments
                        as Map)['items']
                    as List)
                .single
            as Map);
    expect(request['copyOnly'], true);
    expect(request['target'], jobs.items.first.savedUri);
    expect(jobs.items.first.copyTrashState, 'trashed');
    expect(jobs.items.last.copyTrashState, isNull);
  });
}
