import 'dart:async';

import 'duration_samples.dart';

/// Fixed names only: neither envelope identifiers nor peer-controlled labels.
enum EnvelopeStage {
  batchDispatch,
  parkedSave,
  ackDecrypt,
  ackDispatch,
  attachmentDispatch,
  attachmentDecrypt,
  attachmentPrepare,
  attachmentSave,
  groupCallDispatch,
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
  EnvelopeStageTimings({this.enabled = true, Stopwatch Function()? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch.new;

  final bool enabled;
  final Stopwatch Function() _stopwatch;
  final Map<EnvelopeStage, DurationSamples> _samples = {};
  static final Object _scopeKey = Object();
  static const slowThresholdMicros = 100000;
  static const maxSlowSamples = 16;
  static const maxSpans = 32;
  static const maxActiveScopes = 16;
  late final Stopwatch _clock = Stopwatch()..start();
  final List<Map<String, Object>> _slow = [];
  int _activeScopes = 0;
  int _scopeCount = 0;
  int _droppedScopes = 0;
  int _epoch = 0;
  bool _closed = false;

  void clear() {
    _epoch++;
    _samples.clear();
    _slow.clear();
    _scopeCount = 0;
    _droppedScopes = 0;
  }

  void close() {
    clear();
    _closed = true;
  }

  /// Closing an old measurement after reset must not resurrect old state.
  void Function() start(EnvelopeStage stage) {
    if (_closed || !enabled) return () {};
    final epoch = _epoch;
    final watch = _stopwatch()..start();
    final scope = Zone.current[_scopeKey];
    final matched =
        scope is _EnvelopeScope &&
            identical(scope.owner, this) &&
            scope.epoch == epoch &&
            !scope.closed
        ? scope
        : null;
    final span = matched?.begin(stage);
    var finished = false;
    return () {
      if (finished) return;
      finished = true;
      watch.stop();
      if (span != null && !matched!.closed) span.end = matched.elapsed;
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

  /// Fixed, identity-free kinds; a zone follows only work invoked by this
  /// handler. Concurrent unrelated outbound/status work stays outside it.
  Future<T> envelope<T>(
    EnvelopeSampleKind kind,
    Future<T> Function() action,
  ) async {
    if (_closed || !enabled) return action();
    if (_activeScopes >= maxActiveScopes) {
      _droppedScopes++;
      return runZoned(action, zoneValues: {_scopeKey: null});
    }
    final epoch = _epoch;
    final scope = _EnvelopeScope(this, epoch, kind, _clock.elapsedMicroseconds);
    _activeScopes++;
    var failed = false;
    try {
      return await runZoned(action, zoneValues: {_scopeKey: scope});
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      final total = scope.elapsed;
      scope.closed = true;
      _activeScopes--;
      if (epoch == _epoch && !_closed) {
        _scopeCount++;
        if (total >= slowThresholdMicros) {
          if (_slow.length == maxSlowSamples) _slow.removeAt(0);
          _slow.add(scope.report(total, failed));
        }
      }
    }
  }

  Map<String, Object> matchedJson() => {
    'epoch': _epoch,
    'thresholdMs': slowThresholdMicros / 1000,
    'completedCount': _scopeCount,
    'droppedScopes': _droppedScopes,
    'samples': List<Map<String, Object>>.of(_slow),
  };

  Map<String, Object> toJson() => {
    for (final stage in EnvelopeStage.values)
      if (_samples[stage] case final samples?)
        stage.name: {
          ...samples.toJson(),
          'sampleCount': samples.count.clamp(0, 256),
        },
  };
}

/// Deliberately excludes peer-provided kinds, ids, routes and wall-clock time.
enum EnvelopeSampleKind { ack, attachment, groupCall }

class _StageSpan {
  _StageSpan(this.stage, this.start);
  final EnvelopeStage stage;
  final int start;
  int? end;
}

class _EnvelopeScope {
  _EnvelopeScope(this.owner, this.epoch, this.kind, this.offset)
    : watch = owner._stopwatch()..start();
  final EnvelopeStageTimings owner;
  final int epoch;
  final EnvelopeSampleKind kind;
  final int offset;
  final Stopwatch watch;
  final List<_StageSpan> spans = [];
  int droppedSpans = 0;
  bool closed = false;
  int get elapsed => watch.elapsedMicroseconds;

  _StageSpan? begin(EnvelopeStage stage) {
    if (closed) return null;
    if (spans.length == EnvelopeStageTimings.maxSpans) {
      droppedSpans++;
      return null;
    }
    final span = _StageSpan(stage, elapsed);
    spans.add(span);
    return span;
  }

  Map<String, Object> report(int total, bool failed) {
    // Union, never sum, nested/parallel intervals. Residual explicitly
    // includes uninstrumented work; dropped/open spans prevent causal claims.
    final ranges = [
      for (final span in spans)
        (span.start.clamp(0, total), (span.end ?? total).clamp(0, total)),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    var covered = 0;
    var through = 0;
    for (final range in ranges) {
      if (range.$2 > through) {
        covered += range.$2 - (range.$1 > through ? range.$1 : through);
        through = range.$2;
      }
    }
    return {
      'kind': kind.name,
      'offsetMs': offset / 1000,
      'durationMs': total / 1000,
      'failed': failed,
      'coveredMs': covered / 1000,
      'residualMs': (total - covered) / 1000,
      'droppedSpans': droppedSpans,
      'spans': [
        for (final span in spans)
          {
            'stage': span.stage.name,
            'startMs': span.start / 1000,
            'durationMs':
                ((span.end ?? total).clamp(0, total) -
                    span.start.clamp(0, total)) /
                1000,
            'incomplete': span.end == null,
          },
      ],
    };
  }
}
