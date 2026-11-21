import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/media_catalog.dart';
import 'package:smart_compressor/media_picker_page.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/media_limits.dart';
import 'package:smart_compressor/media_viewer.dart';

class HistoryCatalog extends MediaCatalog {
  bool same = true;
  int previews = 0;
  @override
  Future<CatalogAccess> access() async =>
      const CatalogAccess(images: 'full', videos: 'full');
  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async => const CatalogPage(
    items: [
      MediaEntry(
        uri: 'content://media/external/images/media/1',
        name: 'Original.jpg',
        mime: 'image/jpeg',
        bytes: 100,
        modified: 1700000000,
      ),
      MediaEntry(
        uri: 'content://media/external/images/media/2',
        name: 'Copy.jpg',
        mime: 'image/jpeg',
        bytes: 40,
      ),
      MediaEntry(
        uri: 'content://media/external/images/media/3',
        name: 'Pending.jpg',
        mime: 'image/jpeg',
        bytes: 100,
      ),
      MediaEntry(
        uri: 'content://media/external/images/media/4',
        name: 'Wrong.tiff',
        mime: 'image/tiff',
      ),
    ],
    hasMore: false,
  );
  @override
  Future<Uint8List?> thumbnail(String uri) async => null;
  @override
  Future<bool> matchesHistory(MediaEntry entry, CatalogHistory history) async =>
      same;
  @override
  Future<void> cancelHistoryChecks() async {}
  @override
  Future<void> preview(MediaEntry entry) async {
    previews++;
  }
}

class SlowReviewCatalog extends HistoryCatalog {
  final response = Completer<List<Map<String, Object?>>>();
  @override
  Future<List<Map<String, Object?>>> resolve(
    List<String> uris, {
    bool Function()? cancelled,
  }) => response.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  testWidgets(
    'cancelling access checks keeps selection and ignores a late reply',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final catalog = SlowReviewCatalog();
      await tester.pumpWidget(
        MaterialApp(home: MediaPickerPage(catalog: catalog)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original.jpg'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Продолжить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Отменить проверку доступа'));
      await tester.pumpAndSettle();
      catalog.response.complete([
        {'uri': 'content://media/external/images/media/1'},
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(MediaPickerPage), findsOneWidget);
      expect(find.textContaining('Выбрано: 1 ·'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Продолжить'),
            )
            .onPressed,
        isNotNull,
      );
    },
  );
  test(
    '45 explicit choices resolve in bounded batches with no truncation',
    () async {
      final sizes = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final uris = (call.arguments['uris'] as List).cast<String>();
        sizes.add(uris.length);
        return uris.map((uri) => {'uri': uri}).toList();
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final uris = List.generate(45, (i) => 'content://media/$i');
      final rows = await const MediaCatalog().resolve(uris);
      expect(rows.map((row) => row['uri']), uris);
      expect(sizes, [20, 20, 5]);
    },
  );

