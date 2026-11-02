import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// An admission ledger, not an eviction policy. Consumed Delta files have no
/// durable server copy: quota pressure must never remove them.
class DeltaAttachmentCache {
  DeltaAttachmentCache(
    this.directory, {
    this.maxBytes = 256 * 1024 * 1024,
    this.maxFiles = 4096,
    required this.onEvicted,
  });
  final Directory directory;
  final int maxBytes;
  final int maxFiles;
  final void Function(String name) onEvicted;
  final _entries = <String, ({int size, DateTime modified})>{};
  final _pending = <String, DeltaCacheReservation>{};
  Future<void> _tail = Future.value();
  var _bytes = 0;
  var _reserved = 0;
  int? _legacyBytes, _legacyFiles;
  int get sizeBytes => _bytes;
  int get reservedBytes => _reserved;
  int get admissionBytes => _legacyBytes ?? maxBytes;
  Future<void> whenIdle() => _tail;

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> load(Iterable<String> names) => _serial(() async {
    final selected = names.toSet();
    if (!await directory.exists()) return;
    final rows = <(String, FileStat)>[];
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final name = file.uri.pathSegments.last;
      if (!name.startsWith('delta-') && !selected.contains(name)) continue;
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file) rows.add((name, stat));
    }
    rows.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    _entries.clear();
    _bytes = 0;
    for (final (name, stat) in rows) {
      _entries[name] = (size: stat.size, modified: stat.modified);
      _bytes += stat.size;
    }
    _legacyBytes = _bytes > maxBytes ? _bytes : maxBytes;
    _legacyFiles = _entries.length > maxFiles ? _entries.length : maxFiles;
  });

  Future<void> touch(String name, DateTime now) => _serial(() async {
    final entry = _entries.remove(name);
    if (entry == null) return;
    _entries[name] = (size: entry.size, modified: now);
    try {
      await File('${directory.path}/$name').setLastModified(now);
    } on FileSystemException {
      // A concurrent explicit deletion is reflected by forget().
    }
  });

  Future<DeltaCacheReservation> reserve(
    String name, int size, Set<String> protected,
  ) => _serial(() async {
    if (name.isEmpty) return DeltaCacheReservation._(this, name, 0);
    if (size < 0 || size > admissionBytes || _pending.containsKey(name)) {
      throw const DeltaCacheFullException();
    }
    final old = _entries[name];
    final cost = size > (old?.size ?? 0) ? size - (old?.size ?? 0) : 0;
    final count = _entries.length + _pending.keys.where((k) => !_entries.containsKey(k)).length + (old == null ? 1 : 0);
    if (_bytes + _reserved + cost > admissionBytes || count > (_legacyFiles ?? maxFiles)) {
      throw const DeltaCacheFullException();
    }
    final token = DeltaCacheReservation._(this, name, cost);
    _pending[name] = token;
    _reserved += cost;
    return token;
  });

  Future<void> _release(DeltaCacheReservation token) => _serial(() async {
    if (identical(_pending[token.name], token)) {
      _pending.remove(token.name);
      _reserved -= token.bytes;
    }
  });

  void _record(String name, int size, DateTime now) {
    final token = _pending.remove(name);
    if (token != null) _reserved -= token.bytes;
    final previous = _entries[name];
    if (size < 0 || (token == null && previous == null) ||
        _bytes - (previous?.size ?? 0) + size + _reserved > admissionBytes) {
      throw const DeltaCacheFullException();
    }
    _entries.remove(name);
    _entries[name] = (size: size, modified: now);
    _bytes += size - (previous?.size ?? 0);
  }

  Future<void> record(String name, int size, DateTime now) => _serial(() async {
    _record(name, size, now);
    try {
      await File('${directory.path}/$name').setLastModified(now);
    } on FileSystemException {
      // The caller handles an explicit removal or write failure.
    }
  });

  /// The filesystem write and ledger publication share the deletion lock.
  Future<void> publish(DeltaCacheReservation token, int size, DateTime now,
      Future<void> Function() write) => _serial(() async {
    if (!identical(_pending[token.name], token)) {
      throw const FileSystemException('Delta cache reservation was cancelled.');
    }
    try {
      await write();
      _record(token.name, size, now);
    } finally {
      if (identical(_pending[token.name], token)) {
        _pending.remove(token.name);
        _reserved -= token.bytes;
      }
    }
  });

  Future<void> delete(String name, Future<void> Function() remove) => _serial(() async {
    await remove();
    _forget(name);
  });

  /// Called after an explicit deletion, including other IDs of this content.
  void _forget(String name) {
    final old = _entries.remove(name);
    if (old != null) _bytes -= old.size;
    final token = _pending.remove(name);
    if (token != null) _reserved -= token.bytes;
    onEvicted(name);
  }
  Future<void> forget(String name) => _serial(() async { _forget(name); });
}

class DeltaCacheReservation {
  DeltaCacheReservation._(this._cache, this.name, this.bytes);
  final DeltaAttachmentCache _cache;
  final String name;
  final int bytes;
  Future<void> release() => _cache._release(this);
}

class DeltaCacheFullException extends FileSystemException {
  const DeltaCacheFullException() : super('Delta storage is full. Free space to download this file.');
}

Future<String> deltaFileHash(Uint8List bytes) =>
    Isolate.run(() => base64Encode(crypto.sha256.convert(bytes).bytes));
