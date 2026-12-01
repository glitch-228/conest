part of 'messenger_controller.dart';

/// Changes to a message made on one of the account's devices, shown on the
/// others (M33 P1): an edit, a reaction, a delete on all devices. And what
/// keeps a deleted message from coming back: the user's deletes are kept in
/// the vault (bounded, with a per-chat watermark for what no longer has its
/// own entry). State lives in the controller's fields;
/// [_clearOwnDeviceSyncState] clears it.
extension OwnDeviceMutationsController on MessengerController {
  /// Per sending device: how many of each kind of change from another
  /// device are taken in an hour and in a day. What is over is dropped, but
  /// deletes, which are parked for the user.
  static const Map<String, (int, int)> _eventCaps = {
    'edit': (100, 500),
    'react': (200, 1000),
    'del': (50, 200),
    'contact': (20, 100),
    'verify': (20, 100),
  };
  static const int _maxCapKeys = 64;
  static const int _maxParkedDeletes = 200;

  /// The `del` events kept for the user's yes are at most this old.
  static const int _maxDeletesResent = 50;

  /// Whether one more [kind] of change from [deviceId] is within its caps
  /// (and counts it when it is).
  bool _underOwnEventCap(String deviceId, String kind) {
    final caps = _eventCaps[kind];
    if (caps == null) return false;
    final key = '$kind|$deviceId';
    if (!_ownEventTimes.containsKey(key) &&
        _ownEventTimes.length >= _maxCapKeys) {
      return false;
    }
    final now = _now();
    final times = _ownEventTimes.putIfAbsent(key, () => [])
      ..removeWhere((at) => !isFresh(at, now, const Duration(days: 1)));
    final lastHour = times
        .where((at) => isFresh(at, now, const Duration(hours: 1)))
        .length;
    if (lastHour >= caps.$1 || times.length >= caps.$2) return false;
    times.add(now);
    return true;
  }

  /// The chat as history and the events name it.
  String _chatNameOf(String peerDeviceId) =>
      peerDeviceId == identity?.deviceId ? 'saved' : peerDeviceId;

  /// Where a chat named in an event is kept here; null for one that is not
  /// a chat of this device's (a group, a hidden or archived contact).
  String? _chatIdFromEvent(Object? chat) {
    final me = identity;
    if (me == null || chat is! String || chat.isEmpty || chat.length > 170) {
      return null;
    }
    if (chat == 'saved') return me.deviceId;
    if (chat.startsWith('group:')) return null;
    final contact = _contactByDeviceId(chat);
    if (contact == null || contact.isHiddenDevice || contact.isArchived) {
      return null;
    }
    return chat;
  }

  /// Old snapshots have only editedAt; every replica uses the same lowest
  /// device tie-break until the next authored edit supplies its full clock.
  HybridClock? _messageEditClock(ChatMessage message) =>
      HybridClock.parse(message.editClock) ??
      (message.editedAt == null
          ? null
          : HybridClock(message.editedAt!.millisecondsSinceEpoch, ''));

  // ---- What this device tells the others ---------------------------------

  void _tellEdited(
    String peerDeviceId,
    String messageId,
    String body,
    DateTime editedAt,
  ) {
    _syncToOwnDevices({
      'type': 'mut',
      'op': 'edit',
      'chat': _chatNameOf(peerDeviceId),
      'id': messageId,
      'body': body,
      'at': editedAt.toUtc().millisecondsSinceEpoch,
    }, to: _speaksSyncV2);
  }

  void _tellReacted(
    String peerDeviceId,
    String messageId,
    String emoji,
    bool active,
    DateTime changedAt,
  ) {
    _syncToOwnDevices({
      'type': 'mut',
      'op': 'react',
      'chat': _chatNameOf(peerDeviceId),
      'id': messageId,
      'emoji': emoji,
      'active': active,
      'at': changedAt.toUtc().millisecondsSinceEpoch,
    }, to: _speaksSyncV2);
  }

  void _tellDeleted(String peerDeviceId, ChatMessage message) {
    _syncToOwnDevices({
      'type': 'mut',
      'op': 'del',
      'chat': _chatNameOf(peerDeviceId),
      'id': message.id,
      'created': message.createdAt.toUtc().millisecondsSinceEpoch,
    }, to: _speaksSyncV2);
  }

  // ---- What stops a deleted message from coming back ----------------------

  /// Keeps what was deleted: the message is not imported again from another
  /// device's history, and counts in what this device says it holds.
  /// [kind] is hidden for a delete made here only, deleted for one made on
  /// all devices.
  void _recordDeleted(
    String peerDeviceId,
    ChatMessage message, {
    required String kind,
  }) {
    final chat = _chatNameOf(peerDeviceId);
    final list = [
      for (final entry in _snapshot.deletedMessages)
        if (entry.id != message.id) entry,
      DeletedMessage(
        id: message.id,
        chat: chat,
        createdAtMs: message.createdAt.toUtc().millisecondsSinceEpoch,
        kind: kind,
        atMs: _now().toUtc().millisecondsSinceEpoch,
      ),
    ];
    final marks = {..._snapshot.deletionWatermarks};
    // Past the bound the oldest entries go; what they said is kept as a
    // watermark for the chat, so older messages are still not imported.
    while (list.length > DeletedMessage.maxEntries) {
      final dropped = list.removeAt(0);
      final mark = marks[dropped.chat] ?? -1;
      if (dropped.createdAtMs > mark) marks[dropped.chat] = dropped.createdAtMs;
      _locallyDeletedMessageIds.remove(dropped.id);
    }
    _locallyDeletedMessageIds.add(message.id);
    _snapshot = _snapshot.copyWith(
      deletedMessages: list,
      deletionWatermarks: marks,
    );
  }

