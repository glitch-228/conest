import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'email/delta_avatar.dart';

/// Controller-owned, lazily expired display cache. Requesting from build only
/// looks up/queues work; at most two workers sanitize restored images.
class DeltaAvatarCache {
  DeltaAvatarCache({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  final _entries = LinkedHashMap<Object, _AvatarEntry>.identity();
  final _pending = Queue<_AvatarEntry>();
  final _empty = ValueNotifier<Uint8List?>(null);
  int _workers = 0, _epoch = 0, _bytes = 0;
  bool _scheduled = false;
  static const maxEntries = 128;
  static const maxBytes = 32 * 1024 * 1024;
  static const lifetime = Duration(minutes: 5);

  ValueListenable<Uint8List?> request(Object? source) {
    if (source == null) return _empty;
    final now = _now();
    for (final old in _entries.values.toList()) {
      if (now.difference(old.used) >= lifetime) _remove(old);
    }
    final old = _entries.remove(source);
    if (old != null) {
      old.used = now; _entries[source] = old; return old.value;
    }
    while (_entries.length >= maxEntries) { _remove(_entries.values.first); }
    final entry = _AvatarEntry(source, now);
    _entries[source] = entry;
    _pending.removeWhere((e) => !identical(_entries[e.source], e));
    _pending.add(entry);
    _schedule();
    return entry.value;
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() { _scheduled = false; _pump(); });
  }

  void _pump() {
    while (_workers < 2 && _pending.isNotEmpty) {
      final entry = _pending.removeFirst();
      if (!identical(_entries[entry.source], entry)) continue;
      _workers++;
      unawaited(_prepare(entry, _epoch));
    }
  }

  Future<void> _prepare(_AvatarEntry entry, int epoch) async {
    try {
      final source = entry.source;
      final Uint8List? bytes;
      if (source is DeltaStoredAvatar) {
        await source.prepare(); bytes = source.bytes;
      } else { bytes = source as Uint8List?; }
      if (epoch != _epoch || !identical(_entries[source], entry)) return;
      while (bytes != null && _bytes + bytes.length > maxBytes && _entries.length > 1) {
        final victim = _entries.values.firstWhere((e) => !identical(e, entry));
        _remove(victim);
      }
      _bytes += bytes?.length ?? 0;
      entry.cost = bytes?.length ?? 0;
      entry.value.value = bytes;
    } catch (_) { /* Invalid avatars remain a neutral icon. */ }
    finally { _workers--; _pump(); }
  }

  void _remove(_AvatarEntry entry) {
    _entries.remove(entry.source); _bytes -= entry.cost;
    // Never notify a mounted widget synchronously while another row builds.
    scheduleMicrotask(() { entry.value.value = null; });
    if (entry.source case final DeltaStoredAvatar stored) stored.releasePrepared();
  }

  void clear() {
    _epoch++;
    for (final entry in _entries.values.toList()) { _remove(entry); }
    _pending.clear();
  }

  @visibleForTesting
  int get length => _entries.length;
  @visibleForTesting
  int get activeWorkers => _workers;
}

class _AvatarEntry {
  _AvatarEntry(this.source, this.used);
  final Object source;
  DateTime used;
  int cost = 0;
  final value = ValueNotifier<Uint8List?>(null);
}
