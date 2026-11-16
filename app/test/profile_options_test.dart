import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/gallery_destination.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late String ownedRoot;
  late List<MethodCall> operations;
  Completer<void>? encodingWait;
  bool destinationUnavailable = false;
  bool reportFacts = false;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sc-profile-options-');
    ownedRoot = root.resolveSymbolicLinksSync();
    operations = [];
    encodingWait = null;
    destinationUnavailable = false;
    reportFacts = false;
    await File('${root.path}/jobs.jsonl').writeAsString(
      [
        {
          'id': 'a' * 32,
          'phase': 'ready',
          'name': 'Фото.jpg',
          'uri': 'content://fixture/photo',
          'mime': 'image/jpeg',
          'sourceBytes': 1000,
          'sourceSha256': 'c' * 64,
          'width': 64,
          'height': 40,
        },
        {
          'id': 'b' * 32,
          'phase': 'ready',
          'name': 'Видео.mp4',
          'uri': 'content://fixture/video',
          'mime': 'video/mp4',
          'sourceBytes': 2000,
          'sourceSha256': 'd' * 64,
          'width': 64,
          'height': 40,
          'hasAudio': true,
        },
      ].map((row) => '${jsonEncode(row)}\n').join(),
      flush: true,
    );
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      operations.add(call);
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'readPreferences':
          return const AppPreferences(
            keepPhotoMetadata: false,
            keepVideoMetadata: false,
          ).encode();
        case 'writePreferences':
          return null;
        case 'selectionThumbnail':
          return null;
        case 'readPeer':
          return jsonEncode({
            'address': 'https://127.0.0.1:1',
            'pin': 'e' * 64,
            'token': 'f' * 43,
          });
        case 'beginForegroundWork':
          return true;
        case 'endForegroundWork':
        case 'checkDestination':
          if (destinationUnavailable) {
            throw PlatformException(
              code: 'destination_unavailable',
              message: 'Накопитель недоступен',
            );
          }
          return null;
        case 'checkLocalVideo':
        case 'release':
          return null;
        case 'reservePublication':
          return 'content://fixture/copy';
        case 'publish':
          final args = call.arguments as Map;
          final target = args['destination'] as Map;
          return {
            'uri': 'content://fixture/copy',
            'name': 'copy.jpg',
            'location': '${target['parent']}/${target['album']}/',
          };
        case 'encode':
          if (encodingWait != null) await encodingWait!.future;
          final isVideo = (call.arguments as Map)['id'] == 'b' * 32;
          final facts = {
            'schema': 1,
            'mime': isVideo ? 'video/mp4' : 'image/jpeg',
            'width': 64,
            'height': 40,
            'encodedWidth': 64,
            'encodedHeight': 40,
            'hasAudio': isVideo,
            'hasDate': false,
            'hasLocation': false,
            if (isVideo) ...{
              'durationMs': 4000,
              'frameCount': 120,
              'audioChannels': 2,
              'audioSampleRate': 48000,
            },
          };

          return {
            if (reportFacts) 'media': {...facts, 'secret': 'excluded'},
            if (reportFacts) 'sourceMedia': {...facts, 'hasDate': true},
            'bytes': 500,
            'sha256': '1' * 64,
            'smaller': false,
            'hasDate': (call.arguments as Map)['keepPhotoMetadata'],
            'hasLocation': false,
          };
        default:
          fail('Unexpected operation ${call.method}');
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(media, null);
    messenger.setMockMethodCallHandler(progress, null);
    if (root.resolveSymbolicLinksSync() != ownedRoot) {
      throw StateError('Fixture path changed');
    }
    root.deleteSync(recursive: true);
  });

  test(
    'a video does not inherit the JPEG metadata policy in a mixed batch',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: true,
      );
      final encodes = operations
          .where((call) => call.method == 'encode')
          .toList();
      expect(encodes, hasLength(2));
      final photo = encodes.singleWhere(
        (call) => (call.arguments as Map)['id'] == 'a' * 32,
      );
      final video = encodes.singleWhere(
        (call) => (call.arguments as Map)['id'] == 'b' * 32,
      );
      expect((photo.arguments as Map)['keepPhotoMetadata'], isTrue);
      expect((video.arguments as Map)['keepPhotoMetadata'], isFalse);
      expect(
        jobs.items
            .singleWhere((item) => item.mime == 'video/mp4')
            .keepPhotoMetadata,
        isFalse,
      );
      expect(
        jobs.items.every((item) => item.phase == LocalPhase.review),
        isTrue,
      );
    },
  );

  test(
    'a mixed computer batch still refuses to drop requested JPEG metadata',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: true,
        onComputer: true,
      );
      expect(jobs.error, isNull);
      expect(
        jobs.items.every(
          (item) =>
              item.phase == LocalPhase.failed &&
              item.data['errorCode'] == 'metadata_unsupported',
        ),
        isTrue,
      );
      expect(
        operations.where((call) => call.method == 'beginForegroundWork'),
        isEmpty,
      );
    },
  );

  test(
    'changing defaults during encoding leaves queued attempts unchanged',
    () async {
      final jobs = LocalJobs();
      final settings = AppSettings();
      addTearDown(jobs.dispose);
      addTearDown(settings.dispose);
      await jobs.initialize();
      await settings.initialize();
      encodingWait = Completer<void>();
      final started = jobs.start(
        photoCompact: settings.value.photoCompact,
        videoCompact: settings.value.videoCompact,
        keepPhotoMetadata: settings.value.keepPhotoMetadata,
      );
      try {
        for (
          var i = 0;
          i < 100 && !operations.any((call) => call.method == 'encode');
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(jobs.busy, isTrue);
        expect(operations.any((call) => call.method == 'encode'), isTrue);
        expect(
          await settings.save(
            const AppPreferences(
              photoCompact: true,
              videoCompact: true,
              keepPhotoMetadata: true,
            ),
          ),
          isTrue,
        );
        expect(settings.value.photoCompact, isTrue);
        expect(settings.value.keepPhotoMetadata, isTrue);
        expect(
          jobs.items.every((item) => !item.compact && !item.keepPhotoMetadata),
          isTrue,
        );
      } finally {
        encodingWait!.complete();
        await started;
      }
      expect(
        jobs.items.every(
          (item) =>
              !item.compact &&
              !item.keepPhotoMetadata &&
              item.phase == LocalPhase.review,
        ),
        isTrue,
      );
    },
  );

  for (final photoCompact in [true, false]) {
    test(
      'mixed batch uses independent profiles and restores them: photo $photoCompact',
      () async {
        final jobs = LocalJobs();
        await jobs.initialize();
        await jobs.start(
          photoCompact: photoCompact,
          videoCompact: !photoCompact,
          keepPhotoMetadata: false,
        );
        final encodes = operations.where((call) => call.method == 'encode');
        expect(encodes, hasLength(2));
        for (final call in encodes) {
          final args = call.arguments as Map;
          expect(
            args['compact'],
            args['id'] == 'a' * 32 ? photoCompact : !photoCompact,
          );
        }
        jobs.dispose();
        final restarted = LocalJobs();
        addTearDown(restarted.dispose);
        await restarted.initialize();
        expect(restarted.items.first.compact, photoCompact);
        expect(restarted.items.last.compact, !photoCompact);
        expect(
          restarted.items.every((item) => item.phase == LocalPhase.review),
          isTrue,
        );
      },
    );
  }

  test('changed selection cannot launch a previously reviewed batch', () async {
    final jobs = LocalJobs();
    addTearDown(jobs.dispose);
    await jobs.initialize();
    operations.clear();
    await jobs.start(
      photoCompact: false,
      videoCompact: true,
      keepPhotoMetadata: false,
      expectedReadyIds: {'a' * 32},
    );
    expect(jobs.error, contains('Состав пакета изменился'));
    expect(jobs.items.every((item) => item.phase == LocalPhase.ready), isTrue);
    expect(operations, isEmpty);
  });

  testWidgets('launch review cancellation never queues or encodes', (
    tester,
  ) async {
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: const LocalWorkspace(),
      ),
    );
    final start = find.byKey(const Key('start-local'));
    for (var i = 0; i < 100 && start.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.scrollUntilVisible(
      start,
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('confirm-launch')), findsOneWidget);
    expect(
      operations.where(
        (call) =>
            call.method == 'encode' || call.method == 'beginForegroundWork',
      ),
      isEmpty,
    );
    await tester.tap(find.text('Назад'));
    await tester.pumpAndSettle();
    final records = (await tester.runAsync(
      () => File('${root.path}/jobs.jsonl').readAsLines(),
    ))!.map((line) => jsonDecode(line) as Map);
    expect(records.every((row) => row['phase'] == 'ready'), isTrue);
    expect(
      operations.where(
        (call) =>
            call.method == 'encode' || call.method == 'beginForegroundWork',
      ),
      isEmpty,
    );
  });

  test(
    'verified media facts survive publication and a journal restart',
    () async {
      reportFacts = true;
      final jobs = LocalJobs();
      await jobs.initialize();
      await jobs.start(
        photoCompact: false,
        videoCompact: true,
        keepPhotoMetadata: false,
      );
      for (final item in jobs.items) {
        expect(item.sourceMedia!.flag('hasDate'), isTrue);
        expect(item.outputMedia!.flag('hasDate'), isFalse);
        expect(item.outputMedia!.values.containsKey('secret'), isFalse);
      }
      await jobs.keepCopy(jobs.items.first);
      jobs.dispose();
      final restarted = LocalJobs();
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.items.first.phase, LocalPhase.saved);
      expect(restarted.items.first.outputMedia!.integer('width'), 64);
      expect(restarted.items.last.outputMedia!.integer('durationMs'), 4000);
      expect(
        restarted.items.last.outputMedia!.integer('audioSampleRate'),
        48000,
      );
    },
  );

  test(
    'publication and restored work use their snapshotted gallery targets',
    () async {
      const photoTarget = GalleryDestination(
        parent: 'DCIM',
        album: 'Фото испытаний',
      );
      const videoTarget = GalleryDestination(
        parent: 'DCIM',
        album: 'Видео испытаний',
      );
      final jobs = LocalJobs();
      await jobs.initialize();
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
        photoDestination: photoTarget,
        videoDestination: videoTarget,
      );
      expect(jobs.items.first.destination.toJson(), photoTarget.toJson());
      expect(jobs.items.last.destination.toJson(), videoTarget.toJson());
      await jobs.keepCopy(jobs.items.first);
      expect(jobs.items.first.phase, LocalPhase.saved);
      final photos = operations.where(
        (call) =>
            call.method == 'reservePublication' || call.method == 'publish',
      );
      expect(photos, hasLength(2));
      for (final call in photos) {
        expect((call.arguments as Map)['destination'], photoTarget.toJson());
      }
      jobs.dispose();

      operations.clear();
      final restored = LocalJobs();
      addTearDown(restored.dispose);
      await restored.initialize();
      await restored.keepCopy(restored.items.last);
      final videos = operations.where(
        (call) =>
            call.method == 'reservePublication' || call.method == 'publish',
      );
      expect(videos, hasLength(2));
      for (final call in videos) {
        expect((call.arguments as Map)['destination'], videoTarget.toJson());
      }
      expect(restored.items.last.location, videoTarget.relative);
    },
  );

  test(
    'unavailable target leaves the whole selection ready before foreground',
    () async {
      final jobs = LocalJobs();
      addTearDown(jobs.dispose);
      await jobs.initialize();
      operations.clear();
      destinationUnavailable = true;
      await jobs.start(
        photoCompact: false,
        videoCompact: false,
        keepPhotoMetadata: false,
      );
      expect(
        jobs.items.every((item) => item.phase == LocalPhase.ready),
        isTrue,
      );
      expect(jobs.error, contains('Фото.jpg'));
      expect(jobs.error, contains('Накопитель недоступен'));
      expect(operations.map((call) => call.method), ['checkDestination']);
    },
  );

  for (final variant in [
    (name: 'normal', size: const Size(800, 600), scale: 1.0, reduced: false),
    (
      name: 'phone large text',
      size: const Size(360, 800),
      scale: 2.0,
      reduced: true,
    ),
    (
      name: 'desktop large text',
      size: const Size(1280, 800),
      scale: 2.0,
      reduced: false,
    ),
  ]) {
    testWidgets('excluding the last photo frees video on PC: ${variant.name}', (
      tester,
    ) async {
      tester.view.physicalSize = variant.size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(variant.scale),
              disableAnimations: variant.reduced,
            ),
            child: child!,
          ),
          home: const LocalWorkspace(),
        ),
      );
      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (finder.evaluate().isEmpty) {
            await tester.drag(
              find.byType(Scrollable).last,
              const Offset(0, -100),
            );
            await tester.pump();
          }
        }
        expect(finder, findsOneWidget);
        await tester.pumpAndSettle();
      }

      final computer2 = find.byKey(const Key('start-computer'));
      final metadata = find.widgetWithText(
        SwitchListTile,
        'Сохранить доступные дату и геометку JPEG',
      );
      final options = find.byKey(const PageStorageKey('compression-options'));
      await waitFor(options);
      await tester.ensureVisible(options);
      await tester.tap(options);
      await tester.pumpAndSettle();
      await waitFor(metadata);
      await tester.ensureVisible(metadata);
      await tester.pumpAndSettle();
      await tester.tap(metadata);
      await tester.pumpAndSettle();
      final sizeAnimation = find.descendant(
        of: find.byKey(const Key('photo-metadata-options')),
        matching: find.byType(AnimatedSize),
      );
      expect(sizeAnimation, variant.reduced ? findsNothing : findsOneWidget);
      if (!variant.reduced) {
        expect(
          tester.widget<AnimatedSize>(sizeAnimation).duration,
          kThemeAnimationDuration,
        );
      }
      expect(
        find.text('Сжатие с потерями. Размер копии может не уменьшиться.'),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        computer2,
        250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<OutlinedButton>(computer2).onPressed, isNull);
      await tester.scrollUntilVisible(
        find.text('Фото.jpg'),
        250,
        scrollable: find.byType(Scrollable).last,
      );
      final exclude = find.descendant(
        of: find.widgetWithText(Card, 'Фото.jpg'),
        matching: find.text('Исключить'),
      );
      await tester.ensureVisible(exclude);
      await tester.pumpAndSettle();
      await tester.tap(exclude);
      final computer1 = find.text('Сжать на ПК (1)');
      for (
        var i = 0;
        i < 100 && find.text('Фото.jpg').evaluate().isNotEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('Исключён из пакета'), findsNothing);
      expect(find.text('Фото.jpg'), findsNothing);
      await tester.scrollUntilVisible(
        computer1,
        -250,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<OutlinedButton>(find.byKey(const Key('start-computer')))
            .onPressed,
        isNotNull,
      );
      expect(
        find.widgetWithText(
          SwitchListTile,
          'Сохранить доступные дату и геометку JPEG',
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('navigation and Back keep the running batch alive', (
    tester,
  ) async {
    encodingWait = Completer<void>();
    addTearDown(() async {
      if (!encodingWait!.isCompleted) encodingWait!.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: SmartCompressorApp.theme,
        home: const LocalWorkspace(),
      ),
    );
    Future<void> waitUntil(bool Function() done) async {
      for (var i = 0; i < 150 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    final start = find.byKey(const Key('start-local'));
    await waitUntil(() => operations.any((call) => call.method == 'readPeer'));
    await tester.scrollUntilVisible(
      start,
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm-launch')));
    await tester.pump();
    await waitUntil(() => operations.any((call) => call.method == 'encode'));
    expect(find.text('Файлов: 2  ·  Сохранено: 0'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('workspace-destination-3')));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const PageStorageKey('workspace-0')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
    await tester.pump();
    expect(find.text('Файлов: 2  ·  Сохранено: 0'), findsOneWidget);
    expect(operations.where((call) => call.method == 'storageRoot').length, 1);
    encodingWait!.complete();
    await waitUntil(
      () => operations.any((call) => call.method == 'endForegroundWork'),
    );
    expect(operations.where((call) => call.method == 'encode').length, 2);
    final latest = <String, Map>{};
    final records = await tester.runAsync(
      () => File('${root.path}/jobs.jsonl').readAsLines(),
    );
    for (final line in records!) {
      final row = jsonDecode(line) as Map;
      for (final item in (row['items'] as List? ?? [row])) {
        latest[item['id'] as String] = item as Map;
      }
    }
    expect(latest.values.every((row) => row['phase'] == 'review'), isTrue);
    expect(tester.takeException(), isNull);
  });
}
