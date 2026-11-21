import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';
import 'package:smart_compressor/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const progress = MethodChannel('smartcompressor/media/progress');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late String ownedRoot;
  String? stored;
  bool writeError = false;
  bool infoUnavailable = false;
  late List<String> calls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sc-settings-screen-');
    ownedRoot = root.resolveSymbolicLinksSync();
    stored = const AppPreferences(
      keepPhotoMetadata: false,
      keepVideoMetadata: false,
    ).encode();
    writeError = false;
    infoUnavailable = false;
    calls = [];
    await File('${root.path}/jobs.jsonl').writeAsString(
      '${jsonEncode({'id': 'a' * 32, 'phase': 'ready', 'name': 'Фото.jpg', 'uri': 'content://fixture/photo', 'mime': 'image/jpeg', 'sourceBytes': 1000, 'sourceSha256': 'b' * 64, 'width': 64, 'height': 40})}\n',
      flush: true,
    );
    messenger.setMockMethodCallHandler(progress, (_) async => null);
    messenger.setMockMethodCallHandler(AppSettings.channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'storageRoot':
          return root.path;
        case 'selectionThumbnail':
          return null;
        case 'readPeer':
          return null;
        case 'readPreferences':
          return stored;
        case 'writePreferences':
          if (writeError) throw PlatformException(code: 'no_space');
          stored = (call.arguments as Map)['value'] as String;
          return null;
        case 'settingsInfo':
          if (infoUnavailable) throw PlatformException(code: 'unavailable');
          return {
            'versionName': '2.3.4',
            'versionCode': 17,
            'androidSdk': 37,
            'notifications': false,
            'freeBytes': 123456789,
          };
        case 'configureNotifications':
          return false;
        case 'openAppSettings':
          return null;
        default:
          fail('Unexpected call ${call.method}');
      }
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(AppSettings.channel, null);
    messenger.setMockMethodCallHandler(progress, null);
    if (root.resolveSymbolicLinksSync() != ownedRoot) {
      throw StateError('Fixture path changed');
    }
    await root.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      if (finder.evaluate().isEmpty) {
        await tester.drag(find.byType(Scrollable).last, const Offset(0, -100));
        await tester.pump();
      }
    }
    expect(finder, findsOneWidget);
    await tester.pumpAndSettle();
  }

  Future<void> openOptions(WidgetTester tester) async {
    final options = find.byKey(const PageStorageKey('compression-options'));
    await waitFor(tester, options);
    await tester.ensureVisible(options);
    await tester.tap(options);
    await tester.pumpAndSettle();
  }

  Future<void> reach(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      tester
          .state<ScrollableState>(find.byType(Scrollable).last)
          .position
          .jumpTo(0);
      await tester.pumpAndSettle();
    }
    await tester.scrollUntilVisible(
      finder,
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    expect(finder.hitTestable(), findsOneWidget);
  }

  for (final variant in [
    (name: 'phone', size: const Size(360, 800), scale: 1.0, reduced: false),
    (name: 'phone 200%', size: const Size(360, 800), scale: 2.0, reduced: true),
    (
      name: 'desktop 200%',
      size: const Size(1280, 800),
      scale: 2.0,
      reduced: false,
    ),
  ]) {
    testWidgets(
      'settings persist through navigation and restart: ${variant.name}',
      (tester) async {
        tester.view.physicalSize = variant.size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
        Widget app() => MaterialApp(
          theme: SmartCompressorApp.theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(variant.scale),
              disableAnimations: variant.reduced,
            ),
            child: child!,
          ),
          home: const LocalWorkspace(),
        );
        await tester.pumpWidget(app());
        await openOptions(tester);
        await waitFor(tester, find.byKey(const Key('photo-metadata-options')));
        await tester.tap(find.byKey(const Key('open-settings')));
        await tester.pumpAndSettle();

        final compact = find.byKey(const Key('photo-profile-compact'));
        await reach(tester, compact);
        await tester.tap(compact);
        await tester.pumpAndSettle();
        expect(AppPreferences.decode(stored!).photoCompact, isTrue);

        expect(AppPreferences.decode(stored!).videoCompact, isFalse);
        final videoCompact = find.byKey(const Key('video-profile-compact'));
        await reach(tester, videoCompact);
        await tester.tap(videoCompact);
        await tester.pumpAndSettle();
        expect(AppPreferences.decode(stored!).photoCompact, isTrue);
        expect(AppPreferences.decode(stored!).videoCompact, isTrue);
        final photoQuality = find.byKey(const Key('photo-profile-quality'));
        await tester.scrollUntilVisible(
          photoQuality,
          -250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(photoQuality);
        await tester.pumpAndSettle();
        expect(AppPreferences.decode(stored!).photoCompact, isFalse);
        expect(AppPreferences.decode(stored!).videoCompact, isTrue);
        await reach(tester, compact);
        await tester.tap(compact);
        await tester.pumpAndSettle();

        final metadata = find.byKey(const Key('default-photo-metadata'));
        await reach(tester, metadata);
        writeError = true;
        await tester.tap(metadata);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(metadata).value, isFalse);
        expect(AppPreferences.decode(stored!).keepPhotoMetadata, isFalse);
        writeError = false;
        await tester.tap(metadata);
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(metadata).value, isTrue);

        final permissions = find.text('Разрешения Android');
        await reach(tester, permissions);
        await tester.tap(permissions);
        await tester.pumpAndSettle();
        expect(calls, contains('openAppSettings'));
        await reach(tester, find.text('Уведомления Android'));
        await tester.tap(find.text('Уведомления Android'));
        await tester.pumpAndSettle();
        expect(calls, contains('configureNotifications'));

        await reach(tester, find.text('Версия 2.3.4 (17) · Android API 37'));
        expect(find.text('История и диагностика'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (variant.name == 'phone') {
          infoUnavailable = true;
          await reach(tester, find.text('Обновить свободное место'));
          await tester.tap(find.text('Обновить свободное место'));
          await tester.pumpAndSettle();
          await reach(
            tester,
            find.text('Версия установленного приложения неизвестна'),
          );
          expect(
            find.text('Версия установленного приложения неизвестна'),
            findsOneWidget,
          );
          await reach(tester, find.text('Уведомления о прогрессе: неизвестно'));
          await tester.pumpAndSettle();
          expect(
            find.text('Уведомления о прогрессе: неизвестно'),
            findsOneWidget,
          );
        }
        await tester.pageBack();
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(app());
        await openOptions(tester);
        await waitFor(tester, find.byKey(const Key('photo-metadata-options')));
        await reach(tester, find.byType(SwitchListTile));
        expect(
          tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
          isTrue,
        );
        expect(
          tester
              .widget<ChoiceChip>(
                find.byKey(const Key('photo-profile-compact')),
              )
              .selected,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('unreadable preferences block start until an explicit reset', (
    tester,
  ) async {
    stored = '{"schema":9}';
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
    await openOptions(tester);
    await waitFor(tester, find.byKey(const Key('photo-metadata-options')));
    await reach(tester, find.byKey(const Key('start-local')));
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('start-local')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('open-settings')));
    await tester.pumpAndSettle();
    final reset = find.text('Сбросить настройки сжатия');
    await reach(tester, reset);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(stored, '{"schema":9}');
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сбросить настройки'));
    await tester.pumpAndSettle();
    expect(AppPreferences.decode(stored!).photoCompact, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await reach(tester, find.byKey(const Key('start-local')));
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('start-local')))
          .onPressed,
      isNotNull,
    );
  });
}
