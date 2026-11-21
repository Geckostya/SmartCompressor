// Linux Flutter host-renderer previews, NOT native Android or Windows evidence.
// Run: SC_PREVIEW_DIR=/path/to/output flutter test tool/navigation_preview_test.dart
// Uses fictional records; no real media, account, or network receiver is opened.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_storage.dart';
import 'package:smart_compressor/companion_workspace.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const media = MethodChannel('smartcompressor/media');
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final output = Directory(
    Platform.environment['SC_PREVIEW_DIR'] ?? 'build/navigation-previews',
  );
  const boundaryKey = Key('preview-boundary');

  setUpAll(() async {
    final sdk = Platform.environment['FLUTTER_ROOT'];
    if (sdk == null) throw StateError('Set FLUTTER_ROOT to the Flutter SDK.');
    for (final face in ['Regular', 'Bold']) {
      final loader = FontLoader('PreviewRoboto');
      loader.addFont(
        File('$sdk/bin/cache/artifacts/material_fonts/Roboto-$face.ttf')
            .readAsBytes()
            .then(ByteData.sublistView),
      );
      await loader.load();
    }
    final icons = FontLoader('MaterialIcons');
    icons.addFont(
      File('$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
          .readAsBytes()
          .then(ByteData.sublistView),
    );
    await icons.load();
    output.createSync(recursive: true);
  });

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull, reason: name);
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundaryKey),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${output.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Widget app(Widget home) => RepaintBoundary(
    key: boundaryKey,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: SmartCompressorApp.theme.copyWith(
        textTheme: SmartCompressorApp.theme.textTheme.apply(
          fontFamily: 'PreviewRoboto',
        ),
        primaryTextTheme: SmartCompressorApp.theme.primaryTextTheme.apply(
          fontFamily: 'PreviewRoboto',
        ),
      ),
      home: home,
    ),
  );

  for (final variant in [
    (name: 'phone-360', size: const Size(360, 800), scale: 1.0),
    (name: 'phone-360-text200', size: const Size(360, 800), scale: 2.0),
    (name: 'wide-1280', size: const Size(1280, 800), scale: 1.0),
  ]) {
    testWidgets('host render ${variant.name}', (tester) async {
      tester.view.physicalSize = variant.size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = variant.scale;
      final root = Directory.systemTemp.createTempSync('sc-preview-');
      messenger.setMockMethodCallHandler(progress, (_) async => null);
      messenger.setMockMethodCallHandler(media, (call) async {
        if (call.method == 'storageRoot') return root.path;
        if (call.method == 'settingsInfo') {
          return {
            'versionName': 'preview',
            'versionCode': 1,
            'androidSdk': 37,
            'notifications': false,
            'freeBytes': 20000000000,
          };
        }
        return null;
      });
      final rows = [
        {
          'id': 'a' * 32,
          'phase': 'ready',
          'name': 'Утро у моря.jpg',
          'uri': 'content://fixture/a',
          'mime': 'image/jpeg',
          'sourceBytes': 8000000,
          'sourceSha256': 'd' * 64,
          'width': 3000,
          'height': 2000,
        },
        {
          'id': 'b' * 32,
          'phase': 'queued',
          'name': 'Прогулка_с_друзьями_очень_длинное_имя_файла.mp4',
          'uri': 'content://fixture/b',
          'mime': 'video/mp4',
          'sourceBytes': 40000000,
        },
        {
          'id': 'c' * 32,
          'attempt': 'e' * 32,
          'phase': 'saved',
          'name': 'Озеро.jpg',
          'uri': 'content://fixture/c',
          'mime': 'image/jpeg',
          'sourceBytes': 8000000,
          'outputBytes': 3000000,
          'savedUri': 'content://fixture/result/c',
          'sourceSha256': 'f' * 64,
          'resultSha256': 'f' * 64,
        },
      ];
      File('${root.path}/jobs.jsonl')
          .writeAsStringSync('${rows.map(jsonEncode).join('\n')}\n');
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        messenger.setMockMethodCallHandler(media, null);
        messenger.setMockMethodCallHandler(progress, null);
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        root.deleteSync(recursive: true);
      });
      await tester.pumpWidget(app(const LocalWorkspace()));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      for (final entry in [
        (0, 'selection'),
        (1, 'jobs'),
        (2, 'computers'),
        (3, 'settings'),
      ]) {
        await tester.tap(
          find.byKey(ValueKey('workspace-destination-${entry.$1}')),
        );
        await capture(tester, '${variant.name}-${entry.$2}-linux-flutter');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      final storage = CompanionStorage(
        settingsDirectory: Directory('${root.path}/settings'),
        defaultRoot: '${root.path}/companion',
        worker: '',
      );
      await tester.runAsync(() async {
        await storage.initialize();
        await storage.useDefault();
      });
      await tester.pumpWidget(app(CompanionEntry(storage: storage)));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await capture(tester, '${variant.name}-companion-overview-linux-flutter');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(storage.close);
      storage.dispose();
    });
  }
}
