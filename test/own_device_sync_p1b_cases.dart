part of 'messenger_controller_test.dart';

/// Own-device sync, phase P1 (M33): edits, reactions and deletes made on one
/// device shown on the others, contacts shared and archived (never erased),
/// and the verified mark worked out from the devices that are still the
/// account's.
typedef _P1bSetup = ({
  MessengerController alice,
  MessengerController bob,
  MessengerController phone,
  _InProcessIrohNetwork network,
  _FakeRelayClient relay,
  void Function(Duration) advance,
  Future<void> Function() pollAll,
  Future<MessengerController> Function(String) person,
});

void _ownDeviceSyncP1bControllerTests() {
  group('own devices share changes, contacts and verified (M33 P1)', () {
    /// Alice (the laptop), her phone, and Bob, a contact of the account;
    /// [person] makes another controller on the same networks.
    Future<_P1bSetup> linked({bool phoneV2 = true}) async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      var now = DateTime.now().toUtc();
      final all = <MessengerController>[];
      Future<MessengerController> make(String name, bool v2) async {
        final controller = await _createController(
          relayClient: relay,
          displayName: name,
          transportRegistryFactory: network.registry,
          nowProvider: () => now,
        );
        controller.ownDeviceSyncV2ForTesting = v2;
        addTearDown(controller.dispose);
        all.add(controller);
        return controller;
      }

      final alice = await make('Alice', true);
      final bob = await make('Bob', false);
      final phone = await make('Phone', phoneV2);
      Future<void> pollAll() async {
        for (final c in all) {
          unawaited(c.pollNow());
        }
      }

      await _pairControllers(alice, bob);
      final qr = await phone.startLinkAsNewDevice();
      await alice.startLinkFromQrCode(qr);
      await _waitForIroh(
        () => phone.linkCode != null && alice.linkCode != null,
      );
      await phone.confirmLinkCode();
      await alice.confirmLinkCode();
      final phoneId = phone.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(pollAll());
        return phone.linkState == LinkState.linked &&
            alice.ownDevices.any((d) => d.deviceId == phoneId) &&
            bob.linkedDevicesOf(alice.identity!.deviceId).isNotEmpty;
      }, reason: 'the phone was not linked');
      await _waitForIroh(
        () {
          unawaited(pollAll());
          final one = alice.ownDevices.single.featureCapabilities;
          final two = phone.ownDevices.single.featureCapabilities;
          return one.contains(ApplicationCapability.multiSourceTransferV1) &&
              two.contains(ApplicationCapability.multiSourceTransferV1) &&
              one.contains(ApplicationCapability.ownDeviceSyncV2) == phoneV2 &&
              two.contains(ApplicationCapability.ownDeviceSyncV2);
        },
        reason: 'the devices did not learn what each understands',
        timeout: const Duration(seconds: 30),
      );
      return (
        alice: alice,
        bob: bob,
        phone: phone,
        network: network,
        relay: relay,
        advance: (Duration by) => now = now.add(by),
        pollAll: pollAll,
        person: (name) => make(name, false),
      );
    }

    Future<void> pump(
      Future<void> Function() pollAll, {
      int rounds = 12,
    }) async {
      for (var i = 0; i < rounds; i++) {
        await pollAll();
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }

    /// A message Alice wrote to Bob that the phone shows too.
    Future<ChatMessage> shared(_P1bSetup f, String body) async {
      final bobId = f.bob.identity!.deviceId;
      await f.alice.sendMessage(contact: f.alice.contacts.single, body: body);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.messagesFor(bobId).any((m) => m.body == body);
      }, reason: 'the phone did not show "$body"');
      return f.alice.messagesFor(bobId).firstWhere((m) => m.body == body);
    }

    // ---- edits, reactions, deletes -----------------------------------

    test('an edit made on one device shows on the other, and only the '
        'later edit wins', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final message = await shared(f, 'first');
      f.advance(const Duration(seconds: 5));
      await f.alice.editMessage(
        contact: f.alice.contacts.single,
        messageId: message.id,
        body: 'second',
      );
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.messagesFor(bobId).any((m) => m.body == 'second');
      }, reason: 'the edit did not reach the phone');
      // An older edit that arrives late changes nothing.
      await f.alice.sendAccountSyncForTesting(f.phone.identity!.deviceId, {
        'type': 'mut',
        'op': 'edit',
        'chat': bobId,
        'id': message.id,
        'body': 'stale',
        'at': DateTime.now().toUtc().millisecondsSinceEpoch - 3600 * 1000,
      });
      await pump(f.pollAll);
      expect(f.phone.messagesFor(bobId).any((m) => m.body == 'second'), isTrue);
    });

    test('what a contact wrote is never rewritten by another device', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      await f.bob.sendMessage(contact: f.bob.contacts.single, body: 'from Bob');
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.messagesFor(bobId).any((m) => m.body == 'from Bob');
      }, reason: 'the phone did not get Bob\'s message');
      final theirs = f.phone
          .messagesFor(bobId)
          .firstWhere((m) => m.body == 'from Bob');
      await f.alice.sendAccountSyncForTesting(f.phone.identity!.deviceId, {
        'type': 'mut',
        'op': 'edit',
        'chat': bobId,
        'id': theirs.id,
        'body': 'forged',
        'at': DateTime.now().toUtc().millisecondsSinceEpoch,
      });
      await pump(f.pollAll);
      expect(
        f.phone.messagesFor(bobId).any((m) => m.body == 'forged'),
        isFalse,
      );
      expect(
        f.phone.messagesFor(bobId).any((m) => m.body == 'from Bob'),
        isTrue,
      );
    });

    test('a reaction taken off on one device goes from every device', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final aliceId = f.alice.identity!.deviceId;
      final message = await shared(f, 'react to me');
      await f.alice.toggleMessageReaction(
        contact: f.alice.contacts.single,
        messageId: message.id,
        emoji: '👍',
      );
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone
                .messagesFor(bobId)
                .firstWhere((m) => m.id == message.id)
                .reactions['👍']
                ?.contains(aliceId) ==
            true;
      }, reason: 'the reaction did not show on the phone');
      // Tapped again on the phone: the laptop's reaction is the user's too.
      await f.phone.toggleMessageReaction(
        contact: f.phone.contacts.single,
        messageId: message.id,
        emoji: '👍',
      );
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return (f.alice
                    .messagesFor(bobId)
                    .firstWhere((m) => m.id == message.id)
                    .reactions['👍'] ??
                const <String>{})
            .isEmpty;
      }, reason: 'the laptop kept its reaction');
      expect(
        (f.phone
                    .messagesFor(bobId)
                    .firstWhere((m) => m.id == message.id)
                    .reactions['👍'] ??
                const <String>{})
            .isEmpty,
        isTrue,
      );
    });

    test('delete on all devices removes it on the others; on this device '
        'only leaves them', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final everywhere = await shared(f, 'everywhere');
      final here = await shared(f, 'only here');
      await f.alice.deleteMessage(
        contact: f.alice.contacts.single,
        messageId: here.id,
      );
      await f.alice.deleteMessage(
        contact: f.alice.contacts.single,
        messageId: everywhere.id,
        allMyDevices: true,
      );
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return !f.phone.messagesFor(bobId).any((m) => m.id == everywhere.id);
      }, reason: 'the delete on all devices did not reach the phone');
      expect(
        f.phone.messagesFor(bobId).any((m) => m.id == here.id),
        isTrue,
        reason: 'a delete on one device went to the others',
      );
      expect(f.alice.deletedMessageCountForTesting, 2);
    });

    test('what the user deleted does not come back from another device, '
        'also after a restart', () async {
      final f = await linked();
      final aliceId = f.alice.identity!.deviceId;
      final bobId = f.bob.identity!.deviceId;
      final message = await shared(f, 'gone');
      await f.alice.deleteMessage(
        contact: f.alice.contacts.single,
        messageId: message.id,
      );
      // As a restart leaves it: only what is in the vault is remembered.
      f.alice.restartDeletedIdsForTesting();
      f.alice.forgetHistoryAsksForTesting();
      f.alice.askHistoryForTesting(f.phone.identity!.deviceId);
      await pump(f.pollAll, rounds: 30);
      expect(
        f.alice.messagesFor(bobId).any((m) => m.id == message.id),
        isFalse,
        reason: 'the deleted message came back from the phone\'s history',
      );
      expect(aliceId, isNotEmpty);
    });

    test('the digests of two devices agree when one deleted a message the '
        'other holds', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final message = await shared(f, 'held there');
      await f.alice.deleteMessage(
        contact: f.alice.contacts.single,
        messageId: message.id,
      );
      expect(
        f.alice.chatDigestsForTesting()[bobId],
        f.phone.chatDigestsForTesting()[bobId],
        reason: 'one deleted message makes the two differ for good',
      );
    });

    test('a delete on all devices that was lost is told again with the '
        'status', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final message = await shared(f, 'lost delete');
      f.alice.deleteForAllWithoutTellingForTesting(bobId, message.id);
      expect(f.phone.messagesFor(bobId).any((m) => m.id == message.id), isTrue);
      f.alice.sendSyncStatusForTesting(f.phone.identity!.deviceId);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return !f.phone.messagesFor(bobId).any((m) => m.id == message.id);
      }, reason: 'the lost delete was never told again');
    });

    test(
      'deletes from another device past the caps wait for the user',
      () async {
        final f = await linked();
        final aliceId = f.alice.identity!.deviceId;
        final saved = f.alice.savedMessagesContact!;
        final ids = <String>[];
        for (var i = 0; i < 55; i++) {
          await f.alice.sendMessage(contact: saved, body: 'note $i');
        }
        for (final m in f.alice.messagesFor(aliceId)) {
          if (m.body.startsWith('note ')) ids.add(m.id);
        }
        expect(ids, hasLength(55));
        for (final id in ids) {
          await f.phone.sendAccountSyncForTesting(aliceId, {
            'type': 'mut',
            'op': 'del',
            'chat': 'saved',
            'id': id,
            'created': DateTime.now().toUtc().millisecondsSinceEpoch,
          });
        }
        await _waitForIroh(() {
          unawaited(f.pollAll());
          return f.alice.parkedDeleteCount >= 5;
        }, reason: 'the deletes past the cap were not kept for the user');
        expect(
          f.alice.messagesFor(aliceId).where((m) => m.body.startsWith('note ')),
          hasLength(5),
          reason: 'more than 50 deletes an hour were applied',
        );
        await f.alice.applyParkedDeletes();
        expect(f.alice.parkedDeleteCount, 0);
        expect(
          f.alice.messagesFor(aliceId).where((m) => m.body.startsWith('note ')),
          isEmpty,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('deleted messages are kept within a bound, and a watermark stands '
        'for the ones that went', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final created = DateTime.utc(2026, 1, 1);
      ChatMessage message(int i) => ChatMessage(
        id: 'm$i',
        conversationId: 'c',
        senderDeviceId: bobId,
        recipientDeviceId: 'r',
        body: '',
        outbound: false,
        state: DeliveryState.delivered,
        createdAt: created.add(Duration(minutes: i)),
      );
      for (var i = 0; i < 4100; i++) {
        f.alice.recordDeletedForTesting(bobId, message(i), 'hidden');
      }
      expect(f.alice.deletedMessageCountForTesting, 4096);
      // The first four went; the chat's watermark is the newest of them.
      expect(
        f.alice.deletionWatermarksForTesting[bobId],
        message(3).createdAt.millisecondsSinceEpoch,
      );
      expect(f.alice.deletedIdKnownForTesting('m3'), isFalse);
      expect(f.alice.deletedIdKnownForTesting('m4099'), isTrue);
    });

    test(
      'a flood of a contact\'s deletes does not push out the user\'s own',
      () async {
        final f = await linked();
        final bobId = f.bob.identity!.deviceId;
        final mine = await shared(f, 'mine to keep deleted');
        await f.alice.deleteMessage(
          contact: f.alice.contacts.single,
          messageId: mine.id,
        );
        for (var i = 0; i < 17000; i++) {
          f.alice.addDeletedIdForTesting('theirs-$i');
        }
        f.alice.trimDeletedIdsForTesting();
        expect(f.alice.deletedIdKnownForTesting(mine.id), isTrue);
        expect(f.alice.deletedIdCountForTesting, lessThanOrEqualTo(16384));
        expect(bobId, isNotEmpty);
      },
    );

    // ---- contacts ----------------------------------------------------

    test('a contact added on one device shows on the other, a removal '
        'archives it there and keeps its chat', () async {
      final f = await linked();
      final carol = await f.person('Carol');
      await _pairControllers(f.alice, carol);
      final carolId = carol.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(carolId) != null;
      }, reason: 'the new contact did not reach the phone');
      final there = f.phone.contactByDeviceId(carolId)!;
      expect(there.alias, 'Carol');
      expect(there.publicKeyBase64, carol.identity!.publicKeyBase64);
      expect(there.isArchived, isFalse);
      // The phone's chat with her has a message from before the removal.
      f.advance(const Duration(seconds: 5));
      await f.alice.removeContact(carolId);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(carolId)?.isArchived == true;
      }, reason: 'the removal did not reach the phone');
      final archived = f.phone.contactByDeviceId(carolId)!;
      expect(
        archived.archivedByOwnDeviceAt,
        isNotNull,
        reason: 'archived, not erased',
      );
      expect(
        f.phone.conversationsForTesting.any((c) => c.peerDeviceId == carolId),
        isTrue,
        reason: 'the chat was erased with the contact',
      );
    });

    test('a contact removed here stays removed when another device says '
        'it again', () async {
      final f = await linked();
      final carol = await f.person('Carol');
      await _pairControllers(f.alice, carol);
      final carolId = carol.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(carolId) != null;
      }, reason: 'the new contact did not reach the phone');
      f.advance(const Duration(seconds: 5));
      // (The notice of the removal is lost on the way: the laptop never
      // hears it, and says what it has when the status comes.)
      f.phone.forgetContactSyncStateForTesting();
      await f.phone.removeContact(carolId, notifyPeer: false);
      f.advance(const Duration(seconds: 5));
      // The laptop tells the phone about its contacts again (a status).
      f.alice.sendSyncStatusForTesting(f.phone.identity!.deviceId);
      f.phone.sendSyncStatusForTesting(f.alice.identity!.deviceId);
      await pump(f.pollAll, rounds: 25);
      expect(
        f.phone.contactByDeviceId(carolId),
        isNull,
        reason: 'a contact removed here came back',
      );
    });

    test('other keys for a contact than the ones known are flagged, never '
        'taken over', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final aliceId = f.alice.identity!.deviceId;
      final known = f.phone.contactByDeviceId(bobId)!;
      await f.alice.sendAccountSyncForTesting(f.phone.identity!.deviceId, {
        'type': 'contact',
        'items': [
          {
            'clock':
                '${DateTime.now().toUtc().millisecondsSinceEpoch}|$aliceId',
            'c': {
              'deviceId': bobId,
              'accountId': known.accountId,
              'alias': 'Bob',
              'displayName': 'Bob',
              'publicKey': base64Encode(List<int>.filled(32, 7)),
            },
          },
        ],
      });
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(bobId)!.accountKeysDiffer;
      }, reason: 'other keys were not flagged');
      expect(
        f.phone.contactByDeviceId(bobId)!.publicKeyBase64,
        known.publicKeyBase64,
        reason: 'the keys were replaced',
      );
    });

    test('a contact whose event was lost reaches the other device with the '
        'status', () async {
      final f = await linked();
      final carol = await f.person('Carol');
      await _pairControllers(f.alice, carol);
      final carolId = carol.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(carolId) != null;
      }, reason: 'the new contact did not reach the phone');
      // A second contact.
      final dave = await f.person('Dave');
      await _pairControllers(f.alice, dave);
      final daveId = dave.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(daveId) != null;
      }, reason: 'the second contact did not reach the phone');
      // Then the phone loses it without a word, as a lost event leaves it.
      f.phone.dropContactForTesting(daveId);
      f.alice.sendSyncStatusForTesting(f.phone.identity!.deviceId);
      f.phone.sendSyncStatusForTesting(f.alice.identity!.deviceId);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.contactByDeviceId(daveId) != null;
      }, reason: 'the lost contact was never repaired');
    });

    test(
      'a device that wants no contacts is sent none and takes none',
      () async {
        final f = await linked();
        final phoneId = f.phone.identity!.deviceId;
        final independent = OwnDeviceSyncPrefs.forMode(
          OwnDeviceSyncMode.independent,
        );
        await f.phone.setOwnDeviceSyncPrefs(independent);
        await _waitForIroh(() {
          unawaited(f.pollAll());
          return f.alice.ownDevicePrefsOfForTesting(phoneId) == independent;
        }, reason: 'the laptop was not told');
        final carol = await f.person('Carol');
        await _pairControllers(f.alice, carol);
        await pump(f.pollAll, rounds: 20);
        expect(f.phone.contactByDeviceId(carol.identity!.deviceId), isNull);
      },
    );

    test('a device that does not understand the P1 events is told no '
        'contacts', () async {
      final f = await linked(phoneV2: false);
      final carol = await f.person('Carol');
      await _pairControllers(f.alice, carol);
      await pump(f.pollAll, rounds: 20);
      expect(
        f.phone.contactByDeviceId(carol.identity!.deviceId),
        isNull,
        reason: 'an older build was sent an event it does not know',
      );
    });

    // ---- verified ----------------------------------------------------

    test('a contact one device verified counts as verified on the other, '
        'with the device named', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      expect(f.phone.isContactVerified(bobId), isFalse);
      await f.alice.markContactVerified(bobId);
      expect(f.alice.isContactVerified(bobId), isTrue);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.phone.isContactVerified(bobId);
      }, reason: 'the mark did not reach the phone');
      expect(f.phone.contactVerifiedOn(bobId), isNotEmpty);
      expect(f.alice.contactVerifiedOn(bobId), ['This device']);
    });

    test('a device that is removed from the account takes its marks with '
        'it, on every device at once', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      await f.phone.markContactVerified(bobId);
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.alice.isContactVerified(bobId);
      }, reason: 'the phone\'s mark did not reach the laptop');
      await f.alice.revokeAccountDevice(f.phone.identity!.deviceId);
      expect(
        f.alice.isContactVerified(bobId),
        isFalse,
        reason: 'a removed device left the contact marked verified',
      );
    });

    test(
      'a change of the contact\'s keys clears the mark everywhere',
      () async {
        final f = await linked();
        final bobId = f.bob.identity!.deviceId;
        await f.alice.markContactVerified(bobId);
        await _waitForIroh(() {
          unawaited(f.pollAll());
          return f.phone.isContactVerified(bobId);
        }, reason: 'the mark did not reach the phone');
        f.alice.changeContactKeysForTesting(bobId);
        f.phone.changeContactKeysForTesting(bobId);
        expect(f.alice.isContactVerified(bobId), isFalse);
        expect(f.phone.isContactVerified(bobId), isFalse);
      },
    );

    test('a device says only its own marks, and only for the keys the '
        'contact has now', () async {
      final f = await linked();
      final bobId = f.bob.identity!.deviceId;
      final aliceId = f.alice.identity!.deviceId;
      final phoneId = f.phone.identity!.deviceId;
      final keys = f.alice.contactKeyHashForTesting(bobId);
      // Stale keys: not kept.
      await f.phone.sendAccountSyncForTesting(aliceId, {
        'type': 'verify',
        'items': [
          {'c': bobId, 'k': 'OLD-KEYS', 'on': true},
        ],
      });
      await pump(f.pollAll);
      expect(f.alice.isContactVerified(bobId), isFalse);
      expect(
        f.alice.contactByDeviceId(bobId)!.verifications,
        isEmpty,
        reason: 'a mark for other keys was kept',
      );
      // Current keys: kept under the phone's own id, not the laptop's.
      await f.phone.sendAccountSyncForTesting(aliceId, {
        'type': 'verify',
        'items': [
          {'c': bobId, 'k': keys, 'on': true},
        ],
      });
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.alice.isContactVerified(bobId);
      }, reason: 'the phone\'s mark was not kept');
      expect(
        f.alice
            .contactByDeviceId(bobId)!
            .verifications
            .map((mark) => mark.byDeviceId),
        [phoneId],
      );
      // The phone takes its mark back; the laptop's own would stay.
      await f.alice.markContactVerified(bobId);
      await f.phone.sendAccountSyncForTesting(aliceId, {
        'type': 'verify',
        'items': [
          {'c': bobId, 'k': keys, 'on': false},
        ],
      });
      await _waitForIroh(() {
        unawaited(f.pollAll());
        return f.alice.contactByDeviceId(bobId)!.verifications.length == 1;
      }, reason: 'the phone\'s mark was not taken back');
      expect(f.alice.contactVerifiedOn(bobId), ['This device']);
    });
  });
}
