part of 'messenger_controller.dart';

/// The speed controls for the existing own-device event queue.
extension OwnDeviceSyncController on MessengerController {
  /// Sample only on request. The transport queue is not a delivery ledger.
  /// Count metadata once without opening queued payloads or scanning chats.
  OwnSyncStatus ownSyncStatus() {
    final list = accountDevices;
    final devices = list?.devices ?? const <DeviceCert>[];
    final me = identity?.deviceId;
    final queued = <String, int>{
      for (final device in devices)
        if (device.deviceId != me && !list!.revoked.containsKey(device.deviceId))
          device.deviceId: 0,
    };
    for (final entry in _snapshot.pendingAckDeliveries) {
      if (entry.kind != PendingAckKind.accountSync) continue;
      final id = entry.targetDeviceId;
      final count = queued[id];
      if (count != null) queued[id] = count + 1;
    }
    final policy = ownDeviceSyncPolicy;
    final conditions = _syncConditions;
    return OwnSyncStatus(
      policy.permitFor(SyncTraffic.bulk, conditions),
      policy.permitFor(SyncTraffic.files, conditions),
      [
        for (final device in devices)
          if (queued.containsKey(device.deviceId))
            (
              name: device.name,
              queued: queued[device.deviceId]!,
              asked: _historyAsked[device.deviceId]?.length ?? 0,
            ),
      ],
    );
  }

  void _cancelHistoryPages({String? deviceId}) {
    _historyPageTimers.removeWhere((timer, owner) {
      if (deviceId != null && owner != deviceId) return false;
      timer.cancel();
      return true;
    });
  }

  bool _hasHistoryPageCapacity(String deviceId) =>
      _historyPageTimers.length < MessengerController._maxHistoryPageTimers &&
      _historyPageTimers.values.where((id) => id == deviceId).length <
          MessengerController._maxHistoryPageTimersPerDevice;

  void _sendHistoryPageLater(
    ContactRecord sender,
    String chat,
    Map<String, Object?> request,
    Map<String, Object?> event,
    Duration wait,
  ) {
    final me = identity!;
    final cert = accountDevices?.deviceFor(sender.deviceId);
    final accountId = me.accountId;
    final deviceId = me.deviceId;
    final accountKey = me.accountKeyPublicBase64;
    late final Timer timer;
    timer = Timer(wait, () {
      _historyPageTimers.remove(timer);
      final current = identity;
      final contact = _contactByDeviceId(sender.deviceId);
      final devices = accountDevices;
      final currentCert = devices?.deviceFor(sender.deviceId);
      if (_disposed || current == null || current.accountId != accountId ||
          current.deviceId != deviceId || current.accountKeyPublicBase64 != accountKey ||
          contact == null || !contact.ownDevice || !contact.canSendOutbound ||
          !MessengerController._sameKeys(contact, sender) || isOwnDeviceUnconfirmed(contact) ||
          cert == null || currentCert == null ||
          devices!.revoked.containsKey(sender.deviceId) ||
          !currentCert.linkedAt.isAtSameMomentAs(cert.linkedAt) ||
          currentCert.encryptionKeyBase64 != cert.encryptionKeyBase64 ||
          currentCert.signingKeyBase64 != cert.signingKeyBase64 ||
          !_ownSyncAllowsHistory(chat) || _historyMessages(chat) == null) return;
      if (_historySyncPermission.allowed) {
        _syncToOwnDevices(event, only: sender.deviceId);
      } else {
        _syncToOwnDevices({
          'type': 'history_wait',
          'chats': [request],
          'seconds': 300,
        }, only: sender.deviceId);
      }
    });
    _historyPageTimers[timer] = sender.deviceId;
  }

  /// Keep the signed device list as the authorization snapshot. If it
  /// changes during a read or a send, the next request must qualify again.
  bool _mayContinueOwnFile(
    ContactRecord requester,
    Map<String, Object?>? authorizedList,
  ) =>
      !_disposed &&
      authorizedList != null &&
      identical(identity?.accountDeviceList, authorizedList) &&
      !isOwnDeviceUnconfirmed(requester) &&
      ownDeviceSyncPolicy.permitFor(SyncTraffic.files, _syncConditions).allowed;

