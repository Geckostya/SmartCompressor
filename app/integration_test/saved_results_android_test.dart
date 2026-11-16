import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/local_jobs.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/saved_media_access.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/jpeg_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_RESULT_ANDROID');
  const scale = int.fromEnvironment('SC_RESULT_SCALE', defaultValue: 1);
  const channel = MethodChannel('smartcompressor/media');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  testWidgets('real Android saved cards and reversible history $scale', (
    tester,
  ) async {
    final actualRoot = (await channel.invokeMethod<String>('storageRoot'))!;
    final nonce = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
    final own = await Directory('$actualRoot/media/fixture-result-$nonce')
        .create(recursive: true);
    final workspace = await Directory(
      '$actualRoot/fixture-result-journal-$nonce',
    ).create();
    final output = await Directory(
      '$actualRoot/comparison-v9-qa/results-$scale',
    ).create(recursive: true);
    final jpeg = base64Decode(jpegQuadrantsBase64);
    final digest = (Sha256()..add(jpeg)).close();
    for (final name in ['original', 'copy-b', 'copy-c']) {
      await File('${own.path}/$name.jpg').writeAsBytes(jpeg);
    }
    String uri(String name) =>
        'content://com.example.smart_compressor.media/working_media/fixture-result-$nonce/$name.jpg';
    final checks = (await channel.invokeListMethod<Object?>(
      'inspectSavedMedia',
      {
        'items': [
          {'uri': uri('original'), 'bytes': 1},
          {'uri': uri('original'), 'bytes': jpeg.length},
        ],
      },
    ))!;
    expect((checks.first as Map)['state'], 'changed');
    expect((checks.last as Map)['state'], 'available');
    final ids = [
      for (var n = 0; n < 2; n++)
        (int.parse(nonce, radix: 16) + n).toRadixString(16).padLeft(32, '0'),
    ];
    final rows = [
      for (final entry in ids.indexed)
        {
          'id': entry.$2,
          'attempt': entry.$2,
          'phase': 'saved',
          'mime': 'image/jpeg',
          'name': 'Synthetic result.jpg',
          'uri': uri('original'),
          'savedUri': uri('copy-${entry.$1 == 0 ? 'b' : 'c'}'),
          'sourceSha256': digest,
          'resultSha256': digest,
          'sourceBytes': jpeg.length,
          'outputBytes': jpeg.length,
        },
    ];
    await File('${workspace.path}/jobs.jsonl')
        .writeAsString('${rows.map(jsonEncode).join('\n')}\n');
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      // Only the journal root is isolated. Availability and media decode use the real plugin.
      if (call.method == 'storageRoot') return workspace.path;
      final reply = await messenger.delegate.send(
        channel.name,
        codec.encodeMethodCall(call),
      );
      if (reply == null) throw MissingPluginException();
      return codec.decodeEnvelope(reply);
    });
    final boundary = GlobalKey();
    dynamic state() => tester.state(find.byType(LocalWorkspace));
    LocalJobs jobs() => state().jobs as LocalJobs;
    Future<void> until(bool Function() check) async {
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (check()) return;
      }
      fail('Saved result state did not settle');
    }

    Future<void> show() async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale.toDouble())),
              child: child!,
            ),
            home: const LocalWorkspace(),
          ),
        ),
      );
      await until(() => jobs().canReadHistory);
      await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('jobs-saved')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('jobs-saved')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('result-menu-${ids.last}')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await until(
        () => jobs().items.every((item) => jobs().savedAccess(item).canCompare),
      );
    }

    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${output.path}/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    }

    Future<void> hide() async {
      final menu = find.byKey(ValueKey('result-menu-${ids.last}'));
      await tester.ensureVisible(menu);
      await tester.pumpAndSettle();
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Убрать из истории'));
      await tester.tap(find.text('Убрать из истории'));
      await until(() => jobs().hiddenItems.length == 1);
    }

    try {
      await show();
      await tester.ensureVisible(
        find.byKey(ValueKey('result-menu-${ids.last}')),
      );
      await capture('both');
      await hide();
      await tester
          .pumpAndSettle(); // Wait for the Snackbar's entrance animation.
      await tester.tap(find.text('Отменить'));
      await until(() => jobs().hiddenItems.isEmpty);
      await hide();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      // Reopen the real page and durable journal: only the hidden record remains hidden.
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale.toDouble())),
              child: child!,
            ),
            home: const LocalWorkspace(),
          ),
        ),
      );
      await until(() => jobs().canReadHistory);
      expect(jobs().hiddenItems, hasLength(1));
      expect(jobs().items, hasLength(2));
      await jobs().setHistoryHidden({ids.last}, false);
      await jobs().refreshSavedAccess(jobs().items, force: true);
      expect(
        jobs().items.every((item) => jobs().savedAccess(item).canCompare),
        true,
      );
      // External removal is simulated only on files created above, never user media.
      await File('${own.path}/original.jpg').delete();
      await jobs().refreshSavedAccess(jobs().items, force: true);
      expect(
        jobs().items.every(
          (item) =>
              jobs().savedAccess(item).original == SavedAccess.unavailable,
        ),
        true,
      );
      await File('${own.path}/copy-b.jpg').delete();
      await jobs().refreshSavedAccess(jobs().items, force: true);
      expect(
        jobs().savedAccess(jobs().items.first).copy,
        SavedAccess.unavailable,
      );
      expect(jobs().savedAccess(jobs().items.last).copy, SavedAccess.available);
      expect(await File('${own.path}/copy-c.jpg').readAsBytes(), jpeg);
      await tester.tap(find.byKey(const ValueKey('workspace-destination-1')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('jobs-saved')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('jobs-saved')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(ValueKey('result-menu-${ids.last}')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await capture('copy-only');
      expect(find.text('Сравнить'), findsNothing);
      expect(find.text('Открыть копию'), findsOneWidget);
      expect(
        methods.where((m) => m.contains('trash') || m.contains('Trash')),
        isEmpty,
      );
      await File('${output.path}/checks.json').writeAsString(
        jsonEncode({
          'nativeProbe': true,
          'hideUndoRestart': true,
          'sharedOriginal': true,
          'externalFixtureRemoval': true,
          'systemTrashTested': false,
        }),
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      messenger.setMockMethodCallHandler(channel, null);
      await own.delete(recursive: true);
      await workspace.delete(recursive: true);
    }
  }, skip: !enabled || !Platform.isAndroid);
}
