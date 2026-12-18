import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Debug files runs only. Compare elapsed times within one device. The
/// fingerprint joins a random, single-use request across the two reports.
class DebugGroupHistoryTrace {
  static const capacity = 512;
  final _clock = Stopwatch()..start();
  final _events = <Map<String, Object>>[];
  int _dropped = 0;

  void stop() => _clock.stop();

  void record(HistoryStage stage, Object? operation, Object? id) {
    if (!_clock.isRunning) return;
    if (_events.length >= capacity) {
      _dropped++;
      return;
    }
    final micros = _clock.elapsedMicroseconds;
    _events.add({
      'us': micros,
      'stage': stage.name,
      'operation': switch (operation) {
        'memberships' || 'inventory' || 'events' => operation as String,
        _ => 'other',
      },
      if (id is String && id.length == 24)
        'rpc': sha256.convert(utf8.encode(id)).toString().substring(0, 16),
    });
  }

  Map<String, Object> toJson() => {
    'schema': 1,
    'dropped': _dropped,
    'events': List.of(_events),
  };
}

enum HistoryStage {
  requestStarted,
  requestHandled,
  requestSent,
  requestSendFailed,
  responseBusy,
  responseQueued,
  responseSent,
  responseSendFailed,
  responseMatched,
  responseInvalid,
  responseError,
  responseUnmatched,
  responseRejected,
  timedOut,
}
