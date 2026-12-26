/// The latest durations of something the app does (in microseconds), kept
/// to a fixed number, for the release gate's percentiles.
class DurationSamples {
  DurationSamples({this.capacity = 512});

  final int capacity;
  final List<int> _micros = <int>[];
  int _next = 0;
  int count = 0;

  int get retainedCount => _micros.length;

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
  double percentileMs(double fraction) =>
      _percentileMs(List<int>.of(_micros)..sort(), fraction);

  double _percentileMs(List<int> sorted, double fraction) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * fraction).round();
    return sorted[index] / 1000;
  }

  /// Summarizes the retained window using a single sorted copy.
  ({double p50Ms, double p95Ms, double maxMs}) distributionMs() {
    final sorted = List<int>.of(_micros)..sort();
    return (
      p50Ms: _percentileMs(sorted, 0.5),
      p95Ms: _percentileMs(sorted, 0.95),
      maxMs: _percentileMs(sorted, 1),
    );
  }

  Map<String, Object> toJson() {
    final distribution = distributionMs();
    return {
      'count': count,
      'p50Ms': distribution.p50Ms,
      'p95Ms': distribution.p95Ms,
      'maxMs': distribution.maxMs,
    };
  }
}
