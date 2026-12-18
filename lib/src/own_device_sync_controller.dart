part of 'messenger_controller.dart';

/// The speed controls for the existing own-device event queue.
extension OwnDeviceSyncController on MessengerController {
  /// Whether live sync events are held, not sent (sync is paused).
  bool get _liveSyncHeld =>
      ownDeviceSyncPolicy.permitFor(SyncTraffic.live, _syncConditions).hold;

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
        changed = true;
        continue;
      }
      if (entry.kind == PendingAckKind.accountSync &&
          payload != null &&
          payload.createdAt.isBefore(now.subtract(const Duration(hours: 1)))) {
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
