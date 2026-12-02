/// The latest durations of something the app does (in microseconds), kept
/// to a fixed number, for the release gate's percentiles.
class DurationSamples {
  DurationSamples({this.capacity = 512});

  final int capacity;
  final List<int> _micros = <int>[];
  int _next = 0;
  int count = 0;

  void add(int micros) {
    count++;
    if (_micros.length < capacity) {
      _micros.add(micros);
    } else {
      _micros[_next] = micros;
      _next = (_next + 1) % capacity;
    }
  }

  /// The [fraction] percentile in milliseconds (0 when empty).
  double percentileMs(double fraction) {
    if (_micros.isEmpty) return 0;
    final sorted = List<int>.of(_micros)..sort();
    final index = ((sorted.length - 1) * fraction).round();
    return sorted[index] / 1000;
  }

  Map<String, Object> toJson() => {
    'count': count,
    'p50Ms': percentileMs(0.5),
    'p95Ms': percentileMs(0.95),
    'maxMs': percentileMs(1),
  };
}
