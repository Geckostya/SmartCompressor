import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'queue_progress.dart';
import 'sha256.dart';

final _groupSignatures = <String, String>{};

String? remoteExecutorProfile(String pairing, Object? profile) {
  if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(pairing) ||
      profile is! String ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(profile)) {
    return null;
  }
  return Sha256.of(utf8.encode('$pairing:$profile'));
}

/// Transport data is consumed only after TLS/pairing and job identity checks.
/// Missing profile proof allows live progress, never a persisted prior.
class RemotePerformanceSample {
  const RemotePerformanceSample(
    this.fraction,
    this.ageMs,
    this.identity,
    this.confirmed,
    this.codecMilliseconds,
  );
  final double fraction;
  final int ageMs;
  final String? identity;
  final bool confirmed;
  final double? codecMilliseconds;
  static RemotePerformanceSample? parse(
    Object? raw,
    String pairing,
    String? expected,
  ) {
    if (raw is! Map || raw['fraction'] is! num || raw['ageMs'] is! int) {
      return null;
    }
    final fraction = (raw['fraction'] as num).toDouble(),
        age = raw['ageMs'] as int;
    if (!fraction.isFinite || fraction < 0 || fraction > 1 || age < 0) {
      return null;
    }
    final identity = remoteExecutorProfile(pairing, raw['profile']);
    final duration = raw['codecMs'] is num
        ? (raw['codecMs'] as num).toDouble()
        : null;
    return RemotePerformanceSample(
      fraction,
      age,
      identity,
      identity != null && identity == expected,
      duration != null &&
              duration.isFinite &&
              duration >= 10 &&
              duration <= 86400000
          ? duration
          : null,
    );
  }
}

/// No media identities or device serials. The native installation token and
/// Android cache directory are excluded from backup; a restored journal is not
/// a training set. Bump the revision when the pipeline/cost model changes.
class PerformanceCache {
  PerformanceCache(this.installation, {int Function()? now})
    : now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const revision = 2;
  static const maxKeys = 128, maxSamples = 8, maxBytes = 128 * 1024;
  static const lifetime = Duration(days: 14);
  static const steps = {
    'prepare',
    'compress',
    'codec',
    'publish',
    'upload',
    'computer',
    'download',
    'verify',
  };
  final String installation;
  final int Function() now;
  final _samples = <String, List<({int at, double rate})>>{};
  final _executors = <String, String>{};
  File? _file;
  Future<void> _writes = Future.value();

  int get keyCount => _samples.length;

  String executor(String? remote) {
    final route = remote ?? 'android';
    final cached = _executors[route];
    if (cached != null) return cached;
    final value = Sha256.of(utf8.encode('$installation:$route'));
    _executors[route] = value;
    if (_executors.length > maxKeys) _executors.remove(_executors.keys.first);
    return value;
  }

  static Future<PerformanceCache> open(
    File file,
    String installation, {
    int Function()? now,
  }) async {
    final cache = PerformanceCache(installation, now: now).._file = file;
    try {
      if (await file.length() <= maxBytes) {
        cache.restore(jsonDecode(await file.readAsString()));
      }
    } on Object {
      /* A missing/evicted/corrupt optional cache is a cold start. */
    }
    return cache;
  }

  void restore(Object? raw) {
    _samples.clear();
    if (raw is! Map ||
        raw['revision'] != revision ||
        raw['installation'] != installation ||
        raw['entries'] is! List) {
      return;
    }
    final rows = raw['entries'] as List;
    if (rows.length > maxKeys) return;
    for (final row in rows) {
      if (row is! Map || row['key'] is! String || row['samples'] is! List) {
        continue;
      }
      final key = row['key'] as String;
      if (!_validKey(key) || _samples.containsKey(key)) continue;
      final samples = row['samples'] as List;
      if (samples.length > maxSamples) continue;
      final clean = <({int at, double rate})>[];
      for (final value in samples) {
        if (value is Map && value['at'] is int && value['rate'] is num) {
          final at = value['at'] as int,
              rate = (value['rate'] as num).toDouble();
          if (_recent(at) && rate.isFinite && rate > 0 && rate < 1e12) {
            clean.add((at: at, rate: rate));
          }
        }
      }
      if (clean.isNotEmpty) _samples[key] = clean;
    }
    _prune();
  }

  bool _recent(int at) =>
      at <= now() + 300000 && now() - at <= lifetime.inMilliseconds;
  static bool _validKey(String value) {
    final parts = value.split(':');
    return parts.length == 2 &&
        RegExp(r'^[a-f0-9]{64}$').hasMatch(parts.first) &&
        steps.contains(parts.last);
  }

  QueueRate? rate(String group, String step) {
    final values = _samples['$group:$step']
        ?.where((v) => _recent(v.at))
        .map((v) => v.rate)
        .toList();
    if (values == null || values.isEmpty) return null;
    values.sort();
    final median = values[values.length ~/ 2];
    final inliers = values
        .where((v) => v >= median / 4 && v <= median * 4)
        .toList();
    final result = inliers[inliers.length ~/ 2];
    return QueueRate(
      result,
      samples: inliers.length,
      stable:
          inliers.length >= 3 &&
          inliers.every((v) => (v - result).abs() / result <= .35),
    );
  }

