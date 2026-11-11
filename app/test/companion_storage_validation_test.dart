import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_storage.dart';

void main() {
  test('unrelated JSON in a chosen store is rejected without an unhandled error or a new journal', () async {
    final root = Directory.systemTemp.createTempSync(
      'sc-block2-invalid-marker-',
    );
    final owned = root.resolveSymbolicLinksSync();
    var storage = CompanionStorage(
      settingsDirectory: Directory('${root.path}/settings'),
      defaultRoot: '${root.path}/data',
      worker: '',
    );
    try {
      await storage.initialize();
      await storage.useDefault();
      await storage.server!.close();
      final wrong = Directory('${root.path}/wrong')..createSync();
      final marker = File('${wrong.path}/store.json');
      File('${wrong.path}/journal.jsonl').writeAsStringSync('');
      for (final invalid in [
        <Object?>[],
        42,
        {'id': true},
      ]) {
        marker.writeAsStringSync(jsonEncode(invalid));
        expect(await storage.locateExisting(wrong.path), isFalse);
        expect(storage.value.root, endsWith('data'));
      }
      expect(await storage.reopen(), isTrue);
      await storage.close();
      storage = CompanionStorage(
        settingsDirectory: Directory('${root.path}/settings-new'),
        defaultRoot: '${root.path}/new-default',
        worker: '',
      );
      await storage.initialize();
      final parent = Directory('${root.path}/parent')..createSync();
      final target = Directory('${parent.path}/SmartCompressor')..createSync();
      File('${target.path}/store.json').writeAsStringSync('[]');
      expect(await storage.chooseParent(parent.path), isFalse);
      expect(File('${target.path}/journal.jsonl').existsSync(), isFalse);
      expect(storage.needsSetup, isTrue);
    } finally {
      await storage.close();
      if (root.resolveSymbolicLinksSync() != owned) {
        throw StateError('Fixture path changed');
      }
      root.deleteSync(recursive: true);
    }
  });

  test('recovery cannot switch away from a reachable store containing an undelivered result', () async {
    final root = Directory.systemTemp.createTempSync(
      'sc-block2-recovery-guard-',
    );
    final owned = root.resolveSymbolicLinksSync();
    final data = Directory('${root.path}/data')..createSync();
    final id = 'a' * 32;
    File('${data.path}/journal.jsonl').writeAsStringSync(
      '${jsonEncode({
        'job': {'id': id, 'state': 'ready', 'mime': 'video/mp4', 'bytes': 5, 'resultBytes': 3},
      })}\n',
    );
    final result = File('${data.path}/$id/result.mp4')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    final storage = CompanionStorage(
      settingsDirectory: Directory('${root.path}/settings'),
      defaultRoot: data.path,
      worker: '',
    );
    try {
      await storage.initialize();
      final backup = Directory('${root.path}/old-copy')..createSync();
      File('${data.path}/store.json').copySync('${backup.path}/store.json');
      File('${backup.path}/journal.jsonl').writeAsStringSync('');
      expect(await storage.locateExisting(backup.path), isFalse);
      expect(storage.value.root, data.resolveSymbolicLinksSync());
      expect(storage.server!.storageLoaded, isTrue);
      expect(result.readAsBytesSync(), [1, 2, 3]);
    } finally {
      await storage.close();
      if (root.resolveSymbolicLinksSync() != owned) {
        throw StateError('Fixture path changed');
      }
      root.deleteSync(recursive: true);
    }
  });
}