  // The pending list holds only the fields needed to retry one request.
  // Never occupy the inbound handler while waiting for the device's turn.
  void _deferOwnBlock(
    String key,
    ContactRecord requester,
    Map<String, dynamic> payload,
    _OwnServeTurn turn,
    Duration wait,
  ) {
    final deviceId = requester.deviceId;
    if (_ownServeTimers.length >= 64 ||
        _ownServeTimers.containsKey(key) ||
        _ownServeTimers.values.where((e) => e.deviceId == deviceId).length >=
            8) {
      return;
    }
    final request = <String, dynamic>{
      'attachmentId': payload['attachmentId'],
      'index': payload['index'],
      if (payload['senderIrohBinaryVersion'] case final int version)
        'senderIrohBinaryVersion': version,
      if (payload['maxIrohBytes'] case final int limit) 'maxIrohBytes': limit,
    };
    turn.deferred = true;
    final timer = Timer(wait, () {
      _ownServeTimers.remove(key);
      turn.deferred = false;
      final current = _contactByDeviceId(deviceId);
      if (_disposed ||
          current == null ||
          !current.ownDevice ||
          !MessengerController._sameKeys(current, requester)) {
        turn.finish();
        return;
      }
      unawaited(
        _handleAttachmentChunkRequest(
          current,
          request,
          reserved: turn,
        ).catchError((Object error) {
          appendDebugLog('Deferred own-device block failed: $error');
        }),
      );
    });
    _ownServeTimers[key] = (timer: timer, deviceId: deviceId);
  }

  /// Invalidate cached handles and pending turns at the same time.
  void _clearOwnServing({String? deviceId}) {
    _ownServeTimers.removeWhere((_, entry) {
      if (deviceId != null && entry.deviceId != deviceId) return false;
      entry.timer.cancel();
      return true;
    });
    _ownServing.removeWhere((key, state) {
      if (deviceId != null && state.peerDeviceId != deviceId) return false;
      _ownServingCheckedAt.remove(key);
      unawaited(state.closeFile());
      return true;
    });
    if (deviceId == null) {
      _ownServeGate.clear();
    } else {
      _ownServeGate.forget(deviceId);
    }
  }

  @visibleForTesting
  int get ownServeTimerCountForTesting => _ownServeTimers.length;

  @visibleForTesting
  DateTime? ownServeBusyUntilForTesting(String deviceId) =>
      _ownServeGate.busyUntil(deviceId);

  @visibleForTesting
  Future<void> serveOwnBlockForTesting(
    String requesterDeviceId,
    Map<String, dynamic> payload,
  ) async {
    final requester = _contactByDeviceId(requesterDeviceId);
    if (requester != null) {
      await _handleAttachmentChunkRequest(requester, payload);
    }
  }

  /// Whether live sync events are held, not sent (sync is paused).
  bool get _liveSyncHeld =>
      ownDeviceSyncPolicy.permitFor(SyncTraffic.live, _syncConditions).hold;

  /// The queue stores one event per envelope. Direct and Saved content
  /// includes captions and attachment details. Controls retain their own rules.
  bool _syncContentAllowed(Map<String, Object?>? event) {
    final chat = event?['chat'];
    if (chat is! String) return true;
    return switch (event?['type']) {
      'sent' || 'rx' => _ownSyncAllowsChat(chat),
      'history_page' => _ownSyncAllowsHistory(chat),
      _ => true,
    };
  }

  /// Recheck a queued history transfer at retry time. Live updates remain
  /// eligible when only background or battery limits hold bulk work.
  bool _syncRetryAllowed(Map<String, Object?>? event) =>
      !_liveSyncHeld &&
      _syncTrafficAllowed(event?['type']) &&
      _syncContentAllowed(event);

