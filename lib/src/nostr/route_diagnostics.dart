import 'dart:async';

/// A debug-channel lab bundle may use the debug or profile VM mode. A
/// mislabeled release bundle still must not collect route diagnostics.
bool nostrRouteDiagnosticsAllowed({
  required bool requested,
  required bool debugChannel,
  required bool releaseMode,
}) => requested && debugChannel && !releaseMode;

/// Only fixed labels and run-local numbers cross this diagnostic boundary.
enum NostrRouteStage {
  run,
  invite,
  paired,
  relay,
  snapshot,
  send,
  chosen,
  fallback,
  stored,
  connect,
  connected,
  connectFailed,
  disconnected,
  backoff,
  rest,
  connectionWait,
  limiterWait,
  frame,
  eventWrite,
  authWait,
  ok,
  lateOk,
  publishFailed,
}

enum NostrRouteOutcome {
  begin,
  observed,
  stale,
  done,
  accepted,
  rejected,
  authRequired,
  rateLimited,
  disconnected,
  timeout,
  refused,
  error,
  stopped,
}

/// Opt-in, in-memory device-lab evidence. Keeps the beginning of a run so
/// a later burst cannot evict pairing. Half the event slots are reserved
/// until the first invite/new-contact marker; separate fixed marker slots
/// retain invite and paired observations even after event saturation.
/// No network identifiers are exported.
/// `relay.value` has bit 0 for locally configured and bit 1 for the default
/// relay pool (a cohort, not proof that another device lists the relay).
/// Snapshot values are NostrRelayState indices; backoff/rest values are
/// microseconds; publishFailed values are NostrRouteStage indices. Instance
/// plus generation distinguishes a recreated connection to the same relay.
/// Overflow counters count slot refusals/evictions, not unique omitted
/// identities. A missing duration sample is omitted, never reported as zero.
class NostrRouteDiagnostics {
  NostrRouteDiagnostics({int Function()? micros})
    : _micros = micros ?? _monotonicClock();

  static const maxEvents = 512;
  static const maxMarkers = 128;
  static const _windowEvents = maxEvents ~/ 2;
  static const maxRelays = 16;
  static const maxPeers = 32;
  static const maxPending = 128;
  final int Function() _micros;
  final _relays = <String, int>{};
  final _peers = <String, int>{};
  final _paired = <int>{};
  final _events = <Map<String, Object>>[];
  final _pairingEvents = <Map<String, Object>>[];
  final _markers = <Map<String, Object>>[];
  bool _pairingStarted = false;
  int _sequence = 0;
  final _counts = List<int>.filled(NostrRouteStage.values.length, 0);
  final _maxWait = List<int>.filled(NostrRouteStage.values.length, 0);
  final _waitCounts = List<int>.filled(NostrRouteStage.values.length, 0);
  final _pending = <(int, int, String), NostrRouteAttempt?>{};
  bool _closed = false;
  int _nextAttempt = 0;
  int _nextInstance = 0;
  int droppedEvents = 0;
  int droppedMarkers = 0;
  int relayOverflow = 0;
  int peerOverflow = 0;
  int pendingOverflow = 0;
  int ambiguousOk = 0;
  int get now => _micros();
  bool get closed => _closed;

  int _slot(Map<String, int> slots, String key, int cap) {
    final known = slots[key];
    if (known != null) return known;
    if (slots.length >= cap) return 0;
    return slots[key] = slots.length + 1;
  }

  int peer(String key) {
    if (_closed) return 0;
    final slot = _slot(_peers, key, _pairingStarted ? maxPeers : maxPeers ~/ 2);
    if (slot == 0) peerOverflow++;
    return slot;
  }

  void pairing(String key, {int? invite}) {
    if (_closed) return;
    if (invite != null) _pairingStarted = true;
    final slot = peer(key);
    if (invite == null && (slot == 0 || !_paired.add(slot))) return;
    record(
      invite == null ? NostrRouteStage.paired : NostrRouteStage.invite,
      peer: slot,
      value: invite,
      outcome: NostrRouteOutcome.done,
    );
  }

  NostrRouteRelay? relay(
    String key, {
    required bool configured,
    required bool defaultPool,
  }) {
    if (_closed) return null;
    final slot = _slot(
      _relays,
      key,
      _pairingStarted ? maxRelays : maxRelays ~/ 2,
    );
    if (slot == 0) {
      relayOverflow++;
      return null;
    }
    record(
      NostrRouteStage.relay,
      relay: slot,
      value: (configured ? 1 : 0) | (defaultPool ? 2 : 0),
    );
    return NostrRouteRelay(this, slot, ++_nextInstance);
  }

  NostrRouteAttempt? send(String key) {
    if (_closed) return null;
    final attempt = NostrRouteAttempt(this, ++_nextAttempt, peer(key));
    record(NostrRouteStage.send, attempt: attempt);
    return attempt;
  }

