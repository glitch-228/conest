import 'dart:collection';

/// Bounded, run-local observations used only by the debug file reports.
class DebugFileTimings {
  static const int maxMessages = 128;
  static const int maxRecipientsPerMessage = 32;

  bool _capturing = false;
  final LinkedHashMap<String, int> _completionMs = LinkedHashMap();
  final LinkedHashMap<String, LinkedHashMap<String, int>> _confirmationsMs =
      LinkedHashMap();

  bool get capturing => _capturing;

  void begin() {
    clear();
    _capturing = true;
  }

  void end() => _capturing = false;

  void clear() {
    _capturing = false;
    _completionMs.clear();
    _confirmationsMs.clear();
  }

  int? completionMs(String messageId) => _completionMs[messageId];

  List<int> confirmationMs(String messageId) => List<int>.unmodifiable(
    _confirmationsMs[messageId]?.values ?? const <int>[],
  );

  void recordCompletion(String messageId, int? elapsedMs) {
    if (!_capturing || elapsedMs == null || _completionMs.containsKey(messageId)) {
      return;
    }
    if (_completionMs.length >= maxMessages) {
      _completionMs.remove(_completionMs.keys.first);
    }
    _completionMs[messageId] = elapsedMs;
  }

  void recordConfirmation(
    String messageId,
    String recipientDeviceId,
    int? elapsedMs,
  ) {
    if (!_capturing || elapsedMs == null) return;
    if (!_confirmationsMs.containsKey(messageId) &&
        _confirmationsMs.length >= maxMessages) {
      _confirmationsMs.remove(_confirmationsMs.keys.first);
    }
    final recipients = _confirmationsMs.putIfAbsent(
      messageId,
      LinkedHashMap<String, int>.new,
    );
    if (recipients.containsKey(recipientDeviceId) ||
        recipients.length >= maxRecipientsPerMessage) {
      return;
    }
    recipients[recipientDeviceId] = elapsedMs;
  }
}
