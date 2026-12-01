import 'package:conest/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

ContactRecord _contact({
  List<ContactVerification> verifications = const [],
  DateTime? archivedByOwnDeviceAt,
  String? syncClock,
}) => ContactRecord(
  accountId: 'acct',
  deviceId: 'dev-bob',
  alias: 'Bob',
  displayName: 'Bob',
  bio: '',
  relayCapable: false,
  publicKeyBase64: 'pub',
  routeHints: const [],
  safetyNumber: '1234',
  trustedAt: DateTime.utc(2026),
  verifications: verifications,
  archivedByOwnDeviceAt: archivedByOwnDeviceAt,
  syncClock: syncClock,
);

VaultSnapshot _vault({
  List<DeletedMessage> deleted = const [],
  Map<String, int> marks = const {},
}) => VaultSnapshot(
  identity: null,
  contacts: const [],
  reachabilityRecords: const [],
  conversations: const [],
  groups: const [],
  seenEnvelopeIds: const [],
  deletedMessages: deleted,
  deletionWatermarks: marks,
);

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

  group('a contact', () {
    test('without marks or an archive reads and writes as before', () {
      final json = _contact().toJson();
      expect(json.containsKey('verifications'), isFalse);
      expect(json.containsKey('archivedByOwnDeviceAt'), isFalse);
      expect(json.containsKey('syncClock'), isFalse);
      final back = ContactRecord.fromJson(json);
      expect(back.verifications, isEmpty);
      expect(back.archivedByOwnDeviceAt, isNull);
      expect(back.isArchived, isFalse);
    });

    test('keeps who compared its keys, when another device archived it, '
        'and the clock', () {
      final contact = _contact(
        verifications: [
          ContactVerification(
            byDeviceId: 'dev-phone',
            keyHash: 'ABCD-1234',
            at: DateTime.utc(2026, 11, 8),
          ),
        ],
        archivedByOwnDeviceAt: DateTime.utc(2026, 11, 9),
        syncClock: '1000|dev-phone',
      );
      final back = ContactRecord.fromJson(contact.toJson());
      expect(back.verifications.single.byDeviceId, 'dev-phone');
      expect(back.verifications.single.keyHash, 'ABCD-1234');
      expect(back.archivedByOwnDeviceAt, DateTime.utc(2026, 11, 9));
      expect(back.syncClock, '1000|dev-phone');
      // Archived by another device of the account: out of the lists, kept.
      expect(back.isArchived, isTrue);
      expect(back.copyWith(clearArchivedByOwnDevice: true).isArchived, isFalse);
    });

    test('a mark that is not one, or too many of them, are not taken', () {
      final json = _contact().toJson()
        ..['verifications'] = [
          {'by': 'dev-a', 'keys': 'K', 'at': '2026-11-08T00:00:00Z'},
          {'by': '', 'keys': 'K', 'at': '2026-11-08T00:00:00Z'},
          {'by': 'dev-b', 'keys': 'K', 'at': 'yesterday'},
          'junk',
          for (var i = 0; i < 20; i++)
            {'by': 'dev-$i', 'keys': 'K', 'at': '2026-11-08T00:00:00Z'},
        ];
      final back = ContactRecord.fromJson(json);
      expect(back.verifications.length, lessThanOrEqualTo(8));
      expect(back.verifications.first.byDeviceId, 'dev-a');
      expect(
        back.verifications.every((mark) => mark.byDeviceId.isNotEmpty),
        isTrue,
      );
    });
  });

  group('deleted messages in the vault', () {
    test('none are written when there are none', () {
      final json = _vault().toJson();
      expect(json.containsKey('deletedMessages'), isFalse);
      expect(json.containsKey('deletionWatermarks'), isFalse);
    });

    test('they and the watermarks round-trip', () {
      final back = VaultSnapshot.fromJson(
        _vault(
          deleted: const [
            DeletedMessage(
              id: 'm1',
              chat: 'dev-bob',
              createdAtMs: 1000,
              kind: DeletedMessage.hiddenKind,
              atMs: 2000,
            ),
            DeletedMessage(
              id: 'm2',
              chat: 'saved',
              createdAtMs: 1500,
              kind: DeletedMessage.deletedKind,
              atMs: 2500,
            ),
          ],
          marks: const {'dev-bob': 900},
        ).toJson(),
      );
      expect(back.deletedMessages.map((d) => d.id), ['m1', 'm2']);
      expect(back.deletedMessages.last.kind, DeletedMessage.deletedKind);
      expect(back.deletionWatermarks, {'dev-bob': 900});
    });

    test('entries that are not right are skipped, and the list is bounded', () {
      final json = _vault().toJson()
        ..['deletedMessages'] = [
          {
            'id': 'ok',
            'chat': 'saved',
            'created': 1,
            'kind': 'hidden',
            'at': 2,
          },
          {'id': 'x', 'chat': 'saved', 'created': 1, 'kind': 'erased', 'at': 2},
          {'id': '', 'chat': 'saved', 'created': 1, 'kind': 'hidden', 'at': 2},
          {'id': 'y', 'chat': 'saved', 'created': 'soon', 'kind': 'hidden'},
          for (var i = 0; i < 5000; i++)
            {
              'id': 'm$i',
              'chat': 'saved',
              'created': i,
              'kind': 'hidden',
              'at': i,
            },
        ]
        ..['deletionWatermarks'] = {'a': 5, 'b': 'late'};
      final back = VaultSnapshot.fromJson(json);
      expect(back.deletedMessages.first.id, 'ok');
      expect(
        back.deletedMessages.length,
        lessThanOrEqualTo(DeletedMessage.maxEntries),
      );
      expect(back.deletionWatermarks, {'a': 5});
    });
  });
}