  /// Called only for the current, successfully saved and verified attempt.
  void learn(String group, String step, double units, double milliseconds) {
    final key = '$group:$step';
    if (!_validKey(key) ||
        !units.isFinite ||
        units <= 0 ||
        !milliseconds.isFinite ||
        milliseconds < 10 ||
        milliseconds > 86400000) {
      return;
    }
    final value = milliseconds / units;
    if (!value.isFinite || value <= 0 || value >= 1e12) return;
    _prune();
    final previous = rate(group, step);
    if (previous != null &&
        previous.samples >= 3 &&
        (value > previous.millisecondsPerUnit * 4 ||
            value < previous.millisecondsPerUnit / 4)) {
      return;
    }
    final samples = _samples.putIfAbsent(key, () => []);
    samples.add((at: now(), rate: value));
    if (samples.length > maxSamples) samples.removeAt(0);
    _prune();
  }

  void _prune() {
    for (final key in _samples.keys.toList()) {
      _samples[key]!.removeWhere((v) => !_recent(v.at));
      if (_samples[key]!.isEmpty) _samples.remove(key);
    }
    if (_samples.length > maxKeys) {
      final keys = _samples.keys.toList()
        ..sort((a, b) => _samples[a]!.last.at.compareTo(_samples[b]!.last.at));
      for (final key in keys.take(_samples.length - maxKeys)) {
        _samples.remove(key);
      }
    }
  }

  Map<String, Object> toJson() {
    _prune();
    return {
      'revision': revision,
      'installation': installation,
      'entries': [
        for (final entry in _samples.entries)
          {
            'key': entry.key,
            'samples': [
              for (final sample in entry.value)
                {'at': sample.at, 'rate': sample.rate},
            ],
          },
      ],
    };
  }

  Future<void> save() {
    final file = _file;
    if (file == null) return Future.value();
    final content = jsonEncode(toJson());
    if (utf8.encode(content).length > maxBytes) return Future.value();
    return _writes = _writes.then((_) async {
      try {
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(content, flush: true);
        await temporary.rename(file.path);
      } on Object {
        /* Optional performance data cannot fail a media job. */
      }
    });
  }
}

/// Hash only bounded, allowlisted characteristics; never filenames, media hashes,
/// coordinates, raw paths, serials or credentials. A missing executor stays cold.
String? performanceGroup({
  required String? executor,
  required String mime,
  required String? inputCodec,
  required int? width,
  required int? height,
  required double? fps,
  required bool compact,
  required bool metadata,
  required bool workingCopy,
  required String route,
  required bool audio,
  int? targetKbps,
  String? audioCodec,
  String? colorSpace,
}) {
  if (executor == null ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(executor) ||
      !{'image/jpeg', 'video/mp4'}.contains(mime) ||
      width == null ||
      height == null ||
      width <= 0 ||
      height <= 0) {
    return null;
  }
  if (mime == 'video/mp4' &&
      (!{'video/avc', 'video/hevc'}.contains(inputCodec) ||
          fps == null ||
          !fps.isFinite ||
          fps <= 0)) {
    return null;
  }
  final descriptor = jsonEncode([
    PerformanceCache.revision,
    executor,
    mime,
    mime == 'video/mp4' ? inputCodec : 'jpeg',
    mime == 'video/mp4' ? 'avc-aac' : 'jpeg',
    (math.min(width, height) / 256).ceil(),
    (math.max(width, height) / 256).ceil(),
    mime == 'video/mp4' ? (fps! / 15).ceil() : 0,
    compact,
    metadata,
    workingCopy,
    route,
    audio,
    mime == 'video/mp4' ? ((targetKbps ?? 0) / 500).ceil() : 0,
    audio ? audioCodec ?? 'unknown' : 'none',
    colorSpace ?? 'unknown',
  ]);
  final cached = _groupSignatures[descriptor];
  if (cached != null) return cached;
  final signature = Sha256.of(utf8.encode(descriptor));
  _groupSignatures[descriptor] = signature;
  if (_groupSignatures.length > 256) {
    _groupSignatures.remove(_groupSignatures.keys.first);
  }
  return signature;
}

/// The initial learned estimate fades into the observed rate over seven seconds.
/// A timer changes this blend, never the observed media fraction.
({double? fullMilliseconds, bool initial}) blendCodecEstimate({
  required double units,
  required QueueRate? prior,
  required double? liveRate,
  required int elapsedMs,
  int? liveAgeMs,
}) {
  final proposed = prior == null || !units.isFinite || units <= 0
      ? null
      : prior.millisecondsPerUnit * units;
  final cached = proposed != null && predictionDuration(proposed) != null
      ? proposed
      : null;
  if (liveRate == null) {
    return (fullMilliseconds: cached, initial: cached != null);
  }
  final live = 1 / liveRate;
  if (predictionDuration(live) == null || live <= 0) {
    return (fullMilliseconds: null, initial: false);
  }
  if (cached == null) return (fullMilliseconds: live, initial: false);
  final weight = ((liveAgeMs ?? elapsedMs - 3000) / 7000).clamp(0.0, 1.0);
  return (
    fullMilliseconds: cached * (1 - weight) + live * weight,
    initial: weight < 1,
  );
}
