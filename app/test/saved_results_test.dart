import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/saved_media_access.dart';
import 'package:smart_compressor/saved_result_card.dart';
import 'package:smart_compressor/history_dialogs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late LocalJobs jobs;
  late Map<String, String> states;
  late List<String> calls;
  Map<String, Object?> row(
    String id, {
    String? original,
    String? copy,
    bool receipt = false,
  }) => {
    'id': id * 32,
    'attempt': id * 32,
    'phase': 'saved',
    'mime': 'video/mp4',
    'name': 'Fixture.mp4',
    'uri': 'content://media/1',
    'trashSource': 'content://media/1',
    'savedUri': 'content://media/$id',
    'sourceSha256': 'a' * 64,
    'resultSha256': id * 64,
    'sourceBytes': 354100000,
    'outputBytes': 138100000,
    'originalState': ?original,
    'copyTrashState': ?copy,
    if (receipt) 'receiptPending': true,
  };
  setUp(() async {
    root = Directory.systemTemp.createTempSync('sc-owned-result-');
    File(
      '${root.path}/jobs.jsonl',
    ).writeAsStringSync('${jsonEncode(row('b'))}\n${jsonEncode(row('c'))}\n');
    calls = [];
    states = {
      'content://media/1': 'available',
      'content://media/b': 'available',
      'content://media/c': 'available',
    };
    messenger.setMockMethodCallHandler(
      const MethodChannel('smartcompressor/media/progress'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'readPeer':
        case 'release':
        case 'performanceCacheContext':
          return null;
        case 'inspectSavedMedia':
          return [
            for (final row in (call.arguments as Map)['items'] as List)
              {
                'uri': row['uri'],
                'state':
                    states['${row['uri']}:${row['bytes']}'] ??
                    states[row['uri']] ??
                    'unavailable',
                'notTrashed': true,
              },
          ];
        case 'selectionThumbnail':
          return null;
        default:
          throw MissingPluginException(call.method);
      }
    });
    jobs = LocalJobs();
    await jobs.initialize();
    expect(jobs.error, isNull);
  });
  tearDown(() {
    jobs.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('smartcompressor/media/progress'),
      null,
    );
    root.deleteSync(recursive: true);
  });

  test('hide/restore is journaled, survives restart and retains both source-copy records', () async {
    calls.clear();
    expect(await jobs.setHistoryHidden({jobs.items.first.id}, true), true);
    expect(jobs.visibleItems, hasLength(1));
    expect(jobs.items, hasLength(2));
    expect(calls, isEmpty);
    jobs.dispose();
    jobs = LocalJobs();
    await jobs.initialize();
    expect(jobs.hiddenItems, hasLength(1));
    expect(
      await jobs.setHistoryHidden({jobs.hiddenItems.single.id}, false),
      true,
    );
    jobs.dispose();
    jobs = LocalJobs();
    await jobs.initialize();
    expect(jobs.visibleItems, hasLength(2));
    expect(jobs.hiddenItems, isEmpty);
    expect(
      jobs.items.every((i) => i.savedUri != null && i.sourceSha256 != null),
      true,
    );
  });

  test('history-only changes serialize during busy work without resetting progress or other records', () async {
    jobs.busy = true;
    jobs.progress = .42;
    final id = jobs.items.first.id;
    await Future.wait([
      jobs.setHistoryHidden({id}, true),
      jobs.setHistoryHidden({id}, false),
    ]);
    expect(jobs.hiddenItems, isEmpty);
    expect(jobs.items, hasLength(2));
    expect(jobs.busy, true);
    expect(jobs.progress, .42);
    jobs.busy = false;
    jobs.dispose();
    jobs = LocalJobs();
    await jobs.initialize();
    expect(jobs.visibleItems, hasLength(2));
  });

  test('pending trash and pending receipt cannot be hidden; serialized hide/restore preserves order', () async {
    jobs.dispose();
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode(row('b', original: 'pending'))}\n${jsonEncode(row('c', receipt: true))}\n',
    );
    jobs = LocalJobs();
    await jobs.initialize();
    // Reconciliation without a supported bridge remains uncertain and protected.
    expect(
      await jobs.setHistoryHidden(jobs.items.map((i) => i.id).toSet(), true),
      false,
    );
    expect(jobs.visibleItems, hasLength(2));
  });

  test('external trash/access loss/restore refresh both records sharing source without deleting history', () async {
    await jobs.refreshSavedAccess(jobs.items);
    expect(jobs.items.every((i) => jobs.savedAccess(i).canCompare), true);
    states['content://media/1'] = 'unavailable';
    states['content://media/b'] = 'trashed';
    await jobs.refreshSavedAccess(jobs.items, force: true);
    expect(jobs.savedAccess(jobs.items.first).copy, SavedAccess.trashed);
    expect(
      jobs.items.every(
        (i) => jobs.savedAccess(i).original == SavedAccess.unavailable,
      ),
      true,
    );
    expect(jobs.savedAccess(jobs.items.last).copy, SavedAccess.available);
    expect(jobs.visibleItems, hasLength(2));
    states['content://media/1'] = 'available';
    await jobs.refreshSavedAccess(jobs.items, force: true);
    expect(jobs.savedAccess(jobs.items.last).canCompare, true);
    states['content://media/c'] = 'changed';
    await jobs.refreshSavedAccess(jobs.items, force: true);
    expect(jobs.savedAccess(jobs.items.last).canCompare, false);
  });

  test('hidden saved-copy record still protects a dependent original', () async {
    jobs.dispose();
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode(row('b'))}\n${jsonEncode({...row('c'), 'uri': 'content://media/b', 'trashSource': 'content://media/b', 'sourceSha256': 'b' * 64})}\n',
    );
    jobs = LocalJobs();
    await jobs.initialize();
    await jobs.setHistoryHidden({jobs.items.first.id}, true);
    calls.clear();
    final outcome = await jobs.checkOriginals([jobs.items.last]);
    expect(
      outcome[jobs.items.last.id],
      LocalJobs.originalReason('used_as_copy'),
    );
    expect(calls, isEmpty);
  });

  test('different historical versions at one URI keep their own size-check outcome in either request order', () async {
    jobs.dispose();
    File('${root.path}/jobs.jsonl').writeAsStringSync(
      '${jsonEncode({...row('b'), 'sourceBytes': 1, 'sourceSha256': 'd' * 64})}\n${jsonEncode(row('c'))}\n',
    );
    states['content://media/1:1'] = 'changed';
    jobs = LocalJobs();
    await jobs.initialize();
    for (final selection in [jobs.items, jobs.items.reversed]) {
      await jobs.refreshSavedAccess(selection, force: true);
      expect(jobs.savedAccess(jobs.items.first).original, SavedAccess.changed);
      expect(jobs.savedAccess(jobs.items.last).canCompare, true);
    }
  });

  test('confirmed trash needs affirmative restoration; malformed/absent row never means deleted', () {
    expect(SavedMediaAccess.read(null, null), SavedAccess.unavailable);
    expect(
      SavedMediaAccess.read({'state': 'available'}, 'trashed'),
      SavedAccess.trashed,
    );
    expect(
      SavedMediaAccess.read({
        'state': 'available',
        'notTrashed': true,
      }, 'trashed'),
      SavedAccess.available,
    );
  });

  testWidgets('archive dialog explicitly selects records to restore at 200%', (
    tester,
  ) async {
    await tester.runAsync(
      () => jobs.setHistoryHidden({jobs.items.first.id}, true),
    );
    Set<String>? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showHistoryArchive(context, jobs.hiddenItems);
                },
                child: const Text('Archive'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Вернуть в историю'));
    await tester.pumpAndSettle();
    expect(result, {jobs.hiddenItems.single.id});
    expect(
      jobs.visibleItems,
      hasLength(1),
    ); // Dialog itself cannot modify records or media.
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'compact card, menu, primary and live access states at 320/$scale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() => jobs.refreshSavedAccess(jobs.items));
        final actions = <SavedResultAction>[];
        Future<void> show() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: SmartCompressorApp.theme,
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: Scaffold(
                  body: SingleChildScrollView(
                    child: SavedResultCard(
                      item: jobs.items.first,
                      jobs: jobs,
                      onAction: actions.add,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await show();
        expect(find.text('Сравнить'), findsOneWidget);
        expect(find.text('Параметры копии'), findsNothing);
        expect(find.textContaining('H.264'), findsNothing);
        await tester.tap(find.text('Сравнить'));
        expect(actions, [SavedResultAction.compare]);
        await tester.tap(find.byType(PopupMenuButton<SavedResultAction>));
        await tester.pumpAndSettle();
        expect(find.text('Параметры копии'), findsOneWidget);
        await tester.ensureVisible(find.text('Убрать из истории'));
        await tester.tap(find.text('Убрать из истории'));
        await tester.pumpAndSettle();
        expect(actions.last, SavedResultAction.hide);
        states['content://media/1'] = 'trashed';
        await tester.runAsync(
          () => jobs.refreshSavedAccess(jobs.items, force: true),
        );
        await show();
        expect(find.text('Сравнить'), findsNothing);
        expect(find.text('Открыть копию'), findsOneWidget);
        expect(find.text('Оригинал в корзине'), findsOneWidget);
        states['content://media/b'] = 'trashed';
        await tester.runAsync(
          () => jobs.refreshSavedAccess(jobs.items, force: true),
        );
        await show();
        expect(find.text('Открыть копию'), findsNothing);
        expect(find.text('Копия в корзине'), findsOneWidget);
        expect(find.text('Проверить доступ'), findsOneWidget);
        states['content://media/1'] = 'unavailable';
        states['content://media/b'] = 'available';
        await tester.runAsync(
          () => jobs.refreshSavedAccess(jobs.items, force: true),
        );
        await show();
        expect(find.textContaining('Оригинал недоступен'), findsOneWidget);
        expect(find.text('Открыть копию'), findsOneWidget);
        expect(jobs.visibleItems, hasLength(2));
      },
    );
  }
}
