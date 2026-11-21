import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/performance_cache.dart';
import 'package:smart_compressor/queue_progress.dart';

String group({
  String? executor,
  String codec = 'video/hevc',
  int width = 1920,
  int height = 1080,
  double fps = 30,
  bool compact = true,
  bool metadata = true,
  bool copy = false,
  String route = 'android-default',
  int target = 2000,
}) => performanceGroup(
  executor: executor ?? 'a' * 64,
  mime: 'video/mp4',
  inputCodec: codec,
  width: width,
  height: height,
  fps: fps,
  compact: compact,
  metadata: metadata,
  workingCopy: copy,
  route: route,
  audio: true,
  audioCodec: 'audio/mp4a-latm',
  targetKbps: target,
)!;

void main() {
  test(
    'corrupt or implausible predictions cannot overflow the displayed duration',
    () {
      expect(predictionDuration(double.infinity), isNull);
      expect(predictionDuration(-1), isNull);
      expect(
        predictionDuration(const Duration(days: 366).inMilliseconds.toDouble()),
        isNull,
      );
      expect(
        blendCodecEstimate(
          units: 1e30,
          prior: const QueueRate(1e9, samples: 3, stable: true),
          liveRate: null,
          elapsedMs: 0,
        ).fullMilliseconds,
        isNull,
      );
    },
  );
  test('remote telemetry without matching proof stays live-only; malformed data cannot train', () {
    final pair = 'a' * 64, profile = 'b' * 64;
    final identity = remoteExecutorProfile(pair, profile);
    final valid = RemotePerformanceSample.parse(
      {'profile': profile, 'fraction': .2, 'ageMs': 200, 'codecMs': 10000},
      pair,
      identity,
    )!;
    expect(valid.confirmed, true);
    expect(valid.codecMilliseconds, 10000);
    final legacy = RemotePerformanceSample.parse(
      {'fraction': .2, 'ageMs': 200},
      pair,
      identity,
    )!;
    expect(legacy.fraction, .2);
    expect(legacy.confirmed, false);
    expect(
      RemotePerformanceSample.parse(
        {'profile': 'c' * 64, 'fraction': .2, 'ageMs': 200},
        pair,
        identity,
      )!.confirmed,
      false,
    );
    for (final raw in [
      null,
      {'fraction': double.nan, 'ageMs': 0},
      {'fraction': 2, 'ageMs': 0},
      {'fraction': .2, 'ageMs': -1},
    ]) {
      expect(RemotePerformanceSample.parse(raw, pair, identity), isNull);
    }
    expect(
      RemotePerformanceSample.parse(
        {
          'profile': profile,
          'fraction': .2,
          'ageMs': 10000,
          'codecMs': double.infinity,
        },
        pair,
        identity,
      )!.codecMilliseconds,
      isNull,
    );
  });
  test('remote executor requires a confirmed pair and execution profile; paths and PCs isolate', () {
    final first = remoteExecutorProfile('a' * 64, 'b' * 64);
    expect(first, isNotNull);
    expect(remoteExecutorProfile('a' * 64, null), isNull);
    expect(remoteExecutorProfile('unknown', 'b' * 64), isNull);
    expect(remoteExecutorProfile('a' * 64, 'changed-path'), isNull);
    expect(remoteExecutorProfile('c' * 64, 'b' * 64), isNot(first));
    expect(remoteExecutorProfile('a' * 64, 'd' * 64), isNot(first));
    expect(group(executor: first, route: 'pc-mf'), isNot(group()));
  });
  test('cold profile has no invented estimate; warm restart restores normalized rates', () async {
    final directory = await Directory.systemTemp.createTemp(
      'sc-performance-cache-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/rates.json');
    final cache = await PerformanceCache.open(file, 'installation-one');
    expect(cache.rate(group(), 'codec'), isNull);
    cache.learn(group(), 'codec', 100000, 50000);
    await cache.save();
    final restarted = await PerformanceCache.open(file, 'installation-one');
    expect(restarted.rate(group(), 'codec')!.millisecondsPerUnit, .5);
    expect(restarted.rate(group(), 'codec')!.samples, 1);
    expect(restarted.rate(group(), 'codec')!.stable, false);
    expect(
      restarted.rate(group(), 'codec')!.millisecondsPerUnit * 200000,
      100000,
    );
    expect(jsonDecode(await file.readAsString())['entries'], hasLength(1));
    final anotherDevice = await PerformanceCache.open(file, 'installation-two');
    expect(
      anotherDevice.rate(group(), 'codec'),
      isNull,
      reason: 'Copied/restored data from another installation is not a training set',
    );
  });

  test('codecs, geometry, fps, target, profile, metadata, copy and executor isolate rates', () {
    final base = group();
    final alternatives = [
      group(executor: 'b' * 64),
      group(codec: 'video/avc'),
      group(width: 640, height: 360),
      group(fps: 60),
      group(compact: false),
      group(metadata: false),
      group(copy: true),
      group(route: 'pc-mf'),
      group(route: 'android-software'),
      group(target: 5000),
    ];
    final cache = PerformanceCache('one')..learn(base, 'codec', 100, 1000);
    expect(alternatives.toSet(), hasLength(alternatives.length));
    for (final other in alternatives) {
      expect(other, isNot(base));
      expect(cache.rate(other, 'codec'), isNull);
    }
    expect(
      performanceGroup(
        executor: null,
        mime: 'video/mp4',
        inputCodec: 'video/hevc',
        width: 1920,
        height: 1080,
        fps: 30,
        compact: true,
        metadata: true,
        workingCopy: false,
        route: 'pc-mf',
        audio: true,
      ),
      isNull,
    );
    expect(
      performanceGroup(
        executor: 'a' * 64,
        mime: 'video/mp4',
        inputCodec: 'video/hevc',
        width: 1920,
        height: 1080,
        fps: null,
        compact: true,
        metadata: true,
        workingCopy: false,
        route: 'android-default',
        audio: true,
      ),
      isNull,
    );
  });

  test(
    'cache contains only hashed groups, rates and time, no source/job metadata',
    () {
      final cache = PerformanceCache('local-installation')
        ..learn(group(), 'codec', 200, 1000);
      final value = cache.toJson();
      expect(
        value.keys,
        unorderedEquals(['revision', 'installation', 'entries']),
      );
      final row = (value['entries'] as List).single as Map;
      expect(row.keys, unorderedEquals(['key', 'samples']));
      expect(row['key'], matches(RegExp(r'^[a-f0-9]{64}:codec$')));
      expect(
        (row['samples'] as List).single.keys,
        unorderedEquals(['at', 'rate']),
      );
    },
  );

  test(
    'old revision, malformed, oversized and incompatible records start cold',
    () async {
      final directory = await Directory.systemTemp.createTemp('sc-bad-cache-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/rates.json');
      final valid = PerformanceCache('one')..learn(group(), 'codec', 100, 1000);
      for (final value in [
        '{broken',
        jsonEncode({...valid.toJson(), 'revision': -1}),
        jsonEncode({...valid.toJson(), 'installation': 'other'}),
        ' ' * (PerformanceCache.maxBytes + 1),
      ]) {
        await file.writeAsString(value);
        expect((await PerformanceCache.open(file, 'one')).keyCount, 0);
      }
      valid.restore({
        'revision': PerformanceCache.revision,
        'installation': 'one',
        'entries': [
          {
            'key': '${group()}:codec',
            'samples': [
              {'at': DateTime.now().millisecondsSinceEpoch, 'rate': double.nan},
            ],
          },
          {'key': 'private/path:codec', 'samples': []},
        ],
      });
      expect(valid.keyCount, 0);
    },
  );

  test('expired and future observations are dropped; stable outliers cannot poison a profile', () {
    var now = 2000000000;
    final cache = PerformanceCache('one', now: () => now);
    for (var n = 0; n < 3; n++) {
      cache.learn(group(), 'codec', 100, 1000);
    }
    cache.learn(group(), 'codec', 100, 100000);
    expect(cache.rate(group(), 'codec')!.samples, 3);
    expect(cache.rate(group(), 'codec')!.stable, true);
    final saved = cache.toJson();
    now += const Duration(days: 15).inMilliseconds;
    expect(cache.rate(group(), 'codec'), isNull);
    cache.restore(saved);
    expect(cache.keyCount, 0);
    now = 0;
    cache.restore(saved);
    expect(cache.keyCount, 0);
  });

  test('entry and observation budgets remain bounded', () {
    var now = 1000000;
    final cache = PerformanceCache('one', now: () => now);
    for (var n = 0; n < 160; n++) {
      final key = n.toRadixString(16).padLeft(64, '0');
      for (var sample = 0; sample < 20; sample++) {
        now++;
        cache.learn(key, 'codec', 100, 1000);
      }
    }
    expect(cache.keyCount, PerformanceCache.maxKeys);
    expect(cache.rate('0' * 64, 'codec'), isNull);
    for (final row in cache.toJson()['entries'] as List) {
      expect((row as Map)['samples'], hasLength(PerformanceCache.maxSamples));
    }
    expect(
      utf8.encode(jsonEncode(cache.toJson())).length,
      lessThan(PerformanceCache.maxBytes),
    );
  });

  test('initial prediction fades continuously into live speed, unknown work stays live-only', () {
    const prior = QueueRate(.5, samples: 1, stable: false);
    expect(
      blendCodecEstimate(
        units: 200000,
        prior: prior,
        liveRate: null,
        elapsedMs: 0,
      ).fullMilliseconds,
      100000,
    );
    expect(
      blendCodecEstimate(
        units: 200000,
        prior: prior,
        liveRate: 1 / 50000,
        elapsedMs: 6500,
      ).fullMilliseconds,
      75000,
    );
    final settled = blendCodecEstimate(
      units: 200000,
      prior: prior,
      liveRate: 1 / 50000,
      elapsedMs: 10000,
    );
    expect(settled.fullMilliseconds, closeTo(50000, .001));
    expect(settled.initial, false);
    expect(
      blendCodecEstimate(
        units: 200000,
        prior: prior,
        liveRate: 1 / 50000,
        elapsedMs: 30000,
        liveAgeMs: 0,
      ).fullMilliseconds,
      100000,
      reason: 'Late first reliable speed still gets a gradual transition',
    );
    expect(
      blendCodecEstimate(
        units: -1,
        prior: prior,
        liveRate: null,
        elapsedMs: 0,
      ).fullMilliseconds,
      isNull,
    );
  });

  test('a weak model is an explicit initial estimate; append weights exclude failed rows', () {
    final cache = PerformanceCache('one');
    cache.learn(group(), 'compress', 100, 1000);
    QueueCost cost(String id, double size, {bool failed = false}) => QueueCost(
      id: id,
      group: group(),
      units: {'compress': size},
      measured: {},
      done: false,
      terminal: failed,
    );
    final first = estimateQueue(
      [cost('one', 100)],
      [],
      model: cache.rate,
      activeId: 'one',
      activeStep: 'compress',
      fraction: .5,
    );
    expect(first.initial, true);
    expect(first.remaining!.inMilliseconds, 500);
    final appended = estimateQueue(
      [cost('one', 100), cost('two', 300), cost('bad', 900, failed: true)],
      [],
      model: cache.rate,
      activeId: 'one',
      activeStep: 'compress',
      fraction: .5,
    );
    expect(appended.fraction, .125);
    expect(appended.remaining!.inMilliseconds, 3500);
  });
}