  bool _syncTrafficAllowed(Object? type) {
    if (type == null || type == 'history_page' || type == 'history_req' ||
        type == 'digest') {
      return _historySyncPermission.allowed;
    }
    if (type == 'have' || type == 'have_q') {
      return _fileSyncPermission.allowed;
    }
    return true;
  }

  /// Whether the fast sync the user confirmed still counts.
  bool get _fastSyncConfirmedNow {
    final until = _fastSyncUntil;
    if (until == null) return false;
    final now = _now();
    // Not past its end, and not further off than it was given (a clock that
    // was set back must not stretch it).
    if (!now.isBefore(until) ||
        until.difference(now) > OwnDeviceSyncPolicy.fastConfirmationLasts) {
      _fastSyncUntil = null;
      return false;
    }
    return true;
  }

  /// What is not kept while sync is paused: pages and answers that are
  /// pointless later (the digests after resuming ask again for what matters).
  static const Set<String> _droppedWhilePaused = {
    'history_page',
    'have',
    'have_q',
  };

  /// What was held while paused goes now: its lifetime counts from here (it
  /// would otherwise run out in the first pass after a long pause), and
  /// each other device is told what this one holds, so what a full queue
  /// dropped is asked for again.
  void _resumeOwnDeviceSync() {
    final now = _now().toUtc();
    final refreshed = <PendingAckDelivery>[];
    var changed = false;
    for (final entry in _snapshot.pendingAckDeliveries) {
      final payload = entry.payload;
      // A wait is relative to the original request. Sending it again
      // after a pause would start that delay all over on the peer.
      // Fresh requests still go through the normal quota and power checks.
      if (entry.kind == PendingAckKind.accountSync &&
          (payload?.plaintext.contains('"history_wait"') ?? false) &&
          MessengerController._queuedSyncEvent(entry)?['type'] ==
              'history_wait') {
        _invalidateSyncEntry(entry);
        changed = true;
        continue;
      }
      if (entry.kind == PendingAckKind.accountSync &&
          payload != null &&
          payload.createdAt.isBefore(now.subtract(const Duration(hours: 1)))) {
        _invalidateSyncEntry(entry);
        refreshed.add(
          entry.copyWith(
            payload: QueuedEnvelopePayload(
              kind: payload.kind,
              messageId: payload.messageId,
              conversationId: payload.conversationId,
              plaintext: payload.plaintext,
              createdAt: now,
              acknowledgedMessageId: payload.acknowledgedMessageId,
            ),
          ),
        );
        changed = true;
      } else {
        refreshed.add(entry);
      }
    }
    if (changed) {
      _snapshot = _snapshot.copyWith(pendingAckDeliveries: refreshed);
    }
    unawaited(_retryPendingAckDeliveries().catchError((Object _) {}));
    for (final device in ownDevices) {
      _sendSyncStatusTo(device.deviceId);
    }
  }
}

/// One reservation follows the same block through deferral and fallback.
/// Only work cancelled before the first transport attempt is refundable.
class _OwnServeTurn {
  _OwnServeTurn(this.gate, this.deviceId);

  final OwnDeviceServeGate gate;
  final String deviceId;
  SyncPermission? _permission;
  int _bytes = 0;
  DateTime? _reservedUntil;
  bool deferred = false;
  bool handedOff = false;

  bool get reserved => _permission != null;

  Duration? admit(int bytes, SyncPermission permission) {
    final delay = gate.admit(deviceId, bytes, permission);
    if (delay != null) {
      _bytes = bytes;
      _reservedUntil = gate.busyUntil(deviceId);
      _permission = permission;
    }
    return delay;
  }

  void finish() {
    final permission = _permission;
    if (permission == null || deferred) return;
    _permission = null;
    if (!handedOff) {
      gate.refund(deviceId, _bytes, permission, reservedUntil: _reservedUntil);
    }
  }
}

/// Local counters at the time the Devices screen requested them.
class OwnSyncStatus {
  const OwnSyncStatus(this.history, this.files, this.peers);

  final SyncPermission history;
  final SyncPermission files;
  final List<({String name, int queued, int asked})> peers;
}
