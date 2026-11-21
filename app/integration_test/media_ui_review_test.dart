import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_catalog.dart';
import 'package:smart_compressor/media_picker_page.dart';
import 'package:smart_compressor/companion_client.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/gallery_review_image.dart';

class ReviewCatalog extends MediaCatalog {
  ReviewCatalog(this.image);
  final Uint8List image;
  @override
  Future<CatalogAccess> access() async =>
      const CatalogAccess(images: 'full', videos: 'full');
  @override
  Future<void> cancelHistoryChecks() async {}
  @override
  Future<Uint8List?> thumbnail(String uri) async => image;
  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async => CatalogPage(
    items: [
      for (var i = 0; i < 5; i++)
        MediaEntry(
          uri: 'content://review/$i',
          name: i == 0
              ? 'Поездка_в_Лиссабон_длинное_имя_исходника.mp4'
              : 'Лиссабон_${i + 1}.jpg',
          mime: i == 0 ? 'video/mp4' : 'image/jpeg',
          bytes: i == 0 ? 340 * 1048576 : (16 - i) * 1048576,
          modified: 1794308400,
          durationMs: i == 0 ? 42000 : null,
        ),
    ],
    hasMore: false,
  );
}

/// Native renderer, synthetic records and the user's existing reference image.
/// This never invokes real picker, media publication, permissions or networking.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_UI_REVIEW');
  const channel = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final image = base64Decode(galleryReviewImageBase64);
  final queueImage = image;
  final output = Platform.isAndroid
      ? Directory(
          '/sdcard/Android/data/com.example.smart_compressor/files/sc-review/media-ui',
        )
      : Directory('build/verification/media-ui-windows');

  Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
    await tester.pumpAndSettle();
    // Native image codecs complete outside scheduled Flutter frames.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump();
    }
    expect(tester.takeException(), isNull, reason: name);
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final bitmap = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await bitmap.toByteData(format: ui.ImageByteFormat.png);
      await output.create(recursive: true);
      final file = File('${output.path}/$name.png');
      await file.writeAsBytes(data!.buffer.asUint8List(), flush: true);
      debugPrint('SC_UI_REVIEW ${file.path}');
    } finally {
      bitmap.dispose();
    }
  }

  for (final variant in [
    (360.0, 800.0, 1.0),
    (320.0, 568.0, 2.0),
    (1280.0, 800.0, 1.0),
    (1280.0, 800.0, 2.0),
  ]) {
    testWidgets(
      'picker queue settings ${variant.$1} ${variant.$3} native',
      (tester) async {
        tester.view.physicalSize = Size(variant.$1, variant.$2);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final boundary = GlobalKey();
        final suffix =
            '${Platform.operatingSystem}-${variant.$1.toInt()}-${variant.$3.toInt()}x';
        Widget app(Widget home) => MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: SmartCompressorApp.theme,
          builder: (context, child) => RepaintBoundary(
            key: boundary,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(variant.$3),
                disableAnimations: variant.$3 == 2,
              ),
              child: child!,
            ),
          ),
          home: home,
        );
        final root = await Directory.systemTemp.createTemp('sc-ui-fixture-');
        final ownedRoot = root.resolveSymbolicLinksSync();
        messenger.setMockMethodCallHandler(progress, (_) async => null);
        messenger.setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'storageRoot':
              return root.path;
            case 'selectionThumbnail':
              return queueImage;
            case 'readPeer':
            case 'readPreferences':
              return null;
            case 'settingsInfo':
              return {
                'versionName': '1.0.0',
                'versionCode': 1,
                'androidSdk': 29,
                'freeBytes': 2147483648,
                'notifications': false,
              };
            default:
              return null;
          }
        });
        try {
          await tester.pumpWidget(
            app(MediaPickerPage(catalog: ReviewCatalog(image))),
          );
          await capture(tester, boundary, 'picker-$suffix');
          final pickerScroll = tester.state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          for (
            var i = 0;
            i < 20 && find.byType(Checkbox).evaluate().isEmpty;
            i++
          ) {
            pickerScroll.position.jumpTo(
              (pickerScroll.position.pixels + 160).clamp(
                0,
                pickerScroll.position.maxScrollExtent,
              ),
            );
            await tester.pump();
          }
          final checkbox = find.byType(Checkbox).first;
          await tester.ensureVisible(checkbox);
          await tester.pumpAndSettle();
          expect(checkbox.hitTestable(), findsOneWidget);
          await tester.tap(checkbox);
          await tester.pumpAndSettle();
          expect(find.textContaining('Выбрано: 1'), findsOneWidget);
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, -250),
          );
          await capture(tester, boundary, 'picker-selected-$suffix');
          await tester.pumpWidget(const SizedBox.shrink());
          await File('${root.path}/jobs.jsonl').writeAsString(
            '${[
              for (var i = 0; i < 3; i++) jsonEncode({
                  'id': '${i + 1}' * 32,
                  'attempt': 'a' * 32,
                  'phase': ['queued', 'saved', 'failed'][i],
                  'name': 'Лиссабон_${i + 1}.jpg',
                  'uri': 'content://review/source/$i',
                  'savedUri': i == 1 ? 'content://review/copy/1' : null,
                  'sourceBytes': 12 * 1048576,
                  'outputBytes': i == 1 ? 4 * 1048576 : null,
                  'sourceSha256': 'b' * 64,
                  'resultSha256': i == 1 ? 'c' * 64 : null,
                  'mime': 'image/jpeg',
                  'modified': 1794308400,
                }),
            ].join('\n')}\n',
            flush: true,
          );
          await tester.pumpWidget(app(const LocalWorkspace()));
          for (var i = 0; i < 100; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
            if (find.byKey(const Key('pick-media')).evaluate().isNotEmpty) {
              break;
            }
          }
          final jobs = find.byKey(const ValueKey('workspace-destination-1'));
          await tester.tap(jobs);
          await capture(tester, boundary, 'queue-$suffix');
          await tester.drag(
            find.byType(Scrollable).last,
            const Offset(0, -350),
          );
          await capture(tester, boundary, 'queue-cards-$suffix');
          if (variant.$1 == 320) {
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable).last,
            );
            scroll.position.jumpTo(scroll.position.maxScrollExtent);
            await capture(tester, boundary, 'queue-bottom-$suffix');
          }
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-3')),
          );
          await capture(tester, boundary, 'settings-$suffix');
          await tester.drag(
            find.byKey(const Key('settings-list')),
            const Offset(0, -550),
          );
          await capture(tester, boundary, 'settings-storage-$suffix');
          if (variant.$1 == 320) {
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable).last,
            );
            scroll.position.jumpTo(scroll.position.maxScrollExtent);
            await capture(tester, boundary, 'settings-bottom-$suffix');
          }
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          messenger.setMockMethodCallHandler(channel, null);
          messenger.setMockMethodCallHandler(progress, null);
          if (root.resolveSymbolicLinksSync() != ownedRoot) {
            throw StateError('Fixture path changed');
          }
          await root.delete(recursive: true);
        }
      },
      skip: !enabled,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  testWidgets(
    'real Windows companion queue uses verified local media thumbnails',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = await Directory.systemTemp.createTemp(
        'sc-ui-native-windows-',
      );
      final ownedRoot = root.resolveSymbolicLinksSync();
      final worker =
          '${File(Platform.resolvedExecutable).parent.path}/sc_media_worker.exe';
      final storage = CompanionStorage(
        settingsDirectory: Directory('${root.path}/settings'),
        defaultRoot: '${root.path}/data',
        worker: worker,
      );
      CompanionClient? client;
      final boundary = GlobalKey();
      try {
        await tester.runAsync(() async {
          await storage.initialize();
          expect(await storage.useDefault(), isTrue);
          final server = storage.server!;
          await server.start(InternetAddress.loopbackIPv4);
          final invitation = CompanionInvitation.parse(server.invite());
          client = CompanionClient(invitation.peer);
          await client!.pair(invitation.code);
          final photo = File('${root.path}/reference.jpg')
            ..writeAsBytesSync(queueImage);
          final id = 'e' * 32;
          final digest = Sha256.of(queueImage);
          await client!.prepare(id, {
            'item': id,
            'attempt': id,
            'mime': 'image/jpeg',
            'profile': 'quality',
            'bytes': queueImage.length,
            'sha256': digest,
            'keepPhotoMetadata': false,
            'displayName': 'Лиссабон_крыши.jpg',
            'sourceModified': 1794308400,
          });
          await client!.upload(id, photo, queueImage.length);
          Map<String, dynamic> status = {};
          for (var i = 0; i < 100; i++) {
            status = await client!.status(id);
            if (status['state'] == 'ready' || status['state'] == 'failed') {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          expect(status['state'], 'ready');
          expect(status['displayName'], 'Лиссабон_крыши.jpg');
          expect(status['sourceModified'], 1794308400);
          expect(await server.jobThumbnail(id, digest), isNotNull);
        });
        for (final scale in [1.0, 2.0]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: SmartCompressorApp.theme,
              debugShowCheckedModeBanner: false,
              builder: (context, child) => RepaintBoundary(
                key: boundary,
                child: MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
              ),
              home: CompanionEntry(storage: storage),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('workspace-destination-1')),
          );
          await capture(
            tester,
            boundary,
            'companion-queue-windows-1280-${scale.toInt()}x',
          );
        }
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        client?.close();
        await storage.close();
        storage.dispose();
        if (root.resolveSymbolicLinksSync() != ownedRoot) {
          throw StateError('Fixture path changed');
        }
        await root.delete(recursive: true);
      }
    },
    skip: !enabled || !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
