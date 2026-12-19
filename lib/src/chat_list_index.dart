part of 'messenger_controller.dart';

/// A single build's lookups. Keep the first match, just like the individual
/// controller getters, and keep direct peers and groups in separate namespaces.
/// No index survives a rebuild, vault reset or account change.
class ChatListIndex {
  ChatListIndex(this._controller) {
    final snapshot = _controller._snapshot;
    for (final chat in snapshot.conversations) {
      switch (chat.kind) {
        case ConversationKind.direct:
          _direct.putIfAbsent(chat.peerDeviceId, () => chat);
        case ConversationKind.group:
          _groups.putIfAbsent(chat.id, () => chat);
        case ConversationKind.lanLobby:
          break;
      }
    }
    for (final record in snapshot.reachabilityRecords) {
      _statuses.putIfAbsent(record.deviceId, () => record);
    }
  }

  final MessengerController _controller;
  final _direct = <String, ConversationRecord>{};
  final _groups = <String, ConversationRecord>{};
  final _statuses = <String, ContactReachabilityRecord>{};

  ContactReachabilityState reachability(String id) =>
      _controller._reachability.stateForRecord(_statuses[id]);

  ChatMessage? lastDirectMessage(String id) {
    final chat = _direct[id];
    if (chat == null || chat.messages.isEmpty) return null;
    return MessengerController._orderedMessages(chat).lastOrNull;
  }

  ({
    ChatMessage? last,
    ChatMessage? match,
    int unread,
    bool pinned,
    bool archived,
    bool muted,
    String draft,
  })
  summary(String id, {bool group = false, String query = ''}) {
    final chat = group ? _groups[id] : _direct[id];
    final messages = chat == null || chat.messages.isEmpty
        ? const <ChatMessage>[]
        : MessengerController._orderedMessages(chat);
    ChatMessage? match;
    if (query.isNotEmpty) {
      for (final message in messages.reversed) {
        if (message.bodyPreview.toLowerCase().contains(query)) {
          match = message;
          break;
        }
      }
    }
    return (
      last: messages.lastOrNull,
      match: match,
      unread: chat == null ? 0 : _controller._unreadCountForConversation(chat),
      pinned: chat?.pinned ?? false,
      archived: chat?.archived ?? false,
      muted: chat?.mutedAt(_controller._now()) ?? false,
      draft: chat?.draft ?? '',
    );
  }
}