  /// At start: what the user deleted counts as deleted again.
  void _seedDeletedMessages() {
    for (final entry in _snapshot.deletedMessages) {
      _locallyDeletedMessageIds.add(entry.id);
    }
  }

  /// The deleted ids of the contact's own deletes (a contact deleting for
  /// both) are kept in memory, and bounded: past this many the oldest go,
  /// never one the user deleted (those are in the vault).
  void _trimDeletedIds() {
    const limit = 16384;
    if (_locallyDeletedMessageIds.length <= limit) return;
    final own = {for (final entry in _snapshot.deletedMessages) entry.id};
    final drop = <String>[];
    var excess = _locallyDeletedMessageIds.length - limit;
    for (final id in _locallyDeletedMessageIds) {
      if (excess <= 0) break;
      if (own.contains(id)) continue;
      drop.add(id);
      excess--;
    }
    _locallyDeletedMessageIds.removeAll(drop);
  }

  /// The deleted ids by chat that are inside [window]: what the digests
  /// count as held, so a message deleted here and held there does not make
  /// the two differ for good.
  Map<String, List<String>> _deletedIdsByChat(Duration window) {
    final since = _now().toUtc().subtract(window).millisecondsSinceEpoch;
    final byChat = <String, List<String>>{};
    for (final entry in _snapshot.deletedMessages) {
      if (entry.createdAtMs <= since) continue;
      byChat.putIfAbsent(entry.chat, () => []).add(entry.id);
    }
    return byChat;
  }

  /// Whether history must not bring [message] of [chat] back: older than
  /// the watermark of deletes that no longer have their own entry.
  bool _belowDeletionWatermark(String chat, ChatMessage message) {
    final mark = _snapshot.deletionWatermarks[chat];
    return mark != null &&
        message.createdAt.toUtc().millisecondsSinceEpoch <= mark;
  }

  /// A device is told again the deletes made on all devices that are still
  /// recent, in case one was lost on the way (the other device ignores a
  /// message it no longer holds).
  void _resendDeletesTo(ContactRecord device) {
    if (!_speaksSyncV2(device)) return;
    final recent = [
      for (final entry in _snapshot.deletedMessages.reversed)
        if (entry.kind == DeletedMessage.deletedKind &&
            isFresh(
              DateTime.fromMillisecondsSinceEpoch(entry.atMs, isUtc: true),
              _now(),
              const Duration(days: 7),
            ))
          entry,
    ].take(_maxDeletesResent);
    for (final entry in recent) {
      _syncToOwnDevices({
        'type': 'mut',
        'op': 'del',
        'chat': entry.chat,
        'id': entry.id,
        'created': entry.createdAtMs,
      }, only: device.deviceId);
    }
  }

  // ---- What another device tells this one --------------------------------

  /// A change from [sender] (one of this account's confirmed devices). True
  /// when something here changed and the snapshot should be saved.
  Future<bool> _takeMutation(
    ContactRecord sender,
    Map<String, dynamic> event,
  ) async {
    final me = identity;
    final op = event['op'];
    final id = event['id'];
    final chatId = _chatIdFromEvent(event['chat']);
    if (me == null ||
        op is! String ||
        id is! String ||
        id.isEmpty ||
        id.length > 160 ||
        chatId == null) {
      return false;
    }
    final nowMs = _now().toUtc().millisecondsSinceEpoch;
    int? timeOf(Object? raw) {
      final ms = raw is int ? raw : null;
      return ms == null ||
              ms < 0 ||
              ms > nowMs + HybridClock.maxAhead.inMilliseconds
          ? null
          : ms;
    }

    switch (op) {
      case 'edit':
        final body = event['body'];
        final at = timeOf(event['at']);
        final message = _messageById(chatId, id);
        // Only a message that was written by this account: what a contact
        // wrote is never rewritten by another of this account's devices.
        if (body is! String ||
            body.trim().isEmpty ||
            body.length > MessengerController._maxSyncedPayloadChars ||
            at == null ||
            message == null ||
            !message.outbound ||
            !_underOwnEventCap(sender.deviceId, 'edit')) {
          return false;
        }
        final editedAt = DateTime.fromMillisecondsSinceEpoch(at, isUtc: true);
        final remote = HybridClock(at, sender.deviceId);
        final held = _messageEditClock(message);
        if (held != null && !remote.isAfter(held)) return false;
        _updateMessageBody(
          chatId,
          id,
          body: body,
          editedAt: editedAt,
          editClock: remote.encode(),
        );
        return true;
      case 'react':
        final emoji = event['emoji'];
        final active = event['active'];
        final at = timeOf(event['at']);
        final message = _messageById(chatId, id);
        if (emoji is! String ||
            emoji.trim().isEmpty ||
            emoji.length > 32 ||
            active is! bool ||
            at == null ||
            message == null ||
            !_underOwnEventCap(sender.deviceId, 'react')) {
          return false;
        }
        _applyReaction(
          peerDeviceId: chatId,
          targetMessageId: id,
          emoji: emoji,
          active: active,
          senderDeviceId: sender.deviceId,
          changedAt: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
        );
        // Taken off on another device: this device's own reaction of the
        // same kind goes too, and the contact is told by this device.
        final held = _messageById(chatId, id)?.reactions[emoji];
        if (!active && held != null && held.contains(me.deviceId)) {
          final contact = chatId == me.deviceId
              ? savedMessagesContact
              : _contactByDeviceId(chatId);
          if (contact != null) {
            unawaited(
              toggleMessageReaction(
                contact: contact,
                messageId: id,
                emoji: emoji,
              ).catchError((Object _) {}),
            );
          }
        }
        return true;
      case 'del':
        final created = event['created'];
        if (created is! int || created < 0) return false;
        if (!_underOwnEventCap(sender.deviceId, 'del')) {
          if (_parkedDeletes.length < _maxParkedDeletes) {
            _parkedDeletes.add((
              deviceId: sender.deviceId,
              chat: chatId,
              messageId: id,
              createdAtMs: created,
            ));
            setStatus(
              'Your other device ${sender.deviceName ?? sender.alias} deleted '
              'many messages: apply them in Settings → Devices?',
            );
          }
          return false;
        }
        return _applyDelete(chatId, id, created);
    }
    return false;
  }

