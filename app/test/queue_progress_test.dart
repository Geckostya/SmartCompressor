import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/queue_progress.dart';

QueueCost cost(
  String id, {
  double size = 100,
  String group = 'local-jpeg',
  bool done = false,
  Map<String, double>? measured,
}) => QueueCost(
  id: id,
  group: group,
  units: {'prepare': size, 'compress': size * 10, 'publish': size},
  measured:
      measured ??
      (done ? {'prepare': size, 'compress': size * 2, 'publish': size} : {}),
  done: done,
);
void main() {
  test('unknown cost has no fabricated percentage or ETA', () {
    final estimate = estimateQueue([cost('active')], []);
    expect(estimate.fraction, isNull);
    expect(estimate.remaining, isNull);
  });
  test('actual phase costs weight a larger file and appended tail', () {
    final history = [cost('sample', done: true)];
    final active = cost('active'), large = cost('large', size: 300);
    final estimate = estimateQueue(
      [active, large],
      history,
      activeId: 'active',
      activeStep: 'prepare',
      fraction: .5,
    );
    expect(estimate.fraction, closeTo(50 / 1600, .000001));
    expect(estimate.remaining, isNull, reason: 'One sample is not an ETA');
    final appended = estimateQueue(
      [active, large, cost('tail', size: 400)],
      history,
      activeId: 'active',
      activeStep: 'prepare',
      fraction: .5,
    );
    expect(appended.fraction, closeTo(50 / 3200, .000001));
  });
  test(
    'ETA requires three stable samples and includes all remaining stages',
    () {
      final history = [for (var n = 0; n < 3; n++) cost('$n', done: true)];
      final estimate = estimateQueue(
        [cost('active')],
        history,
        activeId: 'active',
        finishedSteps: {'prepare'},
      );
      expect(estimate.fraction, .25);
      expect(estimate.remaining, const Duration(milliseconds: 300));
    },
  );
  test('different backend and unstable throughput suppress ETA', () {
    final history = [
      cost('1', done: true),
      cost('2', done: true),
      cost(
        '3',
        done: true,
        measured: {'prepare': 1000, 'compress': 2000, 'publish': 1000},
      ),
    ];
    expect(estimateQueue([cost('active')], history).remaining, isNull);
    expect(
      estimateQueue([cost('remote', group: 'pc')], history).fraction,
      isNull,
    );
  });
  test('only confirmed saved completion can produce exact 100 percent', () {
    expect(estimateQueue([cost('saved', done: true)], []).fraction, 1);
    expect(
      estimateQueue(
        [cost('unknown', size: -1)],
        [cost('sample', done: true)],
      ).fraction,
      isNull,
    );
    expect(estimateQueue([], []).fraction, isNull);
  });
}
