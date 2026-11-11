import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_limits.dart';
import 'package:smart_compressor/companion_storage.dart';

void main() {
  late Directory root;
  late String owned;
  late CompanionStorage store;
  CompanionStorage make() => CompanionStorage(
    settingsDirectory: Directory('${root.path}/settings'),
    defaultRoot: '${root.path}/data',
    worker: '',
  );
  File getConfig() => File('${root.path}/settings/companion-settings.json');
  void seed(
    String state, {
    String id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    int? deliveredAt,
  }) {
    final dir = Directory('${root.path}/data')..createSync(recursive: true);
    File('${dir.path}/journal.jsonl').writeAsStringSync(
      '${jsonEncode({
        'job': {'id': id, 'state': state, 'mime': 'video/mp4', 'bytes': 5, 'resultBytes': 3, 'deliveredAt': ?deliveredAt},
      })}\n',
      mode: FileMode.append,
    );
    File('${dir.path}/$id/result.mp4')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('sc-block2-storage-');
    owned = root.resolveSymbolicLinksSync();
    store = make();
  });
  tearDown(() async {
    await store.close();
    if (root.resolveSymbolicLinksSync() != owned) {
      throw StateError('Fixture path changed');
    }
    root.deleteSync(recursive: true);
  });

  test('first launch requires a choice; saved limits and policies survive reopening', () async {
    await store.initialize();
    expect(store.needsSetup, isTrue);
    expect(Directory(store.value.root).existsSync(), isFalse);
    expect(await store.useDefault(), isTrue);
    final identity = store.value.storeId;
    expect(identity, isNotNull);
    expect(
      await store.saveOptions(
        limits: const CompanionLimits(
          quotaBytes: 2048 * mebibyte,
          reserveBytes: 64 * mebibyte,
        ),
        keepAwake: true,
        deliveredDays: 7,
      ),
      isTrue,
    );
    expect(
      await store.saveOptions(
        limits: const CompanionLimits(
          quotaBytes: 4096 * mebibyte,
          reserveBytes: 128 * mebibyte,
        ),
        keepAwake: true,
        deliveredDays: 30,
      ),
      isTrue,
    );
    await store.close();
    store = make();
    await store.initialize();
    expect(store.value.storeId, identity);
    expect(store.value.limits.quotaBytes, 4096 * mebibyte);
    expect(store.value.limits.reserveBytes, 128 * mebibyte);
    expect(store.value.keepAwake, isTrue);
    expect(store.value.deliveredDays, 30);
    expect(store.server!.storageLoaded, isTrue);
  });

  test('legacy journal and trust survive migration to a different parent; old store is retained', () async {
    final dir = Directory('${root.path}/data')..createSync();
    File('${dir.path}/journal.jsonl').writeAsStringSync(
      '${jsonEncode({'peer': 'b' * 64, 'phoneName': 'Телефон Анны'})}\n',
    );
    await store.initialize();
    store.server!.renameComputer('Рабочий ПК');
    final before = File('${dir.path}/journal.jsonl').readAsStringSync();
    final id = store.value.storeId;
    final parent = Directory('${root.path}/new-parent')..createSync();
    expect(await store.chooseParent(parent.path), isTrue);
    expect(store.server!.phoneName, 'Телефон Анны');
    expect(store.server!.computerName, 'Рабочий ПК');
    expect(store.value.storeId, id);
    expect(store.value.root, endsWith('SmartCompressor'));
    expect(
      File('${store.value.root}/journal.jsonl').readAsStringSync(),
      before,
    );
    expect(File('${dir.path}/journal.jsonl').readAsStringSync(), before);
    await store.close();
    store = make();
    await store.initialize();
    expect(store.server!.paired, isTrue);
    expect(store.value.root, contains('new-parent'));
  });

  test('a missing configured root is not recreated; the same store can be located under a new path', () async {
    await store.initialize();
    await store.useDefault();
    final old = store.value.root, id = store.value.storeId;
    await store.close();
    final moved = Directory('${root.path}/moved-data');
    Directory(old).renameSync(moved.path);
    store = make();
    await store.initialize();
    expect(store.error, isNotNull);
    expect(Directory(old).existsSync(), isFalse);
    expect(await store.reopen(), isFalse);
    expect(Directory(old).existsSync(), isFalse);
    expect(await store.locateExisting(moved.path), isTrue);
    expect(store.value.storeId, id);
    expect(store.server!.storageLoaded, isTrue);
  });

  test('undelivered data blocks a folder move; clearing it requires the existing explicit action', () async {
    seed('ready');
    await store.initialize();
    final old = store.value.root;
    final parent = Directory('${root.path}/other')..createSync();
    expect(await store.chooseParent(parent.path), isFalse);
    expect(store.value.root, old);
    expect(File('$old/${'a' * 32}/result.mp4').readAsBytesSync(), [1, 2, 3]);
    store.server!.clearResult('a' * 32);
    expect(await store.chooseParent(parent.path), isTrue);
  });

  test('wrong identity and missing journal are refused without creating replacement files', () async {
    await store.initialize();
    await store.useDefault();
    final parent = Directory('${root.path}/wrong')..createSync();
    File('${parent.path}/store.json')
        .writeAsStringSync(jsonEncode({'schema': 1, 'id': 'f' * 32}));
    expect(await store.locateExisting(parent.path), isFalse);
    expect(File('${parent.path}/journal.jsonl').existsSync(), isFalse);
    expect(store.value.root, endsWith('data'));
  });

  test(
    'failed settings commit retains the previous options and supports retry',
    () async {
      await store.initialize();
      await store.useDefault();
      final file = getConfig(), backup = File('${root.path}/previous.json');
      file.renameSync(backup.path);
      final obstacle = Directory(file.path)..createSync();
      expect(
        await store.saveOptions(
          limits: const CompanionLimits(quotaBytes: 2048 * mebibyte),
          keepAwake: true,
          deliveredDays: 7,
        ),
        isFalse,
      );
      expect(store.value.keepAwake, isFalse);
      expect(store.value.limits.quotaBytes, 1024 * mebibyte);
      obstacle.deleteSync();
      backup.renameSync(file.path);
      expect(
        await store.saveOptions(
          limits: const CompanionLimits(quotaBytes: 2048 * mebibyte),
          keepAwake: true,
          deliveredDays: 7,
        ),
        isTrue,
      );
    },
  );

  test('unreadable preferences do not overwrite a valid store and may be retried after repair', () async {
    await store.initialize();
    await store.useDefault();
    final saved = getConfig().readAsStringSync();
    await store.close();
    getConfig().writeAsStringSync('{');
    store = make();
    await store.initialize();
    expect(store.canConfigure, isFalse);
    expect(getConfig().readAsStringSync(), '{');
    getConfig().writeAsStringSync(saved);
    await store.retryInitialization();
    expect(store.error, isNull);
    expect(store.server!.storageLoaded, isTrue);
  });

  test('retention clears only delivered copies with an old verified timestamp; receipts stay', () async {
    final now = DateTime.utc(2026, 11, 7);
    seed(
      'delivered',
      deliveredAt: now.subtract(const Duration(days: 8)).millisecondsSinceEpoch,
    );
    seed(
      'ready',
      id: 'b' * 32,
      deliveredAt: now.subtract(const Duration(days: 8)).millisecondsSinceEpoch,
    );
    seed('delivered', id: 'c' * 32);
    seed(
      'delivered',
      id: 'd' * 32,
      deliveredAt: now.add(const Duration(days: 8)).millisecondsSinceEpoch,
    );
    await store.initialize();
    expect(store.server!.clearExpiredDelivered(7, now: now), 1);
    expect(
      File('${store.value.root}/${'a' * 32}/result.mp4').existsSync(),
      isFalse,
    );
    for (final id in ['b', 'c', 'd']) {
      expect(
        File('${store.value.root}/${id * 32}/result.mp4').existsSync(),
        isTrue,
      );
    }
    expect(
      store.server!.jobs.firstWhere((j) => j['id'] == 'a' * 32)['state'],
      'delivered',
    );
    expect(store.server!.clearExpiredDelivered(0, now: now), 0);
  });

  test('manual working cleanup preserves ready data, unrelated files and durable job records', () async {
    seed('failed');
    seed('ready', id: 'b' * 32);
    seed('delivered', id: 'c' * 32);
    final input = File('${root.path}/data/${'a' * 32}/input.mp4')
      ..writeAsBytesSync([1, 2, 3, 4, 5]);
    final unrelated = File('${root.path}/data/${'a' * 32}/keep.txt')
      ..writeAsStringSync('keep');
    await store.initialize();
    store.server!.clearWorkingFiles({'a' * 32, 'b' * 32, 'c' * 32});
    expect(input.existsSync(), isFalse);
    expect(unrelated.readAsStringSync(), 'keep');
    expect(
      File('${store.value.root}/${'b' * 32}/result.mp4').existsSync(),
      isTrue,
    );
    expect(store.server!.jobs, hasLength(3));
  });

  test(
    'a damaged legacy journal blocks creating an unrelated replacement store',
    () async {
      final legacy = Directory('${root.path}/data')..createSync();
      final journal = File('${legacy.path}/journal.jsonl')
        ..writeAsStringSync('not-json\n');
      await store.initialize();
      expect(store.error, isNotNull);
      expect(store.needsSetup, isFalse);
      final parent = Directory('${root.path}/replacement')..createSync();
      expect(await store.chooseParent(parent.path), isFalse);
      expect(Directory('${parent.path}/SmartCompressor').existsSync(), isFalse);
      expect(journal.readAsStringSync(), 'not-json\n');
      expect(getConfig().existsSync(), isFalse);
    },
  );
}
