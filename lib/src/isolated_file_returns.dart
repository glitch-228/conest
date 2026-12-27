import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show kReleaseMode;

import 'isolated_group_pulls.dart';

/// Observes the return control, independently of verified bytes and receipt
/// state. A batched ACK can be attached to several completed files. The wire
/// ID is a random per-control nonce. Only its digest leaves this collector.
final class IsolatedFileReturns {
  IsolatedFileReturns._(this.groupPulls);

  final IsolatedGroupPulls? groupPulls;

  static IsolatedFileReturns? start({int Function()? micros}) =>
      const bool.fromEnvironment('CONEST_ISOLATED_LAB') && !kReleaseMode
      ? IsolatedFileReturns._(
          micros == null ? null : IsolatedGroupPulls.start(micros),
        )
      : null;

  static const maxFiles = 12; // Two peers, three sizes, direct and group.
  static const maxOutgoing = 48;
  static const maxIncoming = 128; // Includes text ACKs that may carry a file.
  final _files = <(bool, String), List<_Control>>{};
  final _outgoing = <String, _Control>{};
  final _incoming = <String, _Control>{};
  bool _truncated = false;

  void completed(String id, {required bool group}) {
    if (_files.length == maxFiles && !_files.containsKey((group, id))) {
      _truncated = true;
      return;
    }
    _files.putIfAbsent((group, id), () => []);
  }

  void link(String nonce, String id, {required bool group}) {
    final files = _files[(group, id)];
    if (files == null) return;
    if (_outgoing.length == maxOutgoing && !_outgoing.containsKey(nonce)) {
      _truncated = true;
      return;
    }
    final row = _outgoing.putIfAbsent(nonce, () => _Control(nonce));
    if (!files.contains(row)) files.add(row);
  }

  void handingOff(String nonce) => _outgoing[nonce]?.note('attempts');
  void accepted(String nonce) => _outgoing[nonce]?.note('accepted');

  /// Includes duplicates, even if dispatch is already in progress. This is
  /// evidence of arrival only. Authentication and application come later.
  void received(String nonce) {
    if (_incoming.length == maxIncoming && !_incoming.containsKey(nonce)) {
      _truncated = true;
      return;
    }
    _incoming.putIfAbsent(nonce, () => _Control(nonce)).note('received');
  }

  void dispatch(String nonce) => _incoming[nonce]?.note('dispatch');
  void opened(String nonce) => _incoming[nonce]?.note('opened');

  List<Map<String, Object>>? forFile(String id, {required bool group}) =>
      _files[(group, id)]?.map((row) => row.export()).toList();

  Map<String, Object> report() => {
    'truncated':
        _truncated ||
        _incoming.values.any((row) => row.saturated) ||
        _outgoing.values.any((row) => row.saturated),
    'incoming': [for (final row in _incoming.values) row.export()],
  };
}

final class _Control {
  _Control(this.nonce);
  final String nonce;
  final _counts = <String, int>{};
  bool saturated = false;

  void note(String stage) {
    final n = _counts[stage] ?? 0;
    if (n < 255) {
      _counts[stage] = n + 1;
    } else {
      saturated = true;
    }
  }

  Map<String, Object> export() => {
    'tag': sha256.convert(utf8.encode(nonce)).toString().substring(0, 24),
    ..._counts,
  };
}
