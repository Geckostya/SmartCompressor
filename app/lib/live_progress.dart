import 'dart:math' as math;

/// Learns one monotonic codec pass from observed progress. It never advances a
/// fraction on a timer, and does not infer verification/publication duration.
class LiveProgress {
  final _points = <(int, double)>[];
  int? _lastAdvance;
  double? _lastRate;
  double? get fraction => _points.isEmpty ? null : _points.last.$2;

  void reset() {
    _points.clear();
    _lastAdvance = null;
    _lastRate = null;
  }

  void add(double value, int milliseconds) {
    if (!value.isFinite || value < 0 || value > 1 || milliseconds < 0) return;
    if (_points.isNotEmpty &&
        (milliseconds < _points.last.$1 || value < _points.last.$2 - .005)) {
      reset(); // A software fallback/retry is a new pass, not negative speed.
    }
    if (_points.isEmpty || value > _points.last.$2) _lastAdvance = milliseconds;
    if (_points.isNotEmpty && milliseconds == _points.last.$1) {
      _points[_points.length - 1] = (
        milliseconds,
        math.max(value, _points.last.$2),
      );
      return;
    }
    _points.add((milliseconds, value));
    while (_points.length > 2 && milliseconds - _points.first.$1 > 30000) {
      _points.removeAt(0);
    }
    if (_points.length > 160) _points.removeAt(0);
  }

  bool stalled(int now, {double? referenceRate}) {
    // Integer percent callbacks can legitimately repeat on long videos.
    final speed = _lastRate ?? referenceRate;
    final tolerance = speed == null
        ? 5000.0
        : math.max(5000.0, math.min(60000.0, .02 / speed));
    return now - (_lastAdvance ?? 0) > tolerance;
  }

  double? rate(int now) {
    if (_points.length < 6 || stalled(now)) return null;
    final span = _points.last.$1 - _points.first.$1;
    final advance = _points.last.$2 - _points.first.$2;
    if (span < 3000 || advance < .02 - .000001) return null;
    final origin = _points.first.$1;
    final meanX =
        _points.fold<double>(0, (sum, p) => sum + p.$1 - origin) /
        _points.length;
    final meanY =
        _points.fold<double>(0, (sum, p) => sum + p.$2) / _points.length;
    double xx = 0, xy = 0, yy = 0;
    for (final point in _points) {
      final dx = point.$1 - origin - meanX, dy = point.$2 - meanY;
      xx += dx * dx;
      xy += dx * dy;
      yy += dy * dy;
    }
    if (xx <= 0 || yy <= 0 || xy <= 0) return null;
    final slope = xy / xx;
    final fit = xy * xy / (xx * yy);
    if (!slope.isFinite || slope <= 0 || fit < .85) return null;
    _lastRate = slope;
    return slope;
  }

  Duration? remaining(int now) {
    final speed = rate(now), value = fraction;
    if (speed == null || value == null || value >= 1) return null;
    final ms = (1 - value) / speed;
    return ms.isFinite && ms > 0 ? Duration(milliseconds: ms.round()) : null;
  }
}
