import 'models.dart';

/// The contacts exercise removes and re-adds every pair. A marker sent
/// earlier can disappear when the initiator deletes its old conversation.
final class IsolatedContactMarkers {
  IsolatedContactMarkers._(IdentityRecord me, List<ContactRecord> peers)
    : _owner = _profile(me),
      _original = {for (final peer in peers) peer.deviceId: peer};

  static IsolatedContactMarkers? start(
    IdentityRecord? me,
    List<ContactRecord> peers,
    Set<String> approvedKeys,
  ) {
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) return null;
    if (me == null ||
        peers.length != 2 ||
        approvedKeys.length != 2 ||
        peers.first.deviceId == peers.last.deviceId ||
        peers.first.signingPublicKeyBase64 ==
            peers.last.signingPublicKeyBase64 ||
        peers.any(
          (c) =>
              !_verified(c) ||
              c.deviceId == me.deviceId ||
              !approvedKeys.contains(c.signingPublicKeyBase64),
        )) {
      throw StateError('Expected the original isolated contacts.');
    }
    return IsolatedContactMarkers._(me, peers);
  }

  static (String, String, String, String, String?, String?) _profile(
    IdentityRecord me,
  ) => (
    me.deviceId,
    me.accountId,
    me.displayName,
    me.publicKeyBase64,
    me.signingPublicKeyBase64,
    me.irohEndpointId,
  );

  final (String, String, String, String, String?, String?) _owner;
  final Map<String, ContactRecord> _original;
  final _attempted = <String>{};

  static bool _verified(ContactRecord peer) =>
      !peer.isHiddenDevice &&
      peer.canSendOutbound &&
      peer.transportIdentityVerifiedAt != null &&
      peer.pairingRequestId?.isNotEmpty == true;

  bool owns(IdentityRecord? me) => me != null && _owner == _profile(me);

  bool renewed(ContactRecord peer) {
    final old = _original[peer.deviceId];
    return old != null &&
        _verified(peer) &&
        old.alias == peer.alias &&
        old.displayName == peer.displayName &&
        old.accountId == peer.accountId &&
        old.publicKeyBase64 == peer.publicKeyBase64 &&
        old.signingPublicKeyBase64 == peer.signingPublicKeyBase64 &&
        old.irohEndpointId == peer.irohEndpointId &&
        old.pairingRequestId != peer.pairingRequestId;
  }

  bool restored(IdentityRecord? me, List<ContactRecord> peers) =>
      owns(me) &&
      peers.length == 2 &&
      peers.first.deviceId != peers.last.deviceId &&
      peers.every(renewed);

  /// Claim before awaiting the send. The normal delivery queue owns retries.
  /// Never reuse a snapshot of a recipient across an asynchronous send.
  ContactRecord? take(
    IdentityRecord? me,
    List<ContactRecord> peers, {
    required Duration remaining,
  }) {
    if (remaining <= Duration.zero ||
        !owns(me) ||
        peers.length > 2 ||
        (peers.length == 2 && peers.first.deviceId == peers.last.deviceId) ||
        peers.any((c) => !_original.containsKey(c.deviceId))) {
      return null;
    }
    for (final peer in peers) {
      if (renewed(peer) && _attempted.add(peer.deviceId)) return peer;
    }
    return null;
  }

  bool get pending => _attempted.length != _original.length;

  List<Map<String, Object?>> get missingSteps => [
    for (final peer in _original.values)
      if (!_attempted.contains(peer.deviceId))
        {'step': 'done ${peer.alias}', 'ok': false, 'status': 'not-completed'},
  ];
}
