import 'storage_capacity.dart';

/// Process-local grants for one isolated LAN phase. No profile setting changes.
final class IsolatedLabFiles {
  IsolatedLabFiles._(this._peers, this._sizes, this._currentPeers);

  final Map<String, String> _peers;
  final Set<int> _sizes;
  final Map<String, String> Function() _currentPeers;
  final _received = <(String, int), String>{};
  final _sent = <(String, int)>{};
  final _groups = <(String, int), String>{};
  final _staged = <(String, int)>{};
  bool _expired = false;
  int _checks = 0;
  int _unavailableChecks = 0;
  int _insufficientChecks = 0;
  int _inactiveChecks = 0;
  static const _mib = 1024 * 1024;
  static const floorBytes = 2048 * _mib;

  static IsolatedLabFiles? afterPairing(
    String phase,
    Map<String, String> approvedKeys, {
    required Map<String, String> Function() currentPeers,
  }) {
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) return null;
    if (approvedKeys.length != 2 ||
        approvedKeys.keys.contains('') ||
        approvedKeys.values.contains('') ||
        approvedKeys.values.toSet().length != 2) {
      return null;
    }
    final sizes = switch (phase) {
      'files' => const {64 * 1024, _mib, 8 * _mib},
      'burst' => const {_mib, 10 * _mib, 50 * _mib},
      'interactions' => const <int>{}, // Outgoing cancellation only.
      _ => null,
    };
    if (sizes == null) return null;
    final grant = IsolatedLabFiles._(
      Map.unmodifiable(approvedKeys),
      sizes,
      currentPeers,
    );
    return grant.active ? grant : null;
  }

  void expire() => _expired = true;

  bool get active {
    if (_expired) return false;
    final now = _currentPeers();
    if (now.length != 2 || _peers.entries.any((e) => now[e.key] != e.value)) {
      expire();
    }
    return !_expired;
  }

  // Charge the whole phase at every admission. Per size there are two
  // outbound spools, two inbound files, a staging file, and three group
  // files each kept as pieces and assembled bytes. Cancellation needs a
  // source and a spool per peer. Include room for metadata and rounding.
  int get budgetBytes =>
      32 * _mib +
      (_sizes.isEmpty
          ? 4 * 128 * _mib
          : 11 * _sizes.fold<int>(0, (sum, n) => sum + n));

  bool hasRoom(StorageCapacity? capacity) {
    _checks++;
    if (!active) {
      _inactiveChecks++;
      return false;
    }
    if (capacity == null ||
        capacity.totalBytes <= 0 ||
        capacity.freeBytes < 0) {
      _unavailableChecks++;
      return false;
    }
    if (capacity.freeBytes < floorBytes + budgetBytes) {
      _insufficientChecks++;
      return false;
    }
    return true;
  }

  Map<String, int>? get report => _checks == 0
      ? null
      : {
          'minimumFreeBytes': floorBytes,
          'phaseBudgetBytes': budgetBytes,
          'checks': _checks,
          'unavailableChecks': _unavailableChecks,
          'insufficientChecks': _insufficientChecks,
          'inactiveChecks': _inactiveChecks,
        };

  bool _matches(String name, int bytes) =>
      _sizes.contains(bytes) && name == 'lab-$bytes.bin';

  bool _cancel(String name, int bytes) =>
      _sizes.isEmpty && name == 'lab-cancel.bin' && bytes == 128 * _mib;

  bool stage(String name, int bytes, {String? cancelPeer}) =>
      active &&
      (cancelPeer == null
          ? _matches(name, bytes)
          : _peers.containsKey(cancelPeer) && _cancel(name, bytes)) &&
      _staged.add((cancelPeer ?? '', bytes));

  bool take({
    required String deviceId,
    required String? signingKey,
    required String fileName,
    required String mimeType,
    required int bytes,
    String? attachmentId,
    bool outbound = false,
  }) {
    if (!active ||
        signingKey == null ||
        _peers[deviceId] != signingKey ||
        !(_matches(fileName, bytes) ||
            (outbound && _cancel(fileName, bytes))) ||
        mimeType != 'application/octet-stream') {
      return false;
    }
    final slot = (deviceId, bytes);
    if (outbound) return _sent.add(slot);
    if (attachmentId == null ||
        attachmentId.isEmpty ||
        _received.containsKey(slot) ||
        _received.containsValue(attachmentId)) {
      return false;
    }
    _received[slot] = attachmentId;
    return true;
  }

  bool group({
    required String author,
    required String? signingKey,
    required String eventId,
    required String title,
    required Set<String> otherMembers,
    required String fileName,
    required String mimeType,
    required int bytes,
  }) {
    if (!active ||
        title != 'lab-all' ||
        eventId.isEmpty ||
        signingKey == null ||
        _peers[author] != signingKey ||
        otherMembers.length != 2 ||
        !otherMembers.containsAll(_peers.keys) ||
        !_matches(fileName, bytes) ||
        mimeType != 'application/octet-stream') {
      return false;
    }
    final slot = (author, bytes);
    final existing = _groups[slot];
    if (existing != null) return existing == eventId;
    if (_groups.containsValue(eventId)) return false;
    _groups[slot] = eventId;
    return true;
  }

  /// Admission pins the expected IDs, not completion. Check the same local
  /// state used by the final report, including files still being assembled.
  /// Two peers and three sizes bound each map to six entries.
  bool inboundComplete({
    required bool Function(String attachmentId) directAvailable,
    required bool Function(String eventId) groupAvailable,
  }) {
    final expected = _peers.length * _sizes.length;
    return active &&
        _received.length == expected &&
        _groups.length == expected &&
        _received.values.every(directAvailable) &&
        _groups.values.every(groupAvailable);
  }
}