  void record(
    NostrRouteStage stage, {
    NostrRouteAttempt? attempt,
    int? peer,
    int? relay,
    int? instance,
    int? generation,
    int? socket,
    int? value,
    int? elapsed,
    NostrRouteOutcome? outcome,
  }) {
    if (_closed || (attempt != null && !identical(attempt.trace, this))) return;
    _counts[stage.index]++;
    if (elapsed != null) {
      _waitCounts[stage.index]++;
      if (elapsed > _maxWait[stage.index]) {
        _maxWait[stage.index] = elapsed;
      }
    }
    final marker =
        stage == NostrRouteStage.run ||
        stage == NostrRouteStage.invite ||
        stage == NostrRouteStage.paired;
    final target = marker
        ? _markers
        : _pairingStarted
        ? _pairingEvents
        : _events;
    final sequence = ++_sequence;
    if (target.length == (marker ? maxMarkers : _windowEvents)) {
      if (marker) {
        droppedMarkers++;
      } else {
        droppedEvents++;
      }
      return;
    }
    target.add({
      'seq': sequence,
      'us': now,
      'stage': stage.name,
      if (attempt != null) 'attempt': attempt.id,
      if (attempt != null || peer != null) 'peer': attempt?.peer ?? peer!,
      'relay': ?relay,
      'instance': ?instance,
      'socket': ?socket,
      'generation': ?generation,
      'value': ?value,
      'waitUs': ?elapsed,
      if (outcome != null) 'outcome': outcome.name,
    });
  }

  void expectOk(
    int instance,
    int generation,
    String eventId,
    NostrRouteAttempt attempt,
  ) {
    if (_closed) return;
    final key = (instance, generation, eventId);
    if (!_pending.containsKey(key) && _pending.length == maxPending) {
      _pending.remove(_pending.keys.first);
      pendingOverflow++;
    }
    if (_pending.containsKey(key) && _pending[key]?.id != attempt.id) {
      _pending[key] = null;
      ambiguousOk++;
    } else {
      _pending[key] = attempt;
    }
  }

  void ok(
    int relay,
    int instance,
    String eventId,
    int generation,
    NostrRouteOutcome outcome, {
    required bool late,
  }) {
    if (_closed) return;
    final attempt = _pending[(instance, generation, eventId)];
    if (attempt == null) return;
    record(
      late ? NostrRouteStage.lateOk : NostrRouteStage.ok,
      attempt: attempt,
      relay: relay,
      instance: instance,
      generation: generation,
      outcome: outcome,
    );
  }

  void close() {
    _closed = true;
    _pending.clear();
    _paired.clear();
    _peers.clear();
    _relays.clear();
  }

  Map<String, Object> toJson() => {
    'schema': 1,
    'relaySlots': _relays.length,
    'peerSlots': _peers.length,
    'okSlots': _pending.length,
    'events': [..._events, ..._pairingEvents]
      ..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int)),
    'markers': List<Map<String, Object>>.of(_markers),
    'droppedMarkers': droppedMarkers,
    'droppedEvents': droppedEvents,
    'relayOverflow': relayOverflow,
    'peerOverflow': peerOverflow,
    'pendingOverflow': pendingOverflow,
    'ambiguousOk': ambiguousOk,
    'totals': {
      for (final stage in NostrRouteStage.values)
        if (_counts[stage.index] > 0)
          stage.name: {
            'count': _counts[stage.index],
            if (_waitCounts[stage.index] > 0)
              'waitSamples': _waitCounts[stage.index],
            if (_waitCounts[stage.index] > 0)
              'maxWaitUs': _maxWait[stage.index],
          },
    },
  };
}

int Function() _monotonicClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsedMicroseconds;
}

class NostrRouteAttempt {
  NostrRouteAttempt(this.trace, this.id, this.peer);
  final NostrRouteDiagnostics trace;
  final int id;
  final int peer;
}

class NostrRouteRelay {
  NostrRouteRelay(this.trace, this.ordinal, this.instance);
  final NostrRouteDiagnostics trace;
  final int ordinal;
  final int instance;
  void record(
    NostrRouteStage stage, {
    NostrRouteAttempt? attempt,
    int? generation,
    int? socket,
    int? value,
    int? elapsed,
    NostrRouteOutcome? outcome,
  }) => trace.record(
    stage,
    attempt: attempt,
    relay: ordinal,
    instance: instance,
    generation: generation,
    socket: socket,
    value: value,
    elapsed: elapsed,
    outcome: outcome,
  );
}

NostrRouteOutcome nostrRouteFailure(Object error) => switch (error) {
  TimeoutException() => NostrRouteOutcome.timeout,
  _ => NostrRouteOutcome.error,
};
