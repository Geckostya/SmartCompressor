import 'package:flutter_test/flutter_test.dart';
import 'package:smart_compressor/live_progress.dart';

void main() {
  test('phase start and progress in the same millisecond retain the latest fraction', () {
    final live = LiveProgress()
      ..add(0, 0)
      ..add(.1, 0);
    expect(live.fraction, .1);
    expect(live.remaining(0), isNull);
    expect(live.stalled(6000), true);
  });
  test('first active video learns a rate without completed history', () {
    final live = LiveProgress();
    live.add(0, 0);
    expect(live.remaining(0), isNull);
    for (var ms = 250; ms <= 5000; ms += 250) {
      live.add(ms / 100000, ms);
      if (ms < 3000) expect(live.remaining(ms), isNull);
    }
    expect(live.remaining(5000), const Duration(seconds: 95));
    expect(live.fraction, .05);
  });
  test(
    'integer progress, irregular callbacks and zero duration stay honest',
    () {
      final live = LiveProgress();
      for (var ms = 0; ms <= 6000; ms += 250) {
        live.add((ms ~/ 1000) / 100, ms);
      }
      expect(live.remaining(6000)!.inSeconds, closeTo(94, 5));
      live.reset();
      for (var n = 0; n < 20; n++) {
        live.add(0, n * 250);
      }
      expect(live.remaining(5000), isNull);
    },
  );
  test('stall stops ETA and does not manufacture progress', () {
    final live = LiveProgress();
    for (var ms = 0; ms <= 5000; ms += 250) {
      live.add(ms / 100000, ms);
    }
    expect(live.remaining(5000), isNotNull);
    expect(live.stalled(11000), isTrue);
    expect(live.remaining(11000), isNull);
    expect(live.fraction, .05);
  });
  test('new codec pass and restart discard the prior estimate', () {
    final live = LiveProgress();
    for (var ms = 0; ms <= 5000; ms += 250) {
      live.add(.4 + ms / 100000, ms);
    }
    expect(live.remaining(5000), isNotNull);
    live.add(0, 6000);
    expect(live.remaining(6000), isNull);
    live.reset();
    expect(live.fraction, isNull);
  });
  test(
    'invalid and sharply unstable samples cannot produce a confident ETA',
    () {
      final live = LiveProgress();
      live.add(double.nan, 1);
      live.add(-1, 2);
      live.add(2, 3);
      expect(live.fraction, isNull);
      for (var ms = 0; ms <= 4000; ms += 250) {
        live.add(ms < 4000 ? 0 : .5, ms);
      }
      expect(live.remaining(4000), isNull);
    },
  );
}
