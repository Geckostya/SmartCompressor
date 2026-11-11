import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/companion_server.dart';

void main() {
  group('companion storage', () {
    const ready = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const delivered = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    late Directory root;
    late File journal;
    late CompanionServer server;

    File result(String id) => File('${root.path}/$id/result.mp4');

    void seed(String id, String state, {bool cleared = false}) {
      result(id).createSync(recursive: true);
      result(id).writeAsBytesSync([1, 2, 3]);
      journal.writeAsStringSync(
        '${jsonEncode({
          'job': {'id': id, 'state': state, 'mime': 'video/mp4', 'bytes': 5, 'resultBytes': 3, if (state == 'delivered') 'publication': id, if (cleared) 'resultCleared': true},
        })}\n',
        mode: FileMode.append,
      );
    }

    Future<void> reopen() async {
      await server.close();
      server = CompanionServer(root: root, worker: '')..loadStorage();
    }

    setUp(() {
      root = Directory.systemTemp.createTempSync('sc-storage-test-');
      journal = File('${root.path}/journal.jsonl');
      server = CompanionServer(root: root, worker: '');
    });

    tearDown(() async {
      await server.close();
      root.deleteSync(recursive: true);
    });

    test(
      'clears only the chosen copy and retains its delivery record',
      () async {
        seed(ready, 'ready');
        seed(delivered, 'delivered');
        final other = File('${root.path}/$delivered/keep.txt')
          ..writeAsStringSync('unrelated');
        server.loadStorage();

        server.clearResult(delivered);
        expect(server.reservedBytes, 3);
        expect(result(ready).existsSync(), isTrue);
        expect(result(delivered).existsSync(), isFalse);
        expect(other.readAsStringSync(), 'unrelated');

        await reopen();
        expect(server.jobs.first, containsPair('publication', delivered));
        expect(server.jobs.first, containsPair('state', 'delivered'));
        expect(server.jobs.first, containsPair('retainedBytes', 0));
        server.clearResult(delivered);
        expect(server.reservedBytes, 3);
      },
    );

    test('counts a cancelled partial upload while Windows blocks cleanup', () async {
      final partial = File('${root.path}/$ready/upload.part')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      journal.writeAsStringSync(
        '${jsonEncode({
          'job': {'id': ready, 'state': 'cancelled', 'mime': 'video/mp4', 'bytes': 12},
        })}\n',
      );

      final handle = partial.openSync();
      try {
        server.loadStorage();
        expect(server.jobs.single, containsPair('state', 'cancelled'));
        expect(partial.existsSync(), isTrue);
        expect(server.reservedBytes, 3);
      } finally {
        handle.closeSync();
      }

      await reopen();
      expect(partial.existsSync(), isFalse);
      expect(server.reservedBytes, 0);
    }, skip: !Platform.isWindows);

    test('reserves retained inputs when opening the store offline', () async {
      seed(ready, 'ready');
      seed(delivered, 'delivered', cleared: true);
      final retained = [
        File('${root.path}/$ready/input.mp4')
          ..writeAsBytesSync([1, 2, 3, 4, 5]),
        File('${root.path}/$delivered/input.mp4')..writeAsBytesSync([6, 7]),
      ];

      server.loadStorage();
      expect(server.reservedBytes, 10);
      expect(server.jobs.first, containsPair('retainedBytes', 0));
      expect(server.jobs.last, containsPair('retainedBytes', 3));

      await reopen();
      expect(server.reservedBytes, 10);
      expect(retained.map((file) => file.lengthSync()), [5, 2]);
      expect(result(ready).existsSync(), isTrue);
      expect(result(delivered).existsSync(), isFalse);
    });

    test('does not reactivate a revoked token from a legacy journal', () async {
      final revoked = 'a' * 64;
      final entries = [
        {'peer': revoked},
        {'peer': null},
        {'peer': revoked},
      ].map(jsonEncode).join('\n');
      journal.writeAsStringSync('$entries\n');
      seed(ready, 'ready');

      server.loadStorage();
      expect(server.paired, isFalse);
      expect(server.jobs.single, containsPair('state', 'ready'));
      expect(result(ready).readAsBytesSync(), [1, 2, 3]);

      await server.close();
      final fresh = jsonEncode({'peer': 'b' * 64});
      journal.writeAsStringSync('$fresh\n', mode: FileMode.append);
      await reopen();
      expect(server.paired, isTrue);
    });

    test('repeated shutdown releases the lock and preserves jobs', () async {
      seed(ready, 'ready');
      server.loadStorage();
      final closing = server.close();
      expect(server.close(), same(closing));

      await closing;
      expect(server.storageLoaded, isFalse);
      await reopen();
      expect(server.jobs.single, containsPair('state', 'ready'));
      expect(result(ready).readAsBytesSync(), [1, 2, 3]);
    });

    for (final phase in [
      'awaiting_input',
      'queued',
      'encoding',
      'storage_wait',
    ]) {
      test('local cancellation of $phase survives restart and repetition', () async {
        final input = File('${root.path}/$ready/input.mp4')
          ..createSync(recursive: true)
          ..writeAsBytesSync([1, 2, 3]);
        final partial = File('${root.path}/$ready/upload.part')
          ..writeAsBytesSync([4, 5]);
        final other = File('${root.path}/$ready/keep.txt')
          ..writeAsStringSync('unrelated');
        journal.writeAsStringSync(
          '${jsonEncode({
            'job': {'id': ready, 'state': phase, 'mime': 'video/mp4', 'bytes': 3},
          })}\n',
        );
        server.loadStorage();

        expect(
          await server.cancelJob(ready),
          containsPair('state', 'cancelled'),
        );
        expect(input.existsSync(), isFalse);
        expect(partial.existsSync(), isFalse);
        expect(other.readAsStringSync(), 'unrelated');
        expect(server.reservedBytes, 0);
        final length = journal.lengthSync();
        await server.cancelJob(ready);
        expect(journal.lengthSync(), length);

        await reopen();
        expect(server.jobs.single, containsPair('state', 'cancelled'));
        expect(server.reservedBytes, 0);
        expect(other.readAsStringSync(), 'unrelated');
      });
    }

    test('local cancellation waits for a durable journal record', () async {
      final input = File('${root.path}/$ready/input.mp4')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      journal.writeAsStringSync(
        '${jsonEncode({
          'job': {'id': ready, 'state': 'queued', 'mime': 'video/mp4', 'bytes': 3},
        })}\n',
      );
      server.loadStorage();
      final intact = journal.readAsStringSync();
      journal.writeAsStringSync('');

      await expectLater(
        server.cancelJob(ready),
        throwsA(isA<FileSystemException>()),
      );
      expect(input.readAsBytesSync(), [1, 2, 3]);
      expect(server.jobs.single, containsPair('state', 'queued'));
      expect(journal.readAsStringSync(), isEmpty);

      journal.writeAsStringSync(intact);
      expect(await server.cancelJob(ready), containsPair('state', 'cancelled'));
      expect(input.existsSync(), isFalse);
    });

    for (final phase in ['ready', 'delivered']) {
      test('local cancellation preserves a $phase result', () async {
        seed(ready, phase);
        server.loadStorage();
        final originalJournal = journal.readAsStringSync();

        await expectLater(server.cancelJob(ready), throwsStateError);
        expect(result(ready).readAsBytesSync(), [1, 2, 3]);
        expect(journal.readAsStringSync(), originalJournal);
        expect(server.jobs.single, containsPair('state', phase));
      });
    }

    test('refuses to initialize over a missing journal with managed jobs', () {
      seed(ready, 'ready');
      final detached = journal.renameSync(
        '${root.path}/journal-detached.jsonl',
      );

      expect(server.loadStorage, throwsA(isA<FileSystemException>()));
      expect(server.storageLoaded, isFalse);
      expect(journal.existsSync(), isFalse);
      expect(result(ready).readAsBytesSync(), [1, 2, 3]);

      journal.createSync();
      expect(server.loadStorage, throwsA(isA<FileSystemException>()));
      expect(journal.lengthSync(), 0);
      journal.deleteSync();

      detached.renameSync(journal.path);
      server.loadStorage();
      expect(server.jobs.single, containsPair('state', 'ready'));
    });

    for (final sameLength in [false, true]) {
      test(
        'refuses result cleanup when the open journal is changed ($sameLength)',
        () async {
          seed(ready, 'ready');
          seed(delivered, 'delivered');
          server.loadStorage();
          final previous = journal.readAsStringSync();
          final replacement = sameLength
              ? previous.replaceAll(
                  '"publication":"$delivered"',
                  '"publication":"$ready"',
                )
              : '';
          journal.writeAsStringSync(replacement);

          expect(
            () => server.clearResult(delivered),
            throwsA(isA<FileSystemException>()),
          );
          expect(result(delivered).readAsBytesSync(), [1, 2, 3]);
          expect(server.jobs.first['resultCleared'], isNull);
          expect(journal.readAsStringSync(), replacement);

          journal.writeAsStringSync(previous);
          server.clearResult(delivered);
          expect(result(delivered).existsSync(), isFalse);
          await reopen();
          expect(server.jobs.first, containsPair('resultCleared', true));
        },
      );
    }

    test('finishes confirmed cleanup after reopening storage', () {
      seed(ready, 'ready', cleared: true);
      seed(delivered, 'delivered');
      server.loadStorage();

      expect(result(ready).existsSync(), isFalse);
      expect(result(delivered).existsSync(), isTrue);
      expect(server.reservedBytes, 3);
    });

    test('clearing history keeps managed files and unfinished jobs', () async {
      seed(ready, 'ready');
      seed(delivered, 'delivered');
      server.loadStorage();

      server.clearHistory({ready, delivered});
      expect(result(ready).existsSync(), isTrue);
      expect(result(delivered).existsSync(), isTrue);
      expect(
        server.visibleJobs.map((j) => j['id']),
        containsAll([ready, delivered]),
      );
      expect(server.clearableHistory, isEmpty);
      expect(server.diagnosticReport().json, isNot(contains(delivered)));

      await reopen();
      expect(server.jobs, hasLength(2));
      expect(server.diagnosticReport().eventCount, 1);
      expect(server.diagnosticReport().json, contains(ready));
    });

    test(
      'keeps new-job pause across restart and offline storage access',
      () async {
        expect(server.acceptingNew, isTrue);
        server.acceptNew(false);

        await reopen();
        expect(server.acceptingNew, isFalse);
        expect(server.online, isFalse);

        server.acceptNew(true);
        await reopen();
        expect(server.acceptingNew, isTrue);
      },
    );
  });
}
