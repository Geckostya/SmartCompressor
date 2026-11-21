import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/app_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  String? stored;
  bool failWrite = false;
  Completer<void>? writing;

  setUp(() {
    stored = null;
    failWrite = false;
    writing = null;
    messenger.setMockMethodCallHandler(AppSettings.channel, (call) async {
      switch (call.method) {
        case 'readPreferences':
          return stored;
        case 'writePreferences':
          if (writing != null) await writing!.future;
          if (failWrite) throw PlatformException(code: 'no_space');
          stored = (call.arguments as Map)['value'] as String;
          return null;
        default:
          fail('Unexpected settings call');
      }
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(AppSettings.channel, null));

  test(
    'first launch has explicit defaults and saved choices survive restart',
    () async {
      final settings = AppSettings();
      addTearDown(settings.dispose);
      expect(settings.canEdit, isFalse);
      await settings.initialize();
      expect(settings.ready, isTrue);
      expect(settings.value.photoCompact, isFalse);
      expect(settings.value.keepPhotoMetadata, isTrue);
      expect(settings.value.keepVideoMetadata, isTrue);
      expect(settings.value.copyBeforeCompression, isFalse);
      expect(settings.value.showCompressed, isFalse);
      expect(
        await settings.save(
          const AppPreferences(
            photoCompact: true,
            videoCompact: false,
            keepPhotoMetadata: true,
          ),
        ),
        isTrue,
      );
      final restarted = AppSettings();
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.value.photoCompact, isTrue);
      expect(restarted.value.videoCompact, isFalse);
      expect(restarted.value.keepPhotoMetadata, isTrue);
    },
  );

  test('corrupt and future settings require retry or explicit reset', () async {
    for (final text in [
      '{broken',
      '{"schema":2,"compact":true,"keepPhotoMetadata":true}',
      '{"schema":1,"compact":0,"keepPhotoMetadata":false}',
    ]) {
      stored = text;
      final settings = AppSettings();
      await settings.initialize();
      expect(settings.ready, isFalse);
      expect(settings.error, isNotNull);
      expect(await settings.save(const AppPreferences()), isFalse);
      expect(stored, text);
      expect(await settings.save(const AppPreferences(), reset: true), isTrue);
      expect(settings.ready, isTrue);
      expect(AppPreferences.decode(stored!).keepPhotoMetadata, isTrue);
      settings.dispose();
    }
  });

  test('failed save retains current choice and a retry commits it', () async {
    stored = const AppPreferences(keepPhotoMetadata: true).encode();
    final settings = AppSettings();
    addTearDown(settings.dispose);
    await settings.initialize();
    failWrite = true;
    expect(
      await settings.save(
        const AppPreferences(photoCompact: true, videoCompact: true),
      ),
      isFalse,
    );
    expect(settings.value.keepPhotoMetadata, isTrue);
    expect(settings.value.photoCompact, isFalse);
    expect(AppPreferences.decode(stored!).keepPhotoMetadata, isTrue);
    failWrite = false;
    expect(
      await settings.save(
        const AppPreferences(photoCompact: true, videoCompact: true),
      ),
      isTrue,
    );
    expect(settings.error, isNull);
    expect(settings.value.photoCompact, isTrue);
  });

  test(
    'pending commit blocks another write and never notifies after dispose',
    () async {
      final settings = AppSettings();
      await settings.initialize();
      writing = Completer<void>();
      final commit = settings.save(
        const AppPreferences(photoCompact: true, videoCompact: true),
      );
      expect(settings.canEdit, isFalse);
      expect(await settings.save(const AppPreferences()), isFalse);
      settings.dispose();
      writing!.complete();
      expect(await commit, isTrue);
    },
  );
  test('legacy shared profile migrates to both kinds without changing targets', () {
    for (final compact in [false, true]) {
      final old =
          '{"schema":1,"compact":$compact,"keepPhotoMetadata":true,"photoDestination":{"kind":"gallery","volume":"external_primary","parent":"DCIM","album":"Съёмка"}}';
      final migrated = AppPreferences.decode(old);
      expect(migrated.photoCompact, compact);
      expect(migrated.videoCompact, compact);
      expect(migrated.keepPhotoMetadata, isTrue);
      expect(migrated.photoDestination.album, 'Съёмка');
      final changed = migrated.copyWith(photoCompact: !compact);
      final restored = AppPreferences.decode(changed.encode());
      expect(restored.photoCompact, !compact);
      expect(restored.videoCompact, compact);
      expect(restored.photoDestination.album, 'Съёмка');
      expect(restored.keepPhotoMetadata, isTrue);
      expect(restored.encode(), contains('"schema":3'));
      expect(restored.encode(), isNot(contains('"compact":')));
    }
  });

  test('incomplete independent profiles cannot silently inherit a value', () {
    for (final text in [
      '{"schema":2,"photoCompact":true,"keepPhotoMetadata":false}',
      '{"schema":2,"photoCompact":true,"videoCompact":null,"keepPhotoMetadata":false}',
      '{"schema":2,"photoCompact":0,"videoCompact":false,"keepPhotoMetadata":false}',
    ]) {
      expect(() => AppPreferences.decode(text), throwsFormatException);
    }
  });
  test(
    'migration respects photo refusal and current video and gallery choices',
    () {
      final legacy = AppPreferences.decode(
        '{"schema":2,"photoCompact":false,"videoCompact":false,"keepPhotoMetadata":false}',
      );
      expect(legacy.keepPhotoMetadata, isFalse);
      expect(legacy.keepVideoMetadata, isTrue);
      final saved = legacy.copyWith(
        keepVideoMetadata: false,
        showCompressed: true,
        copyBeforeCompression: true,
      );
      final restarted = AppPreferences.decode(saved.encode());
      expect(restarted.keepPhotoMetadata, isFalse);
      expect(restarted.keepVideoMetadata, isFalse);
      expect(restarted.showCompressed, isTrue);
      expect(restarted.copyBeforeCompression, isTrue);
    },
  );
}