  /// Removes [messageId] here on another device's word and keeps the fact.
  bool _applyDelete(String chatId, String messageId, int createdAtMs) {
    final message = _messageById(chatId, messageId);
    if (message != null) {
      _deleteMessage(chatId, messageId);
      _recordDeleted(chatId, message, kind: DeletedMessage.deletedKind);
      return true;
    }
    // Not here (not yet, or never): it is kept as deleted, so it does not
    // come later from history.
    final already = _snapshot.deletedMessages.any(
      (entry) => entry.id == messageId,
    );
    if (already) return false;
    _recordDeleted(
      chatId,
      ChatMessage(
        id: messageId,
        conversationId: _crypto.conversationIdFor(chatId),
        senderDeviceId: chatId,
        recipientDeviceId: chatId,
        body: '',
        outbound: false,
        state: DeliveryState.delivered,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          createdAtMs,
          isUtc: true,
        ),
      ),
      kind: DeletedMessage.deletedKind,
    );
    return true;
  }

  /// How many deletes from other devices wait for the user's yes.
  int get parkedDeleteCount => _parkedDeletes.length;

  /// The user says yes: the parked deletes are applied.
  Future<void> applyParkedDeletes() async {
    final parked = [..._parkedDeletes];
    _parkedDeletes.clear();
    for (final delete in parked) {
      _applyDelete(delete.chat, delete.messageId, delete.createdAtMs);
    }
    await _saveSnapshotSilently(notify: true);
  }

  /// The user says no: they are dropped.
  void discardParkedDeletes() {
    _parkedDeletes.clear();
    notifyListeners();
  }

  // ---- For tests --------------------------------------------------------

  @visibleForTesting
  int get deletedMessageCountForTesting => _snapshot.deletedMessages.length;

  @visibleForTesting
  Map<String, int> get deletionWatermarksForTesting =>
      _snapshot.deletionWatermarks;

  @visibleForTesting
  bool deletedIdKnownForTesting(String id) =>
      _locallyDeletedMessageIds.contains(id);

  /// Records a delete as the user's delete does (for a bound test).
  @visibleForTesting
  void recordDeletedForTesting(
    String peerDeviceId,
    ChatMessage message,
    String kind,
  ) => _recordDeleted(peerDeviceId, message, kind: kind);

  @visibleForTesting
  void trimDeletedIdsForTesting() => _trimDeletedIds();

  @visibleForTesting
  int get deletedIdCountForTesting => _locallyDeletedMessageIds.length;

  /// Round-trips persisted state, then seeds the ids as a restart does.
  @visibleForTesting
  void restartDeletedIdsForTesting() {
    _snapshot = VaultSnapshot.fromJson(_snapshot.toJson());
    _locallyDeletedMessageIds.clear();
    _seedDeletedMessages();
  }

  /// Deletes [messageId] here as for all devices, and tells nobody: the
  /// state of a device whose `del` was lost on the way.
  @visibleForTesting
  void deleteForAllWithoutTellingForTesting(
    String peerDeviceId,
    String messageId,
  ) {
    final message = _messageById(peerDeviceId, messageId)!;
    _deleteMessage(peerDeviceId, messageId);
    _recordDeleted(peerDeviceId, message, kind: DeletedMessage.deletedKind);
  }

  @visibleForTesting
  void addDeletedIdForTesting(String id) => _locallyDeletedMessageIds.add(id);
}
