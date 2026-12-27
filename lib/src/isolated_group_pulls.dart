import 'dart:async';
import 'dart:math';

const isolatedGroupPullsEnabled =
    bool.fromEnvironment('CONEST_ISOLATED_LAB') &&
    !bool.fromEnvironment('dart.vm.product');

/// One row per scheduled pull with a direct change notice. Several notices
/// can share a pull. They do not identify individual events or files.
final class IsolatedGroupPulls {
  IsolatedGroupPulls._(this._now);

  static IsolatedGroupPulls? start(int Function() micros) =>
      isolatedGroupPullsEnabled ? IsolatedGroupPulls._(micros) : null;

  static const maxRows = 64;
  static const maxPending = 32;
  final int Function() _now;
  final _pending = Map<Timer, IsolatedGroupPull>.identity();
  final _rows = <IsolatedGroupPull>[];
  int _dropped = 0;

  void _drop() => _dropped = min(_dropped + 1, 65535);

  // Track text and membership timers too. The next notice can join one
  // that's already running. A slot alone never generates a report row.
  void scheduled(Timer timer, Duration delay, {required bool cooldown}) {
    if (_pending.length >= maxPending || _rows.length >= maxRows) return;
    _pending[timer] = IsolatedGroupPull._(
      _now,
      cooldown ? _now() + delay.inMicroseconds : null,
    );
  }

  void notice(Timer timer) {
    final row = _pending[timer];
    if (row == null || row._notices >= 255) {
      _drop();
      return;
    }
    if (row._notices == 0) {
      if (_rows.length >= maxRows) {
        _drop();
        return;
      }
      _rows.add(row);
    }
    row._notices++;
    row._last = _now();
    row._first ??= row._last;
  }

  void waitingForActive(Timer timer) {
    _pending[timer]?._active = _now();
  }

  void cancel(Timer timer) {
    _pending.remove(timer)?._values['canceled'] = 1;
  }

  IsolatedGroupPull? begin(Timer timer) {
    final row = _pending.remove(timer);
    if (row == null || row._notices == 0) return null;
    final start = row._start = _now();
    final first = row._first!;
    // A notice can join after the timer fired. Charge only the part of
    // each wait after that notice, leaving late timer dispatch separate.
    final active = max(first, row._active ?? start);
    row._values.addAll({
      'noticeToPullUs': start - first,
      'lastNoticeToPullUs': start - row._last,
      'cooldownUs': (row._due ?? first).clamp(first, active) - first,
      'activePullUs': start - active,
    });
    return row;
  }

  Map<String, Object> report() => {
    'droppedNotices': _dropped,
    'pulls': [
      for (final row in _rows) {'notices': row._notices, ...row._values},
    ],
  };
}

/// Only the creator of a pull records imports. Callers joining an existing
/// future must never report its earlier work as their own.
final class IsolatedGroupPull {
  IsolatedGroupPull._(this._now, this._due);
  final int Function() _now;
  final int? _due;
  final _values = <String, int>{};
  int? _active;
  int? _first;
  int _notices = 0;
  late int _last;
  late int _start;

  void attachmentImported() {
    _values['attachments'] = (_values['attachments'] ?? 0) + 1;
    _values['firstAttachmentUs'] ??= _now() - _start;
  }

  // These are cumulative from pull start. The page pass can include
  // unrelated messages and does not prove that a file appeared or arrived.
  void imported(int events) {
    _values['throughImportUs'] = _now() - _start;
    _values['imported'] = events;
  }

  void projected() {
    _values['throughPageUs'] = _now() - _start;
  }

  void failed() => _values['failed'] = 1;
}
