import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/main.dart';

import '../integration_test/support/workspace_ready.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('startup readiness waits beyond settled frames for native IO', (
    tester,
  ) async {
    const media = MethodChannel('smartcompressor/media');
    const events = MethodChannel('smartcompressor/media/progress');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final root = Directory.systemTemp.createTempSync('sc-startup-readiness-');
    final peer = Completer<String?>();
    var nativeBusy = false;
    var peerStarted = false;
    messenger.setMockMethodCallHandler(events, (_) async => null);
    messenger.setMockMethodCallHandler(media, (call) async {
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'readPreferences':
          return null;
        case 'readPeer':
          peerStarted = true;
          nativeBusy = true;
          try {
            return await peer.future;
          } finally {
            nativeBusy = false;
          }
        default:
          throw StateError('Unexpected native call: ${call.method}');
      }
    });
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          home: const LocalWorkspace(),
        ),
      );
      for (var i = 0; i < 100 && !peerStarted; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(peerStarted, isTrue);
      await tester.pumpAndSettle();
      // These were the old startup assertions: both pass while native is busy.
      expect(find.text('Сжать фото и видео'), findsOneWidget);
      expect(find.text('Выбрать фото и видео'), findsOneWidget);
      expect(nativeBusy, isTrue);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('pick-media')))
            .onPressed,
        isNull,
      );
      // Complete real asynchronous work while the helper is yielding for IO.
      await tester.runAsync(() async {
        Timer(const Duration(milliseconds: 80), () => peer.complete(null));
      });
      await waitForWorkspaceReady(tester);
      expect(nativeBusy, isFalse);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('pick-media')))
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    } finally {
      if (!peer.isCompleted) peer.complete(null);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      messenger.setMockMethodCallHandler(media, null);
      messenger.setMockMethodCallHandler(events, null);
      root.deleteSync(recursive: true);
    }
  });
}
