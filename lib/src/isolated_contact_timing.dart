import 'package:flutter/foundation.dart' show kReleaseMode;

enum ContactOperation {
  incomingRequest,
  incomingUpdate,
  requestDelivery,
  answerDelivery,
  profileDelivery,
}

enum ContactStage {
  other,
  carrierInvite,
  decrypt,
  verifyInvite,
  accountDevices,
  repeatedRequest,
  ratchetCapabilities,
  persistence,
  groupRefresh,
  delivery,
}

/// Run-local diagnostic. The stage totals within a row partition elapsed
/// time, including awaits. Outgoing delivery attempts can overlap a handler
/// and are never added to its total. No peer keys or payloads are accepted.
final class IsolatedContactTimings {
  IsolatedContactTimings._(this._micros);

  static IsolatedContactTimings? start(int Function() micros) =>
      const bool.fromEnvironment('CONEST_ISOLATED_LAB') && !kReleaseMode
      ? IsolatedContactTimings._(micros)
      : null;

  static const maxActive = 16;
  static const maxPerDirection = 128;
  final int Function() _micros;
  final _incoming = <Map<String, Object>>[];
  final _outgoing = <Map<String, Object>>[];
  int _active = 0;
  int _dropped = 0;
  bool _closed = false;

  ContactObservation? begin(ContactOperation operation) {
    if (_closed) return null;
    final incoming =
        operation == ContactOperation.incomingRequest ||
        operation == ContactOperation.incomingUpdate;
    final rows = incoming ? _incoming : _outgoing;
    if (_active >= maxActive || rows.length >= maxPerDirection) {
      _dropped++;
      return null;
    }
    _active++;
    final row = <String, Object>{'operation': operation.name};
    rows.add(row);
    return ContactObservation._(
      this,
      row,
      incoming ? ContactStage.other : ContactStage.delivery,
      _micros(),
    );
  }

  void close() {
    _closed = true;
    _active = 0;
    _incoming.clear();
    _outgoing.clear();
  }

  Map<String, Object> toJson() => {
    'schema': 1,
    'clock': 'elapsedUs',
    'maxActive': maxActive,
    'maxPerDirection': maxPerDirection,
    'active': _active,
    'dropped': _dropped,
    'handlers': [for (final row in _incoming) Map.of(row)],
    'deliveryAttempts': [for (final row in _outgoing) Map.of(row)],
  };
}

final class ContactObservation {
  ContactObservation._(this._owner, this._row, this._stage, this._start)
    : _last = _start;

  final IsolatedContactTimings _owner;
  final Map<String, Object> _row;
  final Map<String, int> _durations = {};
  final int _start;
  ContactStage _stage;
  int _last;
  bool _finished = false;

  void enter(ContactStage stage) {
    if (_finished || _owner._closed) return;
    final now = _owner._micros();
    final key = _stage.name;
    _durations[key] = (_durations[key] ?? 0) + (now - _last);
    _last = now;
    _stage = stage;
  }

  void finish() {
    if (_finished || _owner._closed) return;
    enter(ContactStage.other);
    _finished = true;
    _owner._active--;
    _row['totalUs'] = _last - _start;
    _row['stagesUs'] = Map<String, int>.unmodifiable(_durations);
  }
}
