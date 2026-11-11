import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/selection_thumbnails.dart';

import '../integration_test/support/jpeg_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final jpg = base64Decode(jpegQuadrantsBase64);
  final digest = 'b' * 64;
  String id(int n) => n.toRadixString(16).padLeft(32, '0');

  test(
    'coalesces reads, copies bytes and bounds LRU without changing originals',
    () async {
      var calls = 0;
      final store = SelectionThumbnails(
        load: (_, _) async {
          calls++;
          return jpg;
        },
      );
      addTearDown(store.dispose);
      final first = await store.load(id(0), digest);
      expect(first, jpg);
      expect(identical(first, jpg), isFalse);
      expect(() => first![0] = 0, throwsUnsupportedError);
      await store.load(id(0), digest);
      expect(calls, 1);
      for (var i = 1; i <= 32; i++) {
        await store.load(id(i), digest);
      }
      expect(store.cachedCount, 32);
      await store.load(id(0), digest);
      expect(calls, 34);
    },
  );

  test(
    'serializes work and caps pending work even with long scrolling',
    () async {
      final gate = Completer<Uint8List?>();
      var calls = 0;
      final store = SelectionThumbnails(
        load: (_, _) {
          calls++;
          return gate.future;
        },
      );
      final reads = [for (var i = 0; i < 32; i++) store.load(id(i), digest)];
      expect(identical(reads.first, store.load(id(0), digest)), isTrue);
      expect(await store.load(id(33), digest), isNull);
      expect(store.pendingCount, 32);
      expect(calls, 1);
      store.dispose();
      expect(await Future.wait(reads), everyElement(isNull));
      gate.complete(jpg);
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(store.cachedCount, 0);
    },
  );

  test(
    'refresh rejects late read and deletion drops only matching jobs',
    () async {
      final gate = Completer<Uint8List?>();
      var calls = 0;
      final store = SelectionThumbnails(
        load: (_, _) {
          calls++;
          return gate.future;
        },
      );
      addTearDown(store.dispose);
      final old = store.load(id(0), digest);
      final fresh = store.refresh(id(0), digest, () async => jpg);
      expect(await old, isNull);
      gate.complete(Uint8List.fromList([255, 216, 0, 217]));
      expect(await fresh, jpg);
      expect(await store.load(id(0), digest), jpg);
      expect(calls, 1);
      store.dropIds({id(0)});
      expect(store.cachedCount, 0);
    },
  );

  test('bad identities, oversized/corrupt bytes and platform failure are placeholders', () async {
    var calls = 0;
    final store = SelectionThumbnails(
      load: (_, _) async {
        calls++;
        if (calls == 1) return Uint8List(SelectionThumbnails.maxBytes + 1);
        if (calls == 2) return Uint8List.fromList([1, 2, 3, 4]);
        throw PlatformException(code: 'unavailable');
      },
    );
    addTearDown(store.dispose);
    expect(await store.load('../escape', digest), isNull);
    expect(await store.load(id(0), 'bad'), isNull);
    expect(calls, 0);
    for (var i = 0; i < 3; i++) {
      expect(await store.load(id(i), digest), isNull);
    }
    expect(calls, 3);
    expect(await store.load(id(0), digest), isNull);
    expect(calls, 3);
  });
}
