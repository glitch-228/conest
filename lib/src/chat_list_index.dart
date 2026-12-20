part of 'messenger_controller.dart';

typedef _DirectPreview = ({ChatMessage? last, int unread});

/// A single build's lookups. Keep the first match, just like the individual
/// controller getters, and keep direct peers and groups in separate namespaces.
/// Only previews for unchanged decoded histories are reused between builds.
class ChatListIndex {
  ChatListIndex(this._controller)
    : _previews = _controller._directPreviews,
      _records = _controller._snapshot.reachabilityRecords {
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
  }

  final MessengerController _controller;
  final Expando<_DirectPreview> _previews;
  final _direct = <String, ConversationRecord>{};
  final _groups = <String, ConversationRecord>{};
  final List<ContactReachabilityRecord> _records;

  // Garrison has no presence chips. Keep the same snapshot but only pay for
  // the lookup table in layouts that actually show presence.
  late final _statuses = _indexStatuses();

  Map<String, ContactReachabilityRecord> _indexStatuses() {
    final statuses = <String, ContactReachabilityRecord>{};
    for (final record in _records) {
      statuses.putIfAbsent(record.deviceId, () => record);
    }
    return statuses;
  }

  ContactReachabilityState reachability(String id) =>
      _controller._reachability.stateForRecord(_statuses[id]);

  // Garrison's rail only needs unread badges, never a sorted preview.
  int unreadGroupCount(String id) {
    final chat = _groups[id];
    return chat == null ? 0 : _controller._unreadCountForConversation(chat);
  }

  ChatMessage? lastDirectMessage(String id) {
    final chat = _direct[id];
    if (chat == null || chat.messages.isEmpty) return null;
    return _directPreview(chat, countUnread: false).last;
  }

  // Direct timelines sort by timestamp alone. For a unique maximum there
  // is no need to allocate and sort the retained history just for a preview.
  _DirectPreview _directPreview(
    ConversationRecord chat, {
    required bool countUnread,
  }) {
    // A replacement row or read mark creates a new conversation. Only
    // decoded histories guarantee the contents cannot change in place.
    final cacheable = chat.hasDecodedDirectHistory;
    if (cacheable) {
      final cached = _previews[chat];
      if (cached != null) return cached;
    }
    ActivityCounters.instance.noteRebuild('directChatSummary');
    ChatMessage? last;
    var tied = false;
    var unread = 0;
    for (final message in chat.messages) {
      if (!MessengerController._isRenderableMessage(message)) continue;
      if (countUnread &&
          _controller._isUnreadMessageInConversation(chat, message)) {
        unread++;
      }
      final order = last == null
          ? 1
          : message.createdAt.compareTo(last.createdAt);
      if (order > 0) {
        last = message;
        tied = false;
      } else if (order == 0) {
        tied = true;
      }
    }
    // Dart sort is unstable. Defer to the actual timeline for equal maxima.
    if (tied) last = MessengerController._orderedMessages(chat).lastOrNull;
    final preview = (last: last, unread: unread);
    if (cacheable && countUnread) _previews[chat] = preview;
    return preview;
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
    ChatMessage? last;
    ChatMessage? match;
    var unread = 0;
    if (chat != null && chat.messages.isNotEmpty) {
      if (!group && query.isEmpty) {
        final preview = _directPreview(chat, countUnread: true);
        last = preview.last;
        unread = preview.unread;
      } else {
        final messages = MessengerController._orderedMessages(chat);
        last = messages.lastOrNull;
        unread = _controller._unreadCountForConversation(chat);
        if (query.isNotEmpty) {
          for (final message in messages.reversed) {
            if (message.bodyPreview.toLowerCase().contains(query)) {
              match = message;
              break;
            }
          }
        }
      }
    }
    return (
      last: last,
      match: match,
      unread: unread,
      pinned: chat?.pinned ?? false,
      archived: chat?.archived ?? false,
      muted: chat?.mutedAt(_controller._now()) ?? false,
      draft: chat?.draft ?? '',
    );
  }
}
