import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_picker_page.dart';
import 'package:smart_compressor/sha256.dart';

import 'support/jpeg_fixture.dart';

/// Run only on a disposable emulator with synthetic MediaStore fixtures.
/// CI opts in explicitly; this suite never opens permission dialogs or writes
/// media. Grant/revoke access through the emulator harness before each run.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_CATALOG_EMULATOR');
  const expectMedia = bool.fromEnvironment('SC_CATALOG_EXPECT_MEDIA');
  const expectedAccess = String.fromEnvironment('SC_CATALOG_ACCESS');
  const channel = MethodChannel('smartcompressor/media');
  final skip = !Platform.isAndroid || !enabled;

  testWidgets('native catalog access and bounded sorted pages', (tester) async {
    final before = await channel.invokeMapMethod<String, Object?>(
      'catalogAccess',
    );
    expect(before, isNotNull);
    for (final kind in ['images', 'videos']) {
      expect(before![kind], isIn(['full', 'limited', 'denied']));
      if (expectedAccess.isNotEmpty) expect(before[kind], expectedAccess);
    }
    for (final kind in ['all', 'image', 'video']) {
      for (final sort in ['largest', 'newest']) {
        final seen = <String>{};
        int? previous;
        var unknownSeen = false;
        for (var page = 0; page < 3; page++) {
          final result = await channel.invokeMapMethod<String, Object?>(
            'catalogPage',
            {'kind': kind, 'sort': sort, 'offset': page * 2, 'limit': 2},
          );
          expect(result, isNotNull);
          final rows = (result!['items']! as List).cast<Map>();
          expect(rows.length, lessThanOrEqualTo(2));
          expect(result['hasMore'], isA<bool>());
          if (expectMedia && page == 0 && kind == 'all') {
            expect(rows, isNotEmpty);
          }
          if (kind == 'all' &&
              sort == 'largest' &&
              page == 0 &&
              rows.isNotEmpty) {
            final uri = rows.first['uri'] as String;
            final resolved = await channel.invokeListMethod<Object?>(
              'catalogResolve',
              {
                'uris': [uri],
              },
            );
            expect(resolved, hasLength(1));
            expect((resolved!.single as Map)['uri'] == uri, isTrue);
            final thumbnail = await channel.invokeMethod<Uint8List>(
              'catalogThumbnail',
              {'uri': uri},
            );
            // A valid media row can still have no decodable thumbnail.
            if (thumbnail != null) {
              expect(thumbnail.length, inInclusiveRange(2, 256 * 1024));
              expect(thumbnail.take(2), [0xff, 0xd8]);
            }
          }
          for (final row in rows) {
            final uri = Uri.parse(row['uri'] as String);
            // Booleans avoid dumping synthetic catalog contents on failures.
            expect(uri.scheme == 'content' && uri.authority == 'media', isTrue);
            expect(seen.add(uri.toString()), isTrue);
            expect(row['name'], isA<String>());
            expect(row['mime'], isA<String>());
            expect(row['mime'], isIn(['image/jpeg', 'video/mp4']));
            expect(row['aliases'], isA<List>());
            if (kind == 'image') expect(uri.pathSegments[1], 'images');
            if (kind == 'video') expect(uri.pathSegments[1], 'video');
            final value = row[sort == 'largest' ? 'bytes' : 'modified'] as int?;
            if (value == null) {
              unknownSeen = true;
            } else {
              expect(unknownSeen, isFalse);
              if (previous != null) expect(value, lessThanOrEqualTo(previous));
              previous = value;
            }
          }
          if (result['hasMore'] != true) break;
          expect(rows.length, 2);
        }
      }
    }
    expect(
      await channel.invokeMapMethod<String, Object?>('catalogAccess'),
      before,
    );
  }, skip: skip);

  testWidgets('native catalog rejects unsafe URIs and invalid page bounds', (
    tester,
  ) async {
    for (final uri in [
      'file:///sdcard/DCIM/example.jpg',
      'content://untrusted.example/images/1',
      'content://media/external_primary/images/media/1?unexpected=1',
      'content://media/external_primary/audio/media/1',
    ]) {
      final rows = await channel.invokeListMethod<Object?>('catalogResolve', {
        'uris': [uri],
      });
      expect(rows, [containsPair('errorCode', 'unsupported_media')]);
      expect((rows!.single as Map)['uri'], uri);
      expect((rows.single as Map)['mime'], isNull);
      expect(
        await channel.invokeMethod<Uint8List?>('catalogThumbnail', {
          'uri': uri,
        }),
        isNull,
      );
    }
    for (final changes in [
      {'offset': -1},
      {'limit': 0},
      {'limit': 61},
      {'kind': 'audio'},
      {'sort': 'arbitrary'},
    ]) {
      await expectLater(
        channel.invokeMethod<Object?>('catalogPage', {
          'kind': 'all',
          'sort': 'largest',
          'offset': 0,
          'limit': 2,
          ...changes,
        }),
        throwsA(isA<PlatformException>()),
      );
    }
  }, skip: skip);

  testWidgets('native history compares actual JPEG bytes instead of its URI', (
    tester,
  ) async {
    final page = (await channel.invokeMapMethod<String, Object?>(
      'catalogPage',
      {'kind': 'image', 'sort': 'largest', 'offset': 0, 'limit': 60},
    ))!;
    final row = (page['items'] as List).cast<Map>().singleWhere(
      (row) => row['name'] == 'sc_catalog_synthetic_4.jpg',
    );
    final jpeg = base64Decode(jpegQuadrantsBase64);
    final fixture = <int>[
      ...jpeg.take(2),
      0xff,
      0xfe,
      0x01,
      0xf6,
      ...List.filled(500, 4),
      ...jpeg.skip(2),
    ];
    final request = {'uri': row['uri'], 'sha256': Sha256.of(fixture)};
    expect(
      await channel.invokeMethod<bool>('catalogHistoryMatch', request),
      isTrue,
    );
    expect(
      await channel.invokeMethod<bool>('catalogHistoryMatch', {
        ...request,
        'sha256': '0' * 64,
      }),
      isFalse,
    );
    await channel.invokeMethod<void>('cancelCatalogChecks');
    expect(
      await channel.invokeMethod<bool>('catalogHistoryMatch', request),
      isTrue,
    );
  }, skip: skip || !expectMedia);

  for (final scale in [1.0, 2.0]) {
    testWidgets('native catalog picker renders and discards at ${scale}x', (
      tester,
    ) async {
      final root = await channel.invokeMethod<String>('storageRoot');
      expect(root, isNotNull);
      final journal = File('$root/jobs.jsonl');
      final previousJournal = journal.existsSync()
          ? journal.readAsBytesSync()
          : null;
      final boundary = GlobalKey();
      MediaPickerResult? result;
      var returned = false;
      Future<void> waitFor(bool Function() condition) async {
        for (var i = 0; i < 200; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          expect(tester.takeException(), isNull);
          if (condition()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
        }
        fail('Native catalog did not reach the expected state');
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: SmartCompressorApp.theme,
            builder: (context, child) => RepaintBoundary(
              key: boundary,
              child: MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
            ),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  key: const Key('open-catalog-test'),
                  onPressed: () async {
                    result = await Navigator.of(context)
                        .push<MediaPickerResult>(
                          MaterialPageRoute(
                            builder: (_) => const MediaPickerPage(),
                          ),
                        );
                    returned = true;
                  },
                  child: const Text('Open synthetic catalog'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open-catalog-test')));
        await waitFor(() => find.byType(Checkbox).evaluate().isNotEmpty);
        // Allow bounded native thumbnail work to finish without mocking it.
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final directory = Directory('$root/android-catalog-evidence')
            ..createSync(recursive: true);
          final file = File('${directory.path}/catalog-$scale.png');
          await file.writeAsBytes(bytes!.buffer.asUint8List(), flush: true);
          debugPrint('ANDROID_CATALOG_SCREENSHOT ${file.path}');
        } finally {
          image.dispose();
        }
        await tester.ensureVisible(find.byType(Checkbox).first);
        await tester.tap(find.byType(Checkbox).first);
        await tester.pumpAndSettle();
        expect(find.textContaining('Выбрано: 1 ·'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Сбросить выбор?'), findsOneWidget);
        await tester.tap(find.text('Остаться'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Выбрано: 1 ·'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Сбросить выбор'));
        await waitFor(() => returned);
        await tester.pumpAndSettle();
        expect(result, isNull);
        expect(find.byKey(const Key('open-catalog-test')), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(journal.existsSync(), previousJournal != null);
        if (previousJournal != null) {
          expect(journal.readAsBytesSync(), previousJournal);
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }
    }, skip: skip || !expectMedia || expectedAccess != 'full');
  }
}
