import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_compressor/main.dart';
import 'package:smart_compressor/media_catalog.dart';
import 'package:smart_compressor/media_picker_page.dart';

/// Opt-in, owned emulator MediaStore corpus. No user library writes/deletes.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('SC_GALLERY_BENCH');
  const label = String.fromEnvironment('SC_GALLERY_LABEL', defaultValue: 'run');
  testWidgets('real catalog cold/warm scrolling and history SHA', (
    tester,
  ) async {
    final manifest = jsonDecode(
      await File(
        '/sdcard/Android/data/com.example.smart_compressor/files/sc-gallery-perf/manifest.json',
      ).readAsString(),
    ) as Map<String, dynamic>;
    final native = const MediaCatalog();
    final entries = <MediaEntry>[];
    for (var offset = 0; ; offset += 60) {
      final page = await native.page(offset: offset);
      entries.addAll(page.items.where((e) => manifest.containsKey(e.name)));
      if (!page.hasMore) break;
    }
    expect(entries.length, greaterThanOrEqualTo(120));
    final catalog = _MeasuredCatalog(native, entries);
    final history = <String, CatalogHistory>{
      for (var index = 0; index < entries.length; index += 5)
        entries[index].uri: CatalogHistory(
          label: 'Есть запись о сжатии',
          detail: 'Synthetic benchmark history',
          digest: manifest[entries[index].name] as String,
        ),
    };
    final output = Directory(
      '/sdcard/Android/data/com.example.smart_compressor/files/sc-gallery-perf',
    );
    for (final pass in ['cold', 'warm']) {
      final frames = <FrameTiming>[];
      void timing(List<FrameTiming> values) => frames.addAll(values);
      SchedulerBinding.instance.addTimingsCallback(timing);
      final watch = Stopwatch()..start();
      final beginThumbs = catalog.thumbnails.length;
      final beginHistory = catalog.history.length;
      const nativeMetrics = MethodChannel('smartcompressor/media');
      final beforeNative =
          await nativeMetrics.invokeMapMethod<String, int>(
            'catalogPerformance',
          ) ??
          {};
      int? firstListMs;
      await tester.pumpWidget(
        MaterialApp(
          theme: SmartCompressorApp.theme,
          home: MediaPickerPage(catalog: catalog, history: history),
        ),
      );
      for (var step = 0; step < 80; step++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        final scrollable = find.byType(CustomScrollView);
        if (scrollable.evaluate().isNotEmpty) {
          firstListMs ??= watch.elapsedMilliseconds;
          await tester.drag(
            scrollable.first,
            Offset(0, step < 40 ? -180 : 180),
          );
        }
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 400)),
      );
      await tester.pump();
      watch.stop();
      SchedulerBinding.instance.removeTimingsCallback(timing);
      double percentile(List<double> values, double p) {
        if (values.isEmpty) return 0;
        values.sort();
        return values[((values.length - 1) * p).round()];
      }

      final build = frames
          .map((f) => f.buildDuration.inMicroseconds / 1000)
          .toList();
      final raster = frames
          .map((f) => f.rasterDuration.inMicroseconds / 1000)
          .toList();
      final status = await File('/proc/self/status').readAsString();
      final result = {
        'nativeDelta': {
          for (final entry
              in (await nativeMetrics.invokeMapMethod<String, int>(
                        'catalogPerformance',
                      ) ??
                      {})
                  .entries)
            entry.key: entry.value - (beforeNative[entry.key] ?? 0),
        },
        'label': label,
        'pass': pass,
        'physicalDevice': false,
        'entries': entries.length,
        'historyCandidates': history.length,
        'elapsedMs': watch.elapsedMilliseconds,
        'firstListMs': firstListMs,
        'frames': frames.length,
        'buildP50Ms': percentile(build, .5),
        'buildP95Ms': percentile(build, .95),
        'rasterP50Ms': percentile(raster, .5),
        'rasterP95Ms': percentile(raster, .95),
        'framesOver16_67Ms': frames
            .where(
              (f) =>
                  f.buildDuration.inMicroseconds > 16667 ||
                  f.rasterDuration.inMicroseconds > 16667,
            )
            .length,
        'thumbnailCalls': catalog.thumbnails.length - beginThumbs,
        'thumbnailTotalMs': catalog.thumbnails
            .skip(beginThumbs)
            .fold<int>(0, (a, b) => a + b),
        'historyCalls': catalog.history.length - beginHistory,
        'historyTotalMs': catalog.history
            .skip(beginHistory)
            .fold<int>(0, (a, b) => a + b),
        'vmHwmKiB': int.tryParse(
          RegExp(r'VmHWM:\s+(\d+)').firstMatch(status)?.group(1) ?? '',
        ),
      };
      await File('${output.path}/$label-$pass.json')
          .writeAsString(jsonEncode(result));
      debugPrint('SC_GALLERY_PERF ${jsonEncode(result)}');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  }, skip: !Platform.isAndroid || !enabled);
}

class _MeasuredCatalog extends MediaCatalog {
  _MeasuredCatalog(this.native, this.entries);
  final MediaCatalog native;
  final List<MediaEntry> entries;
  final thumbnails = <int>[];
  final history = <int>[];
  @override
  Future<CatalogAccess> access() => native.access();
  @override
  Future<CatalogPage> page({
    MediaKind kind = MediaKind.all,
    MediaSort sort = MediaSort.largest,
    int offset = 0,
  }) async => CatalogPage(
    items: [
      for (final entry in entries)
        MediaEntry(
          uri: entry.uri,
          name: entry.name,
          mime: entry.mime,
          bytes: entry.bytes,
          modified: entry.modified,
          durationMs: entry.durationMs,
          aliases: entry.aliases,
        ),
    ],
    hasMore: false,
  );
  @override
  Future<Uint8List?> thumbnail(String uri) async {
    final watch = Stopwatch()..start();
    try {
      return await native.thumbnail(uri);
    } finally {
      thumbnails.add(watch.elapsedMilliseconds);
    }
  }

  @override
  Future<bool> matchesHistory(MediaEntry entry, CatalogHistory value) async {
    final watch = Stopwatch()..start();
    try {
      return await native.matchesHistory(entry, value);
    } finally {
      history.add(watch.elapsedMilliseconds);
    }
  }

  @override
  Future<void> cancelHistoryChecks() => native.cancelHistoryChecks();
}
