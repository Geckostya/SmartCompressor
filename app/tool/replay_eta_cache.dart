import 'dart:convert';
import 'dart:io';

import 'package:smart_compressor/live_progress.dart';
import 'package:smart_compressor/performance_cache.dart';
import 'package:smart_compressor/sha256.dart';

/// Retrospective A/B on separate successful owned-fixture runs. No device calls,
/// no training on the evaluated run and no benchmark constants in the model.
void main(List<String> args) {
  final root = args.single;
  Map<String, dynamic> read(String path) =>
      jsonDecode(File('$root/$path').readAsStringSync())
          as Map<String, dynamic>;
  final training =
      read('xiaomi-app-review/finalcheck/device-result.json')['result'] as Map;
  final evaluated =
      read('xiaomi-app-review/workflow-retry/device-result.json')['result']
          as Map;
  if (training['phase'] != 'saved' ||
      evaluated['phase'] != 'saved' ||
      training['sourceSha256'] != evaluated['sourceSha256']) {
    throw StateError(
      'Expected separate successful runs of the identical owned fixture',
    );
  }
  if (read(
        'xiaomi-app-review/finalcheck/published-copy-verification.json',
      )['matchesPublishedDigest'] !=
      true) {
    throw StateError('Training output was not independently confirmed');
  }
  final facts = File('$root/xiaomi-app-review/baseline/owned-journal.jsonl')
      .readAsLinesSync()
      .map((line) => jsonDecode(line) as Map)
      .last;
  final media = facts['sourceMedia'] as Map;
  if (facts['sourceSha256'] != training['sourceSha256']) {
    throw StateError('Fixture feature identity mismatch');
  }
  final work =
      (media['width'] as num) *
      (media['height'] as num) *
      (media['durationMs'] as num);
  final signature = performanceGroup(
    executor: Sha256.of(utf8.encode('owned-fixture-trace-replay')),
    mime: 'video/mp4',
    inputCodec: media['videoCodec'] as String,
    width: media['width'] as int,
    height: media['height'] as int,
    fps: (media['nominalFrameRate'] as num).toDouble(),
    compact: true,
    metadata: true,
    workingCopy: false,
    route: 'android-default',
    audio: media['hasAudio'] as bool,
    audioCodec: media['audioCodec'] as String?,
    colorSpace: media['colorSpace'] as String?,
    targetKbps: (facts['plannedVideoKbps'] as Map)['compact'] as int,
  )!;
  List<Map> events(Map data) => (data['native'] as List).cast<Map>();
  Map phase(List<Map> data, String name) =>
      data.firstWhere((e) => e['phase'] == name);
  final previous = events(training);
  final trainMs =
      (phase(previous, 'validating_output')['elapsedMs'] as int) -
      (phase(previous, 'encoding')['elapsedMs'] as int);
  final cache = PerformanceCache('replay-local-only')
    ..learn(signature, 'codec', work.toDouble(), trainMs.toDouble());
  final prior = cache.rate(signature, 'codec')!;
  final trace = events(evaluated);
  final beginning = phase(trace, 'encoding'),
      start = beginning['elapsedMs'] as int;
  final ending = trace.firstWhere(
    (e) => e['phase'] == 'validating_output' && e['id'] == beginning['id'],
  );
  final finish = ending['elapsedMs'] as int;
  final live = LiveProgress();
  int? firstReliable;
  final observations = <Map<String, Object?>>[];
  for (final event in trace.where(
    (e) =>
        e['id'] == beginning['id'] &&
        (e['elapsedMs'] as int) >= start &&
        (e['elapsedMs'] as int) < finish,
  )) {
    final value = event['phase'] == 'encoding'
        ? 0.0
        : (event['progress'] as num?)?.toDouble();
    if (value == null || value > .9) continue;
    final at = (event['elapsedMs'] as int) - start;
    live.add(value, at);
    final rate = live.rate(at), actual = finish - (event['elapsedMs'] as int);
    if (rate != null) firstReliable ??= at;
    final cold = blendCodecEstimate(
      units: work.toDouble(),
      prior: null,
      liveRate: rate,
      elapsedMs: at,
    ).fullMilliseconds;
    final warm = blendCodecEstimate(
      units: work.toDouble(),
      prior: prior,
      liveRate: rate,
      elapsedMs: at,
      liveAgeMs: firstReliable == null ? 0 : at - firstReliable,
    ).fullMilliseconds;
    observations.add({
      'sinceQueueStartMs': event['elapsedMs'],
      'sinceEncodingStartMs': at,
      'fraction': value,
      'actualRemainingMs': actual,
      'coldEtaMs': cold == null ? null : (1 - value) * cold,
      'warmEtaMs': warm == null ? null : (1 - value) * warm,
    });
  }
  Map first(String key) => observations.firstWhere((row) => row[key] != null);
  double mae(String key, Iterable<Map<String, Object?>> rows) {
    final selected = rows.where((row) => row[key] != null).toList();
    return selected.fold<double>(
          0,
          (sum, row) =>
              sum +
              ((row[key] as num) - (row['actualRemainingMs'] as num)).abs(),
        ) /
        selected.length;
  }

  final common = observations.where(
    (row) => row['coldEtaMs'] != null && row['warmEtaMs'] != null,
  );
  final summary = {
    'method': 'Retrospective replay of real Mi 9T debug production-pipeline callbacks; no new phone installation or physical A/B.',
    'training': 'finalcheck, separate successful saved run',
    'evaluation': 'workflow-retry first encode, held out',
    'trainingCodecMs': trainMs,
    'evaluationCodecMs': finish - start,
    'learnedSamples': prior.samples,
    'coldFirstEta': first('coldEtaMs'),
    'warmFirstEta': first('warmEtaMs'),
    'coldMaeCommonMs': mae('coldEtaMs', common),
    'warmMaeCommonMs': mae('warmEtaMs', common),
    'warmMaeAllObservedMs': mae('warmEtaMs', observations),
    'observations': observations,
  };
  final output = File(
    '$root/deliverables/SmartCompressor-device-ETA-cache-replay-2026-11-15.json',
  );
  output.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(summary));
  stdout.writeln(jsonEncode({...summary}..remove('observations')));
}
