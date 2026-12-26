import 'package:flutter/foundation.dart';

/// What an explicit bulk action can do for one selected direct attachment.
enum BulkAttachmentAction { save, resume, waiting, unavailable }

/// Classifies a direct transfer without treating a queued request as a file.
BulkAttachmentAction classifyDirectAttachment({
  required bool cached,
  required bool hasSession,
  required bool pausedByMe,
  required bool pausedByPeer,
}) {
  if (cached) return BulkAttachmentAction.save;
  if (!hasSession) return BulkAttachmentAction.unavailable;
  if (pausedByMe) return BulkAttachmentAction.resume;
  return BulkAttachmentAction.waiting;
}

/// A group-file request is separate from completed or running transfers.
enum BulkGroupAction { completed, request, resume, waiting, unavailable }

BulkGroupAction classifyGroupFile({
  required bool cached,
  required bool eligible,
  required bool hasSession,
  required bool failed,
  required bool paused,
}) {
  if (cached) return BulkGroupAction.completed;
  if (!eligible) return BulkGroupAction.unavailable;
  if (paused) return BulkGroupAction.resume;
  if (hasSession && !failed) return BulkGroupAction.waiting;
  return BulkGroupAction.request;
}

/// Retains successful exports across edits until selection ends.
class BulkExportTracker extends ChangeNotifier {
  int _total = 0;
  int _failed = 0;
  int get total => _total;
  int get saved => _saved.length;
  int get failed => _failed;
  final Set<String> _saved = <String>{};
  Object? _owner;

  void bind(Object owner) {
    if (!identical(_owner, owner)) {
      _owner = owner;
      clear();
    }
  }

  static String direct(String id) => 'direct:$id';
  static String group(String id) => 'group:$id';

  void clear() {
    _saved.clear();
    _failed = _total = 0;
  }

  void record(String key) {
    if (_saved.add(key)) notifyListeners();
  }

  void recordFailure(int count) {
    _failed += count;
    notifyListeners();
  }

  bool contains(String key) => _saved.contains(key);

  /// A deliberate repeat after everything was saved starts a new export.
  void begin(Iterable<String> keys) {
    final current = keys.toSet();
    _total = current.length;
    _failed = 0;
    _saved.retainAll(current);
    if (current.isNotEmpty && current.every(_saved.contains)) _saved.clear();
    notifyListeners();
  }
}
