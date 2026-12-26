import 'dart:async';

import 'temporary_vault_key.dart';

enum TemporarySessionState { active, draining, disposed }

/// Local lifetime prerequisite. The owner must call [expireIfDue] when its
/// clock advances and before admitting work; this class schedules no wakeup.
/// It exclusively owns the key; every key user must run through [run]. The
/// injected clock must be synchronous and non-reentrant. It does not own paths
/// or cancel effects already handed to a dependency. A stuck operation keeps
/// the session draining and the key retained.
final class TemporarySessionLifecycle {
  TemporarySessionLifecycle({
    required TemporaryVaultKey key,
    required Duration expiresAt,
    required Duration Function() now,
  }) : _key = key,
       _expiresAt = expiresAt,
       _now = now,
       _lastTick = now() {
    if (expiresAt <= _lastTick) {
      throw ArgumentError('Expiry must be in the future');
    }
  }

  final TemporaryVaultKey _key;
  final Duration _expiresAt;
  final Duration Function() _now;
  Duration _lastTick;
  static const int maxActive = 64;
  TemporarySessionState _state = TemporarySessionState.active;
  int _active = 0;
  Completer<void>? _drained;
  Future<void>? _closing;

  TemporarySessionState get state => _state;

  void expireIfDue() {
    if (_state != TemporarySessionState.active) return;
    final Duration tick;
    try {
      tick = _now();
    } on Object {
      unawaited(close());
      return;
    }
    if (tick < _lastTick || tick >= _expiresAt) {
      unawaited(close());
    } else {
      _lastTick = tick;
    }
  }

  /// Admission happens synchronously before invoking the caller. Work must
  /// finish all key-dependent effects before its returned future completes.
  /// Work must not await [close], which waits for that work to finish.
  Future<T> run<T>(Future<T> Function() work) {
    expireIfDue();
    if (_state != TemporarySessionState.active || _active >= maxActive) {
      return Future.error(StateError('Temporary session is closed'));
    }
    _active++;
    return Future<T>.sync(work)
        .then((value) {
          expireIfDue();
          if (_state != TemporarySessionState.active) {
            throw StateError('Temporary session is closed');
          }
          return value;
        })
        .whenComplete(() {
          _active--;
          if (_active == 0) _drained?.complete();
        });
  }

  /// Retires admission synchronously, then drains before clearing the key.
  Future<void> close() {
    if (_closing case final closing?) return closing;
    _state = TemporarySessionState.draining;
    return _closing = _finish();
  }

  Future<void> _finish() async {
    if (_active != 0) {
      _drained = Completer<void>();
      await _drained!.future;
    }
    await _key.clear();
    _state = TemporarySessionState.disposed;
  }
}
