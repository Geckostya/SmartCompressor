import 'dart:math' as math;

/// Cost in measured milliseconds, rather than a file-count percentage. I/O is
/// scaled by bytes; compression by photo pixels or video pixel-milliseconds.
/// Unknown models stay indeterminate. No timer manufactures media progress.
class QueueCost {
  const QueueCost({
    required this.id,
    required this.group,
    required this.units,
    required this.measured,
    required this.done,
    this.terminal = false,
  });
  final String id, group;
  final Map<String, double> units, measured;
  final bool done;
  final bool terminal;
}

enum QueueEstimateScope { pipeline, encodingQueue, currentEncoding }

class QueueRate {
  const QueueRate(
    this.millisecondsPerUnit, {
    required this.samples,
    required this.stable,
  });
  final double millisecondsPerUnit;
  final int samples;
  final bool stable;
}

/// Display sanity only, never a file size, duration or processing limit.
Duration? predictionDuration(double milliseconds) =>
    milliseconds.isFinite &&
        milliseconds >= 0 &&
        milliseconds <= const Duration(days: 365).inMilliseconds
    ? Duration(milliseconds: milliseconds.round())
    : null;

class QueueEstimate {
  const QueueEstimate(
    this.fraction,
    this.remaining, {
    this.scope = QueueEstimateScope.pipeline,
    this.stalled = false,
    this.initial = false,
  });
  final double? fraction;
  final Duration? remaining;
  final QueueEstimateScope scope;
  final bool stalled;
  final bool initial;
}

QueueEstimate estimateQueue(
  List<QueueCost> queue,
  Iterable<QueueCost> history, {
  String? activeId,
  String? activeStep,
  double? fraction,
  Set<String> finishedSteps = const {},
  QueueRate? Function(String group, String step)? model,
}) {
  if (queue.isEmpty) return const QueueEstimate(null, null);
  if (queue.every((row) => row.done || row.terminal)) {
    return const QueueEstimate(1, Duration.zero);
  }
  final samples = <(String, String), List<double>>{};
  for (final row in history.where((row) => row.done)) {
    for (final step in row.units.entries) {
      final elapsed = row.measured[step.key];
      if (step.value <= 0 ||
          elapsed == null ||
          elapsed <= 0 ||
          !elapsed.isFinite) {
        continue;
      }
      final values = samples.putIfAbsent((row.group, step.key), () => []);
      values.add(elapsed / step.value);
      if (values.length > 8) values.removeAt(0);
    }
  }
  double total = 0, completed = 0;
  bool reliable = true;
  for (final row in queue) {
    if (row.terminal && !row.done) continue; // Cancelled/failed work is no longer pending; never trains a success rate.
    if (row.units.isEmpty) return const QueueEstimate(null, null);
    for (final step in row.units.entries) {
      if (step.value == 0) continue;
      if (!step.value.isFinite || step.value < 0) {
        return const QueueEstimate(null, null);
      }
      final measured = row.measured[step.key];
      double cost;
      if (row.done && measured != null && measured > 0) {
        cost = measured;
      } else {
        final learned = model?.call(row.group, step.key);
        final values = model == null
            ? samples[(row.group, step.key)]
            : learned == null
            ? null
            : [learned.millisecondsPerUnit];
        if (values == null || values.isEmpty) {
          return const QueueEstimate(null, null);
        }
        final sorted = values.toList()..sort();
        final rate = sorted[sorted.length ~/ 2];
        cost = rate * step.value;
        final deviations = sorted.map((n) => (n - rate).abs() / rate).toList()
          ..sort();
        reliable &=
            learned?.stable ?? (sorted.length >= 3 && deviations.last <= .35);
      }
      total += cost;
      if (row.done ||
          (row.id == activeId && finishedSteps.contains(step.key))) {
        completed += cost;
      } else if (row.id == activeId &&
          activeStep == step.key &&
          fraction != null &&
          fraction.isFinite) {
        completed += cost * fraction.clamp(0, 1);
      }
    }
  }
  if (total <= 0 || !total.isFinite) return const QueueEstimate(null, null);
  return QueueEstimate(
    (completed / total).clamp(0, 1),
    (reliable || model != null)
        ? predictionDuration(math.max(0, total - completed))
        : null,
    initial: model != null,
  );
}
