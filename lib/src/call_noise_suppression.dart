import 'dart:async';

/// A second preference can overtake a slow device write. Confirm the last
/// choice once after both settle. Edits during confirmation share a wait
/// and only the newest one may write when the device is free again.
class CallNoiseSuppression {
  CallNoiseSuppression(this.enabled);

  bool enabled;
  int _revision = 0;
  int _writes = 0;
  Completer<void>? _draining;

  Future<void> set(
    bool value, {
    required bool Function() current,
    required Future<void> Function(bool) write,
  }) async {
    final revision = ++_revision;
    final previous = enabled;
    enabled = value;
    if (!current()) return;
    if (_writes >= 2 || _draining != null) {
      await (_draining ??= Completer<void>()).future;
      if (_revision != revision || !current()) return;
    }

    _writes++;
    var applied = false;
    try {
      await write(value);
      applied = true;
    } catch (_) {
      if (_revision == revision) enabled = previous;
      rethrow;
    } finally {
      if (--_writes == 0) {
        try {
          if (applied && value != enabled && _draining == null && current()) {
            _draining = Completer<void>();
            await write(enabled);
          }
        } finally {
          _draining?.complete();
          _draining = null;
        }
      }
    }
  }
}
