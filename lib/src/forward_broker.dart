part of 'messenger_controller.dart';

/// The stored v1 queue has two directions. A request carries its sender's
/// sealed envelope. A reply is carried *to* the consenting contact, never
/// to addresses supplied by the reporting Iroh endpoint.
bool _forwardReply(PendingForward entry) =>
    entry.fromDeviceId != entry.envelope.senderDeviceId &&
    entry.fromDeviceId.startsWith('iroh:') &&
    entry.hints.isEmpty;

class _ForwardBroker {
  final active = Set<PendingForward>.identity();
  bool draining = false;

  bool get full => active.length >= MessengerController._maxPendingForwards;
}

extension _ForwardRequests on MessengerController {
  // Keep the most recent return permissions. One full sender budget
  // across every UTC day touched by the seven-day lifetime fits even
  // when every forward has a different destination.
  void _rememberCarriedPair(String sender, String target) {
    if (sender.length > 160 || target.length > 160) return;
    final key = (sender, target);
    final limit =
        MessengerController._maxForwardsPerSenderPerDay *
        (MessengerController._forwardLifetime.inDays + 1);
    _carriedPairs.remove(key);
    if (_carriedPairs.length >= limit) {
      _carriedPairs.remove(_carriedPairs.keys.first);
    }
    _carriedPairs[key] = _now();
  }

  /// Consent is directional. Removing it also cancels replies already
  /// queued for this contact and prevents reuse on a later opt-in.
  void _withdrawForwards(bool Function(String) removed) {
    _carriedPairs.removeWhere((pair, _) => removed(pair.$1));
    if (_snapshot.pendingForwards.isEmpty) return;
    final retained = [
      for (final entry in _snapshot.pendingForwards)
        if (!removed(
          _forwardReply(entry) ? entry.toDeviceId : entry.fromDeviceId,
        ))
          entry,
    ];
    if (retained.length != _snapshot.pendingForwards.length) {
      _snapshot = _snapshot.copyWith(pendingForwards: retained);
    }
  }

  /// Capture one permission lifetime, including the M33 link epoch. A
  /// withdrawn sibling cannot fall back to ordinary contact permission.
  bool Function()? _forwardPermission(
    ContactRecord sender, {
    bool reply = false,
  }) {
    final owner = _forwards;
    final id = sender.deviceId;
    final me = identity;
    final explicit = !sender.ownDevice || reply;
    if (me == null ||
        _contactApprovalOwner == null ||
        _historyInactive ||
        !conestActive ||
        !sender.canSendOutbound ||
        sender.isArchived ||
        (explicit && !sender.routing.carryForContact)) {
      return null;
    }
    final list = accountDevices;
    if (list?.revoked.containsKey(id) == true) return null;
    _HistoryLink? epoch;
    if (sender.ownDevice) {
      final cert = list?.deviceFor(id);
      if (cert == null || !_historyDispatchCurrent(me, sender, cert)) {
        return null;
      }
      epoch = _captureHistoryPeer(cert);
      if (epoch == null) return null;
    }

    // Only the signed list changes which devices are still members. Do
    // not reparse an unchanged list at each hop through the same attempt.
    final devices = me.accountDeviceList;
    return () {
      if (!identical(owner, _forwards) || _historyInactive || !conestActive) {
        return false;
      }
      final live = _contactByDeviceId(id);
      if (live == null ||
          !live.canSendOutbound ||
          live.isArchived ||
          live.ownDevice != sender.ownDevice ||
          live.accountId != sender.accountId ||
          !MessengerController._sameKeys(live, sender) ||
          (explicit &&
              (!identical(live.routing, sender.routing) ||
                  !live.routing.carryForContact))) {
        return false;
      }
      if (live.ownDevice &&
          (!_historyPeerCurrent(id, epoch) || isOwnDeviceUnconfirmed(live))) {
        return false;
      }
      if (identical(devices, identity?.accountDeviceList)) return true;
      final current = accountDevices;
      return current?.revoked.containsKey(id) != true &&
          (!live.ownDevice || epoch!.matches(current?.deviceFor(id)));
    };
  }

  /// Reserve before the initial vault write. A synchronous retry may see
  /// that snapshot while the write is still pending. No second dispatcher
  /// may start the same entry or claim an old completion by message ID.
  Future<bool> Function()? _reserveForward(PendingForward entry) {
    final owner = _forwards;
    if (owner.full ||
        owner.active.contains(entry) ||
        entry.toDeviceId != entry.envelope.recipientDeviceId) {
      return null;
    }
    final reply = _forwardReply(entry);
    if (!reply && entry.fromDeviceId != entry.envelope.senderDeviceId) {
      return null;
    }
    final sender = _contactByDeviceId(
      reply ? entry.toDeviceId : entry.fromDeviceId,
    );
    if (sender == null) return null;
    final permitted = _forwardPermission(sender, reply: reply);
    if (permitted == null) return null;
    final target = _contactByDeviceId(entry.toDeviceId);
    if (target != null && (!target.canSendOutbound || target.isArchived)) {
      return null;
    }
    final settings = identity?.connectivity;
    final instance = defaultTransportInstance(TransportKind.iroh);
    final registration = _transportRegistry?.registrationFor(instance);
    owner.active.add(entry);

    bool current() =>
        permitted() &&
        _now().difference(entry.receivedAt) <=
            MessengerController._forwardLifetime &&
        _snapshot.pendingForwards.contains(entry);

    bool destinationCurrent() {
      final live = _contactByDeviceId(entry.toDeviceId);
      if (target == null) return live == null;
      return live != null &&
          live.canSendOutbound &&
          !live.isArchived &&
          MessengerController._sameKeys(live, target) &&
          live.accountId == target.accountId &&
          identical(live.routing, target.routing) &&
          live.irohEndpointId == target.irohEndpointId;
    }

    void check({bool iroh = false}) {
      if (!current() ||
          !identical(settings, identity?.connectivity) ||
          !destinationCurrent() ||
          (iroh &&
              !identical(
                registration,
                _transportRegistry?.registrationFor(instance),
              ))) {
        throw const TransportSendCancelled('Forward no longer authorized.');
      }
    }

    return () async {
      try {
        bool delivered;
        try {
          check();
          delivered = await _deliverForward(entry, check);
        } on TransportSendCancelled {
          return false;
        }
        if (!current()) return false;
        _settleForward(entry, delivered: delivered);
        return true;
      } finally {
        owner.active.remove(entry);
      }
    };
  }
}