  test(
    'system fallback stages every choice and durable history survives restart',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'sc-picker-regression-',
      );
      final staged = <String>[];
      const progress = MethodChannel('smartcompressor/media/progress');
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'storageRoot':
            return root.path;
          case 'readPeer':
            return null;
          case 'pick':
            return List.generate(
              25,
              (i) => {
                'uri': 'content://test/$i',
                'name': '$i.jpg',
                'mime': 'image/jpeg',
              },
            );
          case 'prepareMetadata':
          case 'stage':
            staged.add(call.arguments['uri'] as String);
            return {'mime': 'image/jpeg', 'bytes': 100, 'sha256': 'a' * 64};
          default:
            return null;
        }
      });
      final jobs = LocalJobs();
      var disposed = false;
      try {
        await jobs.initialize();
        await jobs.select();
        expect(jobs.error, isNull);
        expect(staged, hasLength(25));
        expect(
          jobs.visibleItems.where((item) => item.phase == LocalPhase.ready),
          hasLength(25),
        );
        jobs.dispose();
        disposed = true;
        final record = {
          'id': 'c' * 32,
          'attempt': 'd' * 32,
          'phase': 'saved',
          'uri': 'content://media/external/images/media/1',
          'savedUri': 'content://media/external/images/media/2',
          'sourceBytes': 100,
          'outputBytes': 40,
          'sourceSha256': 'a' * 64,
          'resultSha256': 'b' * 64,
        };
        await File('${root.path}/jobs.jsonl').writeAsString(
          '${jsonEncode(record)}\n',
          mode: FileMode.append,
          flush: true,
        );
        final restarted = LocalJobs();
        try {
          await restarted.initialize();
          final history = catalogHistory(restarted.visibleItems);
          expect(history[record['uri']]?.digest, 'a' * 64);
          expect(history[record['savedUri']]?.digest, 'b' * 64);
          expect(history[record['savedUri']]?.label, 'Записан как результат');
          expect(
            catalogHistory([
              LocalItem({...record, 'outputBytes': 120}),
            ]).values.every((item) => item.digest == null),
            isTrue,
          );
        } finally {
          restarted.dispose();
        }
      } finally {
        if (!disposed) jobs.dispose();
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(progress, null);
        await root.delete(recursive: true);
      }
    },
  );

  test('large stream budgets keep legacy peers and 64-bit quota checks', () {
    final bytes = 5 * 1024 * 1024 * 1024;
    final capabilities = <String, dynamic>{
      'media': ['video/mp4'],
      'profiles': ['quality'],
      'photoMetadata': ['strip'],
      'maxBytes': maxMediaBytes,
      'outputReserveBytes': mediaOutputReserve,
      'available': 2 * bytes + 32,
      'reserveBytes': 32,
      'quotaAvailable': 2 * bytes,
    };
    void check(Map<String, dynamic> values) => CompanionClient.checkInput(
      values,
      mime: 'video/mp4',
      profile: 'quality',
      hasAudio: false,
      bytes: bytes,
    );
    check(capabilities);
    expect(
      () => check({...capabilities, 'available': 2 * bytes + 31}),
      throwsA(isA<CompanionError>().having((e) => e.code, 'code', 'no_space')),
    );
    expect(
      () => check({...capabilities, 'quotaAvailable': 2 * bytes - 1}),
      throwsA(
        isA<CompanionError>().having((e) => e.code, 'code', 'companion_quota'),
      ),
    );
    expect(
      () => check({
        ...capabilities,
        'maxBytes': 256 * 1024 * 1024,
        'outputReserveBytes': null,
      }),
      throwsA(
        isA<CompanionError>().having((e) => e.code, 'code', 'file_limit'),
      ),
    );
  });

  testWidgets(
    'only byte-confirmed success is hidden; preview and filters keep choices',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final catalog = HistoryCatalog();
      const viewer = MethodChannel('smartcompressor/viewer');
      messenger.setMockMethodCallHandler(
        viewer,
        (_) async => throw PlatformException(code: 'access'),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(viewer, null));
      final record = LocalItem({
        'id': 'a',
        'attempt': 'b',
        'phase': 'saved',
        'uri': 'content://media/external/images/media/1',
        'savedUri': 'content://media/external/images/media/2',
        'sourceBytes': 100,
        'outputBytes': 40,
        'sourceSha256': 'a' * 64,
        'resultSha256': 'b' * 64,
      });
      await tester.pumpWidget(
        MaterialApp(
          home: MediaPickerPage(
            catalog: catalog,
            history: catalogHistory([record]),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Original.jpg'), findsNothing);
      expect(find.text('Copy.jpg'), findsNothing);
      expect(find.text('Pending.jpg'), findsOneWidget);
      expect(find.text('Wrong.tiff'), findsNothing);
      await tester.tap(find.byKey(const Key('show-compressed')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Original.jpg'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('Original.jpg'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewerPage), findsOneWidget);
      expect(
        catalog.previews,
        0,
        reason: 'External launch requires its own explicit action',
      );
      await tester.tap(find.text('Во внешнем приложении'));
      await tester.pumpAndSettle();
      expect(catalog.previews, 1);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Просмотр').first);
      await tester.pumpAndSettle();
      expect(find.byType(MediaViewerPage), findsOneWidget);
      await tester.tap(find.text('Во внешнем приложении'));
      await tester.pumpAndSettle();
      expect(catalog.previews, 2);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('show-compressed')));
      await tester.pumpAndSettle();
      expect(
        find.text('Original.jpg'),
        findsOneWidget,
      ); // selected files never disappear
      expect(find.text('Copy.jpg'), findsNothing);
      catalog.same = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.text('Copy.jpg'),
        findsOneWidget,
      ); // reused/modified URI stays visible
      expect(find.textContaining('Выбрано: 1 ·'), findsOneWidget);
    },
  );
}
