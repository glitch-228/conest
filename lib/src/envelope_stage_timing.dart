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
  ratchetAccountQueue,
  ratchetAccountRead,
  ratchetAccountWrite,
  ratchetFilePrepare,
  ratchetFileOpen,
  ratchetFileWrite,
  ratchetFileFlush,
  ratchetFileClose,
  ratchetFileRestrict,
  ratchetFileCommit,
}

/// Bounded, aggregate wall times for the Linux lab's awaited processing stages.
/// Nested stages overlap; their percentiles must not be added together.
class EnvelopeStageTimings {
  EnvelopeStageTimings({this.enabled = true, Stopwatch Function()? stopwatch})
    : _stopwatch = stopwatch ?? Stopwatch.new;

  final bool enabled;
  final Stopwatch Function() _stopwatch;
  /// The existing diagnostic operation owns nested filesystem timings too.
  /// Ordinary writes do not create an owner or retain any samples.
  static EnvelopeStageTimings? get currentOperation {
    final operation = Zone.current[_operationKey];
    if (operation is! QueueOperationTiming) return null;
    final owner = operation.owner;
    return owner.enabled &&
            !owner._closed &&
            operation.end == null &&
            operation.epoch == owner._epoch
        ? owner
        : null;
  }

  final Map<EnvelopeStage, DurationSamples> _samples = {};
  static final Object _scopeKey = Object();
  static final Object _operationKey = Object();
  final List<QueueOperationTiming> _operations = [];
  static const maxActiveOperations = 64;
  static const maxQueueOwners = 16;
  static const slowThresholdMicros = 100000;
  static const maxSlowSamples = 16;
  static const maxSpans = 32;
  static const maxActiveScopes = 16;
  late final Stopwatch _clock = Stopwatch()..start();
  final List<Map<String, Object>> _slow = [];
  int _activeScopes = 0;
  int _scopeCount = 0;
  int _droppedScopes = 0;
  int _droppedOperations = 0;
  int _epoch = 0;
  bool _closed = false;

  void clear() {
    _epoch++;
    _samples.clear();
    _operations.clear();
    _slow.clear();
    _scopeCount = 0;
    _droppedScopes = 0;
    _droppedOperations = 0;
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
    final operation = Zone.current[_operationKey];
    var finished = false;
    return () {
      if (finished) return;
      finished = true;
      watch.stop();
      if (span != null && !matched!.closed) span.end = matched.elapsed;
      if (epoch != _epoch || _closed) return;
      if (operation is QueueOperationTiming && operation.epoch == epoch && operation.end == null) {
        operation.stages.update(stage, (value) => value + watch.elapsedMicroseconds,
            ifAbsent: () => watch.elapsedMicroseconds);
      }
      _samples
          .putIfAbsent(stage, () => DurationSamples(capacity: 256))
          .add(watch.elapsedMicroseconds);
    };
  }

  Future<T> measure<T>(EnvelopeStage stage, Future<T> Function() action) {
    if (_closed || !enabled) return action();
    return _measure(stage, action);
  }

  Future<T> _measure<T>(EnvelopeStage stage, Future<T> Function() action) async {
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

  /// Match existing tail objects, never peer identifiers. Tickets are flat:
  /// no ticket points to another ticket, and no diagnostic per-peer map exists.
  QueueOperationTiming? queueOperation(Object previous, RatchetOperation kind) {
    if (_closed || !enabled) return null;
    final scope = Zone.current[_scopeKey];
    final matched = scope is _EnvelopeScope && identical(scope.owner, this) &&
        scope.epoch == _epoch && !scope.closed ? scope : null;
    final prior = _operations.where((item) => identical(item.tail, previous)).firstOrNull;
    final lane = prior?.lane ?? Object();
    if (matched != null) {
      if (_droppedOperations > 0) matched.operationHistoryIncomplete = true;
      for (final item in _operations.where((item) => identical(item.lane, lane))) {
        if (matched.queueOwners.length == maxQueueOwners) {
          matched.queueOwnersOverflow = true;
          break;
        }
        if (!matched.queueOwners.contains(item)) matched.queueOwners.add(item);
      }
    }
    if (_operations.length == maxActiveOperations) {
      _droppedOperations++;
      if (matched != null) matched.operationHistoryIncomplete = true;
      return null;
    }
    final ticket = QueueOperationTiming(this, _epoch, lane, kind, _clock.elapsedMicroseconds);
    _operations.add(ticket);
    return ticket;
  }

  Future<T> runOperation<T>(QueueOperationTiming? ticket, Future<T> Function() action) async {
    if (ticket == null) return action();
    ticket.started = _clock.elapsedMicroseconds;
    try {
      return await runZoned(action, zoneValues: {_operationKey: ticket});
    } catch (_) {
      ticket.failed = true;
      rethrow;
    } finally {
      ticket.end = _clock.elapsedMicroseconds;
      _operations.remove(ticket);
    }
  }

  Map<String, Object> matchedJson() => {
    'epoch': _epoch,
    if (enabled && !_closed) 'clockAtSnapshotMs': _clock.elapsedMicroseconds / 1000,
    'thresholdMs': slowThresholdMicros / 1000,
    'completedCount': _scopeCount,
    'droppedScopes': _droppedScopes,
    'activeOperations': _operations.length,
    'droppedOperations': _droppedOperations,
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
  final List<QueueOperationTiming> queueOwners = [];
  bool queueOwnersOverflow = false;
  bool operationHistoryIncomplete = false;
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
      'queueOwnersOverflow': queueOwnersOverflow,
      // A prior global cap hit can hide the owner of a later queue tail.
      'operationHistoryIncomplete': operationHistoryIncomplete,
      'queueOwners': [for (final item in queueOwners) if (item.epoch == owner._epoch) item.report()],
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


/// Fixed categories only; operation tickets never contain peer IDs or payloads.
enum RatchetOperation { status, identity, session, encrypt, decrypt, bulkSend, bulkReceive, bulkRead, forget }

class QueueOperationTiming {
  QueueOperationTiming(this.owner, this.epoch, this.lane, this.kind, this.enqueued);
  final EnvelopeStageTimings owner;
  final int epoch;
  final Object lane;
  final RatchetOperation kind;
  final int enqueued;
  Object? tail;
  int? started;
  int? end;
  bool failed = false;
  final Map<EnvelopeStage, int> stages = {};
  Map<String, Object> report() => {
    'operation': kind.name,
    'enqueueMs': enqueued / 1000,
    if (started != null) 'startMs': started! / 1000,
    if (end != null) 'endMs': end! / 1000,
    'incomplete': end == null,
    'failed': failed,
    'overlappingStageTotalsMs': {for (final item in stages.entries) item.key.name: item.value / 1000},
  };
}
