import 'dart:async';

import 'package:flutter/foundation.dart';

enum BulkSelectionState { ready, waiting, unavailable, paused }

typedef BulkSelectionCounts = ({int ready, int waiting, int unavailable, int paused});

/// Rechecks only the selected keys, in bounded batches, after source events.
class BulkSelectionMonitor<K> extends ChangeNotifier {
  BulkSelectionMonitor({
    required this.source,
    required Iterable<K> keys,
    required this.classify,
    this.batchSize = 64,
  }) : assert(batchSize > 0),
       keys = List.unmodifiable(keys) {
    source.addListener(_schedule);
    _schedule();
  }

  final Listenable source;
  final List<K> keys;
  final BulkSelectionState Function(K) classify;
  final int batchSize;
  BulkSelectionCounts? counts;
  Timer? _timer;
  bool _dirty = false;
  bool _disposed = false;
  int _index = 0;
  int _ready = 0;
  int _waiting = 0;
  int _unavailable = 0;
  int _paused = 0;

  void _schedule() {
    if (_disposed) return;
    _dirty = true;
    _timer ??= Timer(const Duration(milliseconds: 100), _run);
  }

  void _run() {
    _timer = null;
    if (_disposed) return;
    if (_index == 0) {
      _dirty = false;
      _ready = _waiting = _unavailable = _paused = 0;
    }
    final end = (_index + batchSize).clamp(0, keys.length);
    while (_index < end) {
      switch (classify(keys[_index++])) {
        case BulkSelectionState.ready:
          _ready++;
        case BulkSelectionState.waiting:
          _waiting++;
        case BulkSelectionState.unavailable:
          _unavailable++;
        case BulkSelectionState.paused:
          _paused++;
      }
    }
    if (_index < keys.length) {
      _timer = Timer(const Duration(milliseconds: 1), _run);
      return;
    }
    _index = 0;
    final next = (ready: _ready, waiting: _waiting, unavailable: _unavailable, paused: _paused);
    if (counts != next) {
      counts = next;
      notifyListeners();
    }
    if (_dirty) _schedule();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    source.removeListener(_schedule);
    super.dispose();
  }
}
