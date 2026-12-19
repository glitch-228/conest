import 'package:conest/src/link/link_archive.dart';
import 'package:conest/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('edit clocks are optional and survive vault message round-trips', () {
    final message = ChatMessage(
      id: 'm',
      conversationId: 'c',
      senderDeviceId: 'a',
      recipientDeviceId: 'b',
      body: 'edited',
      outbound: true,
      state: DeliveryState.delivered,
      createdAt: DateTime.utc(2026),
      editedAt: DateTime.utc(2026, 1, 2),
    );
    expect(message.toJson().containsKey('editClock'), isFalse);
    expect(ChatMessage.fromJson(message.toJson()).editClock, isNull);
    final stamped = message.copyWith(editClock: '1767312000000|phone');
    expect(
      ChatMessage.fromJson(stamped.toJson()).editClock,
      '1767312000000|phone',
    );
    expect(
      stamped.copyWith(body: 'same revision').editClock,
      stamped.editClock,
    );
  });

  final original = ChatMessage(
    id: 'm',
    conversationId: 'c',
    senderDeviceId: 'a',
    recipientDeviceId: 'b',
    body: 'first edit',
    outbound: true,
    state: DeliveryState.delivered,
    createdAt: DateTime.utc(2026),
    editedAt: DateTime.utc(2026, 1, 2),
    editClock: '1767312000000|phone',
  );

  test('a plaintext archive omits the vault-only edit clock', () {
    final archive = LinkArchive(
      id: 'archive',
      createdAt: DateTime.utc(2026),
      contacts: const [],
      groups: const [],
      conversations: [
        ConversationRecord(
          id: 'c',
          kind: ConversationKind.direct,
          peerDeviceId: 'b',
          messages: [original],
        ),
      ],
    );
    final restored = LinkArchive.tryParse(archive.toJson())!;
    expect(
      restored.conversations.single.messages.single.editClock,
      original.editClock,
    );
    final exported = LinkArchive.tryParse(restored.toExportJson())!;
    final message = exported.conversations.single.messages.single;
    expect(message.body, original.body);
    expect(message.editedAt, original.editedAt);
    expect(message.editClock, isNull);
  });

  test('legacy sync messages neither carry nor supply local clocks', () {
    final wire = original.toJson(forSync: true);
    expect(wire, isNot(contains('editClock')));
    expect(wire['editedAt'], original.editedAt!.toIso8601String());
    final incoming = ChatMessage.fromJson(original.toJson(), forSync: true);
    expect(incoming.editClock, isNull);
    expect(incoming.editedAt, original.editedAt);
  });

  test('a later unstamped edit cannot inherit an old device tie-break', () {
    final later = DateTime.utc(2026, 1, 3);
    final edited = original.copyWith(body: 'second edit', editedAt: later);
    expect(edited.editClock, isNull);
    expect(edited.toJson(), isNot(contains('editClock')));
    expect(ChatMessage.fromJson(edited.toJson()).editedAt, later);
    expect(original.editClock, '1767312000000|phone');
  });

  test(
    'a different unstamped edit in the same millisecond clears its clock',
    () {
      final edited = original.copyWith(
        body: 'different',
        editedAt: original.editedAt,
      );
      expect(edited.editClock, isNull);
    },
  );

  test('the same instant keeps its clock across time zones', () {
    final copy = original.copyWith(editedAt: original.editedAt!.toLocal());
    expect(copy.editClock, original.editClock);
  });

  test('a new device stamp replaces the previous stamp on restart', () {
    final updated = original.copyWith(editClock: '1767312000000|tablet');
    final restored = ChatMessage.fromJson(updated.toJson());
    expect(restored.editClock, '1767312000000|tablet');
    expect(restored.body, original.body);
    expect(restored.editedAt, original.editedAt);
  });

  test('malformed or oversized metadata leaves the message readable', () {
    for (final bad in <Object?>[null, 7, [], 'x' * 201]) {
      final json = original.toJson()..['editClock'] = bad;
      final restored = ChatMessage.fromJson(json);
      expect(restored.editClock, isNull);
      expect(restored.body, original.body);
      expect(restored.editedAt, original.editedAt);
    }
  });
}
