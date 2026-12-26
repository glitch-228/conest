/// Private offsets from this controller's run start. A milestone indicates
/// local progress only. Delivery still requires per-message evidence.
enum IsolatedMilestone {
  paired,
  granted,
  expectedGroupVisible,
  actionsStarted,
  burstSubmitted,
  actionsEnded,
  lingerStarted,
  lingerEnded,
}

final class IsolatedLabTiming {
  IsolatedLabTiming._() : _watch = Stopwatch()..start();

  static IsolatedLabTiming? start() =>
      const bool.fromEnvironment('CONEST_ISOLATED_LAB')
      ? IsolatedLabTiming._()
      : null;

  final Stopwatch _watch;
  final _offsets = <String, int>{};

  void mark(IsolatedMilestone event) {
    _offsets.putIfAbsent(event.name, () => _watch.elapsedMilliseconds);
  }

  Map<String, int> get offsetsMs => Map.unmodifiable(_offsets);
}
