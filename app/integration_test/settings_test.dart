import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/app_settings.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('smartcompressor/media');

  testWidgets(
    'Android preferences commit, recover backup, and reject corruption',
    (tester) async {
      final root = await channel.invokeMethod<String>('storageRoot');
      final base = File('${root!}/preferences.json');
      final backup = File('${base.path}.bak');
      final pending = File('${base.path}.new');
      final original = await base.exists() ? await base.readAsBytes() : null;
      final originalBackup = await backup.exists()
          ? await backup.readAsBytes()
          : null;
      final originalPending = await pending.exists()
          ? await pending.readAsBytes()
          : null;
      final settings = AppSettings();
      try {
        await settings.initialize();
        // A persisted default belongs to the test only after an explicit reset.
        expect(
          await settings.save(
            const AppPreferences(
              photoCompact: true,
              videoCompact: false,
              keepPhotoMetadata: true,
            ),
            reset: true,
          ),
          isTrue,
        );
        final restarted = AppSettings();
        await restarted.initialize();
        expect(restarted.value.photoCompact, isTrue);
        expect(restarted.value.videoCompact, isFalse);
        expect(restarted.value.keepPhotoMetadata, isTrue);
        restarted.dispose();

        final committed = await base.readAsBytes();
        for (final malformed in [
          '{"schema":2,"photoCompact":true,"keepPhotoMetadata":false}',
          '{"schema":2,"photoCompact":false,"videoCompact":null,"keepPhotoMetadata":false}',
          '{"schema":3,"photoCompact":true,"videoCompact":false,"keepPhotoMetadata":false}',
        ]) {
          await expectLater(
            channel.invokeMethod<void>('writePreferences', {
              'value': malformed,
            }),
            throwsA(isA<PlatformException>()),
          );
          expect(await base.readAsBytes(), committed);
        }

        // Emulate AtomicFile's previous-file backup after an interrupted commit.
        final stable = await base.readAsBytes();
        await backup.writeAsBytes(stable, flush: true);
        await base.writeAsString('partial', flush: true);
        final recovered = await channel.invokeMethod<String>('readPreferences');
        expect(AppPreferences.decode(recovered!).keepPhotoMetadata, isTrue);
        expect(await backup.exists(), isFalse);

        await base.writeAsString('{"schema":9}', flush: true);
        final broken = AppSettings();
        await broken.initialize();
        expect(broken.ready, isFalse);
        expect(await broken.save(const AppPreferences()), isFalse);
        expect(jsonDecode(await base.readAsString()), {'schema': 9});
        expect(await broken.save(const AppPreferences(), reset: true), isTrue);
        expect(broken.ready, isTrue);
        broken.dispose();

        final info = await channel.invokeMapMethod<String, Object?>(
          'settingsInfo',
        );
        expect(info?['versionName'], isA<String>());
        expect(info?['versionCode'], isA<int>());
        expect(info?['freeBytes'], greaterThanOrEqualTo(0));
        expect(info?['notifications'], isA<bool>());
      } finally {
        settings.dispose();
        // These are exact files in this app's private test profile, never folders.
        for (final pair in [
          (base, original),
          (backup, originalBackup),
          (pending, originalPending),
        ]) {
          if (pair.$2 == null) {
            if (await pair.$1.exists()) await pair.$1.delete();
          } else {
            await pair.$1.writeAsBytes(pair.$2!, flush: true);
          }
        }
      }
    },
    skip: !Platform.isAndroid,
  );
}
