import 'duration_samples.dart';

/// Fixed names only: neither envelope identifiers nor peer-controlled labels.
enum EnvelopeStage {
  batchDispatch,
  parkedSave,
  ackDecrypt,
  ackDispatch,
  attachmentDecrypt,
  attachmentPrepare,
  attachmentSave,
  groupCallDecrypt,
  groupCallReceive,
  ratchetPeerQueue,
  ratchetRead,
  ratchetWrite,
  ratchetEngine,
}

/// Bounded, aggregate wall times for the Linux lab's awaited processing stages.
/// Nested stages overlap; their percentiles must not be added together.
class EnvelopeStageTimings {
  EnvelopeStageTimings({Stopwatch Function()? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch.new;

  final Stopwatch Function() _stopwatch;
  final Map<EnvelopeStage, DurationSamples> _samples = {};
  int _epoch = 0;
  bool _closed = false;

  void clear() {
    _epoch++;
    _samples.clear();
  }

  void close() {
    clear();
    _closed = true;
  }

  /// Closing an old measurement after reset must not resurrect old state.
  void Function() start(EnvelopeStage stage) {
    if (_closed) return () {};
    final epoch = _epoch;
    final watch = _stopwatch()..start();
    var finished = false;
    return () {
      if (finished) return;
      finished = true;
      watch.stop();
      if (epoch != _epoch) return;
      _samples
          .putIfAbsent(stage, () => DurationSamples(capacity: 256))
          .add(watch.elapsedMicroseconds);
    };
  }

  Future<T> measure<T>(EnvelopeStage stage, Future<T> Function() action) async {
    final finish = start(stage);
    try {
      return await action();
    } finally {
      finish();
    }
  }

  T measureSync<T>(EnvelopeStage stage, T Function() action) {
    final finish = start(stage);
    try {
      return action();
    } finally {
      finish();
    }
  }

  Map<String, Object> toJson() => {
    for (final stage in EnvelopeStage.values)
      if (_samples[stage] case final samples?)
        stage.name: {
          ...samples.toJson(),
          'sampleCount': samples.count.clamp(0, 256),
        },
  };
}
