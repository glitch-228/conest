import 'package:flutter/material.dart';

import 'models.dart';

/// Tracks the rows built by a lazy chat list, including its small cache.
/// Albums register their newest member as the read-through message.
class ChatMessageRows {
  final keys = <String, GlobalKey>{};
  final _messages = <String, ChatMessage>{};
  final _actions = <String, GlobalKey<PopupMenuButtonState<String>>>{};
  bool _pruneScheduled = false;
  int _nextPrune = 32;

  @visibleForTesting
  int get actionCount => _actions.length;

  GlobalKey<PopupMenuButtonState<String>> action(String id) =>
      _actions.putIfAbsent(id, GlobalKey<PopupMenuButtonState<String>>.new);

  GlobalKey register(ChatMessage message) {
    _messages[message.id] = message;
    // Long scrolling can mount new rows without rebuilding the chat panel
    // or running a read sweep. Wait for the new keys to be mounted.
    if (!_pruneScheduled && keys.length >= _nextPrune) {
      _pruneScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pruneScheduled = false;
        prune();
      });
    }
    return keys.putIfAbsent(
      message.id,
      () => GlobalKey(debugLabel: 'chat-message-${message.id}'),
    );
  }

  void clear() {
    keys.clear();
    _messages.clear();
    _actions.clear();
    _nextPrune = 32;
  }

  void prune() {
    keys.removeWhere((id, key) {
      if (key.currentContext != null) return false;
      _messages.remove(id);
      return true;
    });
    _actions.removeWhere((_, key) => key.currentContext == null);
    _nextPrune = keys.length + 32;
  }

  Iterable<({ChatMessage message, double top})> visible(
    GlobalKey viewportKey, {
    double inset = 0,
  }) sync* {
    final viewport =
        viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewport == null || !viewport.attached || !viewport.hasSize) return;
    final start = viewport.localToGlobal(Offset.zero).dy;
    final end = start + viewport.size.height;
    for (final entry in keys.entries) {
      final box = entry.value.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      if (top + box.size.height > start + inset && top < end - inset) {
        yield (message: _messages[entry.key]!, top: top);
      }
    }
  }

  /// In a reverse chat list newer messages are closer to the bottom.
  /// Registration order changes when the user scrolls in either direction.
  ChatMessage? latestUnread(
    GlobalKey viewportKey,
    bool Function(ChatMessage) unread,
  ) {
    prune();
    ChatMessage? latest;
    var lowest = double.negativeInfinity;
    for (final row in visible(viewportKey, inset: 4)) {
      if (row.top > lowest && !row.message.outbound && unread(row.message)) {
        latest = row.message;
        lowest = row.top;
      }
    }
    return latest;
  }
}
