part of 'messenger_controller_test.dart';

void registerMessengerControllerShard14() {
  group('Delta Chat', () {
    Future<void> until(bool Function() condition) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    test('Delta Chat: an invite, a verified chat with receipts, a group, '
        'and other mail left alone', () async {
      final server = await FakeMailServer.start();
      addTearDown(server.close);
      final relay = _FakeRelayClient();
      final aliceVault = _MemoryVaultStore();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        vaultStore: aliceVault,
        mailConnector: server.connect,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        mailConnector: server.connect,
      );
      addTearDown(bob.dispose);
      await expectLater(alice.enableDeltaChat(), throwsStateError);
      await alice.enableChatmailCarrier('chat.test');
      await bob.enableChatmailCarrier('chat.test');
      await alice.enableDeltaChat();
      await bob.enableDeltaChat();
      final aliceFp = alice.deltaFingerprint!;
      final bobFp = bob.deltaFingerprint!;
      final aliceMail = alice.emailCarrierConfig!.mail;

      // Someone's ordinary mail in the same inbox stays there.
      server.deliver(
        aliceMail,
        'From: <friend@example.org>\r\nTo: <$aliceMail>\r\n'
        'Subject: lunch?\r\nMessage-ID: <plain@example.org>\r\n\r\nat noon\r\n',
      );

      final chatKey = await bob.joinDeltaChat(alice.deltaInviteLink!);
      expect(chatKey, aliceFp);
      await until(
        () =>
            (alice.deltaChats.peers[bobFp]?.verified ?? false) &&
            (bob.deltaChats.peers[aliceFp]?.verified ?? false),
      );
      expect(alice.deltaChats.peers[bobFp]?.verified, isTrue);
      expect(bob.deltaChats.peers[aliceFp]?.verified, isTrue);

      await bob.sendDeltaMessage(aliceFp, 'Hello over Delta Chat');
      await until(
        () => alice.deltaChats.chats[bobFp]?.messages.isNotEmpty ?? false,
      );
      expect(
        alice.deltaChats.chats[bobFp]!.messages.single.text,
        'Hello over Delta Chat',
      );
      await alice.markDeltaChatRead(bobFp);
      await until(
        () =>
            bob.deltaChats.chats[aliceFp]?.messages.any(
              (message) =>
                  message.outgoing && message.state == DeltaMessageState.read,
            ) ??
            false,
      );
      expect(
        bob.deltaChats.chats[aliceFp]!.messages.single.state,
        DeltaMessageState.read,
      );

      final groupKey = await alice.createDeltaGroup('Team', [bobFp]);
      await until(() => bob.deltaChats.chats.containsKey(groupKey));
      await bob.sendDeltaMessage(groupKey, 'team hello');
      await until(
        () =>
            alice.deltaChats.chats[groupKey]?.messages.any(
              (message) => message.text == 'team hello',
            ) ??
            false,
      );
      expect(bob.deltaChats.chats[groupKey]!.name, 'Team');

      // Delta Chat mail was read and deleted; the ordinary mail was not.
      Iterable<FakeMail> kept() =>
          server.mailboxes[aliceMail]!.where((mail) => !mail.deleted);
      await until(() => kept().length == 1);
      final left = kept();
      expect(left, hasLength(1));
      expect(latin1.decode(left.single.raw), contains('lunch?'));

      // The key and the chats survive a restart.
      alice.dispose();
      final restarted = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        vaultStore: aliceVault,
        createIdentity: false,
        mailConnector: server.connect,
      );
      addTearDown(restarted.dispose);
      await until(() => restarted.deltaFingerprint != null);
      expect(restarted.deltaFingerprint, aliceFp);
      expect(restarted.deltaChats.chats[groupKey]?.members, [bobFp]);
      await bob.sendDeltaMessage(aliceFp, 'after restart');
      await until(
        () =>
            restarted.deltaChats.chats[bobFp]?.messages.any(
              (message) => message.text == 'after restart',
            ) ??
            false,
      );
    });
  });

  group('Meshtastic carrier', () {
    Future<void> settle(List<MessengerController> controllers) async {
      for (var round = 0; round < 6; round++) {
        for (final controller in controllers) {
          await controller.retryUnacknowledgedMessagesNow();
          await controller.pollNow();
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    Future<void> until(bool Function() condition) async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }

    test('two devices talk over a Meshtastic mesh', () async {
      final mesh = FakeMesh();
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        meshtasticConnector: (_) async => mesh.device(0xa11ce001),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        meshtasticConnector: (_) async => mesh.device(0xb0b00002),
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      // The real airtime budget (450 bytes a minute) would hold this
      // real-time test for minutes: give the radios a fast one.
      for (final controller in [alice, bob]) {
        controller.limiterBudgetForTesting = (_, budget) => LimiterBudget(
          name: budget.name,
          costInBytes: true,
          quota: 1000000,
          window: const Duration(seconds: 1),
        );
      }
      await _pairControllers(alice, bob);
      await alice.enableMeshtasticCarrier(
        link: MeshtasticLink.serial,
        host: '/dev/ttyACM0',
      );
      await bob.enableMeshtasticCarrier(
        link: MeshtasticLink.tcp,
        host: '192.168.1.40',
      );
      await until(
        () =>
            alice.contacts.single.carrierAddress(TransportKind.meshtastic) !=
                null &&
            bob.contacts.single.carrierAddress(TransportKind.meshtastic) !=
                null,
      );
      await settle([alice, bob]);
      expect(
        bob.contacts.single.carrierAddress(TransportKind.meshtastic),
        'a11ce001',
      );
      expect(alice.meshtasticCarrierConfig?.nodeNum, 0xa11ce001);

      relay.shouldFailStore = (_, _, _, _, _) => true;
      await bob.sendMessage(contact: bob.contacts.single, body: 'by mesh');
      final bobId = bob.identity!.deviceId;
      await until(
        () => alice.messagesFor(bobId).any((m) => m.body == 'by mesh'),
      );
      final received = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'by mesh');
      expect(received.route, MessageRoute.meshtastic);
      // Only Conest's port, and the radios' acknowledgements.
      expect(
        mesh.sent.every(
          (packet) =>
              packet.$3 == meshtasticConestPort ||
              packet.$3 == meshtasticRoutingPort,
        ),
        isTrue,
      );
    });

    test('Meshtastic app users chat directly and on channels', () async {
      final mesh = FakeMesh();
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        meshtasticConnector: (_) async => mesh.device(0xa11ce001),
      );
      addTearDown(alice.dispose);
      // Someone with the Meshtastic app on their phone and radio.
      final appUser = mesh.device(0xc0ffee03);
      await alice.enableMeshtasticCarrier(
        link: MeshtasticLink.serial,
        host: '/dev/ttyACM0',
      );
      await until(
        () =>
            alice.meshtasticChannel?.state == MeshtasticCarrierState.connected,
      );
      // Off by default: the apps' messages are left alone.
      mesh.inject(
        0xc0ffee03,
        0xa11ce001,
        meshtasticTextPort,
        utf8.encode('psst'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(alice.meshtasticChats.chats, isEmpty);

      await alice.setMeshtasticAppMessages(true);
      mesh.inject(
        0xc0ffee03,
        0xa11ce001,
        meshtasticTextPort,
        utf8.encode('hi from the app'),
        id: 5001,
      );
      mesh.inject(
        0xc0ffee03,
        MeshtasticRadio.broadcast,
        meshtasticTextPort,
        utf8.encode('hello channel'),
        id: 5002,
      );
      await until(() => alice.meshtasticChats.chats.length == 2);
      final direct = RadioChats.direct('c0ffee03');
      final primary = RadioChats.channel(0);
      expect(
        alice.meshtasticChats.chats[direct]!.single.text,
        'hi from the app',
      );
      expect(
        alice.meshtasticChats.chats[primary]!.single.text,
        'hello channel',
      );
      expect(alice.meshtasticChats.unread[direct], 1);

      await alice.sendMeshtasticMessage(direct, 'hi back');
      await until(
        () =>
            alice.meshtasticChats.chats[direct]!.last.state ==
            RadioMessageState.delivered,
      );
      expect(
        mesh.sent.any(
          (packet) =>
              packet.$1 == 0xa11ce001 &&
              packet.$2 == 0xc0ffee03 &&
              packet.$3 == meshtasticTextPort &&
              utf8.decode(packet.$4) == 'hi back',
        ),
        isTrue,
      );
      await alice.sendMeshtasticMessage(primary, 'hello all');
      await until(
        () => mesh.sent.any(
          (packet) =>
              packet.$2 == MeshtasticRadio.broadcast &&
              utf8.decode(packet.$4) == 'hello all',
        ),
      );
      expect(mesh.broadcastChannels.last, 0);
      expect(
        () => alice.sendMeshtasticMessage(direct, 'x' * 300),
        throwsArgumentError,
      );
      expect(appUser.nodeNum, 0xc0ffee03);
      // A direct message under both radios' keys is from that node; one
      // under the channel key could be from anyone.
      expect(alice.meshtasticChats.chats[direct]!.first.authentic, isTrue);
      mesh.inject(
        0xc0ffee03,
        0xa11ce001,
        meshtasticTextPort,
        utf8.encode('trust me'),
        id: 5003,
        pki: false,
      );
      await until(
        () => alice.meshtasticChats.chats[direct]!.any(
          (m) => m.text == 'trust me',
        ),
      );
      expect(
        alice.meshtasticChats.chats[direct]!
            .singleWhere((m) => m.text == 'trust me')
            .authentic,
        isFalse,
      );
      // Their radio could not read one (it has no key for us yet): not
      // shown as delivered.
      final far = await alice.startMeshtasticChat('!dead0004');
      await alice.sendMeshtasticMessage(far, 'are you there?');
      final second = alice.meshtasticChats.chats[far]!.last;
      mesh.inject(
        0xdead0004,
        0xa11ce001,
        meshtasticRoutingPort,
        [0x18, 35],
        id: 5004,
        requestId: int.parse(second.id),
      );
      await until(
        () =>
            alice.meshtasticChats.chats[far]!.last.state !=
            RadioMessageState.sent,
      );
      expect(
        alice.meshtasticChats.chats[far]!.last.state,
        RadioMessageState.failed,
      );
      // Saving the radio again keeps app messages on.
      await alice.enableMeshtasticCarrier(
        link: MeshtasticLink.serial,
        host: '/dev/ttyACM1',
      );
      expect(alice.meshtasticAppMessages, isTrue);
    });

    test('radio settings are checked', () async {
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        meshtasticConnector: (_) async => FakeMesh().device(1),
      );
      addTearDown(alice.dispose);
      for (final (link, host) in [
        (MeshtasticLink.serial, 'ttyACM0'),
        (MeshtasticLink.tcp, ''),
        (MeshtasticLink.tcp, 'a b'),
      ]) {
        await expectLater(
          alice.enableMeshtasticCarrier(link: link, host: host),
          throwsArgumentError,
        );
      }
      expect(alice.meshtasticCarrierConfig, isNull);
      expect(isValidMeshtasticAddress('ffffffff'), isFalse);
      expect(isValidMeshtasticAddress('a11ce001'), isTrue);
      expect(isValidMeshtasticAddress('A11CE001'), isFalse);
    });
  });

  group('MeshCore carrier', () {
    test('MeshCore ACKs confirm only unambiguous retained app messages', () async {
      final vault = _MemoryVaultStore();
      final original = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        vaultStore: vault,
      );
      original.dispose();
      final a = RadioChats.direct('aaaaaaaaaaaa');
      final b = RadioChats.direct('bbbbbbbbbbbb');
      RadioChatMessage row(int code, int n, {bool outgoing = true}) =>
          RadioChatMessage(
            id: 'ack:$code:$n',
            from: outgoing ? 'me' : 'peer',
            name: 'Radio',
            text: 'repeat',
            at: DateTime.utc(2026, 1, 1, 0, 0, 0, n),
            outgoing: outgoing,
          );
      final chats = const RadioChats()
          .add(a, row(1, 1))
          .add(b, row(1, 2))
          .add(a, row(2, 3))
          .markDelivered(a, 'ack:2:3')
          .add(a, row(2, 4))
          .add(a, row(3, 5))
          .add(b, row(3, 6, outgoing: false))
          .add(b, row(31, 7))
          .add(a, row(4, 8))
          .add(b, row(4, 9))
          .markDelivered(b, 'ack:4:9');
      vault._snapshot = vault._snapshot.copyWith(
        networkChats: {TransportKind.meshCore.name: chats.toJson()},
      );
      final radio = FakeMeshCoreMesh().radio(1);
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        vaultStore: vault,
        createIdentity: false,
        meshCoreConnector: (_) async => radio,
      );
      addTearDown(alice.dispose);
      await alice.enableMeshCoreCarrier(
        link: MeshCoreLink.serial,
        host: '/dev/ttyACM0',
      );
      final ack = alice.meshCoreChannel!.onAck!;
      final before = alice.meshCoreChats;
      expect(before.chats[a], hasLength(5));
      for (final code in [1, 2, 4, 1, 2, 999]) {
        ack(code);
        expect(alice.meshCoreChats, same(before), reason: 'ambiguous or unknown $code');
      }
      ack(3);
      final delivered = alice.meshCoreChats;
      expect(delivered.toJson(), chats.markDelivered(a, 'ack:3:5').toJson());
      ack(3);
      expect(alice.meshCoreChats, same(delivered));
    });

    test('MeshCore app users chat directly and on channels', () async {
      final mesh = FakeMeshCoreMesh();
      final aliceRadio = mesh.radio(1);
      final appRadio = mesh.radio(9);
      String hex(List<int> bytes) =>
          bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      // The radios heard each other's adverts.
      aliceRadio.contacts[hex(appRadio.publicKey.sublist(0, 6))] =
          appRadio.publicKey;
      aliceRadio.names[hex(appRadio.publicKey.sublist(0, 6))] = 'Dana';
      appRadio.contacts[hex(aliceRadio.publicKey.sublist(0, 6))] =
          aliceRadio.publicKey;
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        meshCoreConnector: (_) async => aliceRadio,
      );
      addTearDown(alice.dispose);
      await alice.enableMeshCoreCarrier(
        link: MeshCoreLink.serial,
        host: '/dev/ttyACM0',
      );
      Future<void> until(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      await until(
        () => alice.meshCoreChannel?.state == MeshCoreCarrierState.connected,
      );
      // Off by default.
      appRadio.writeAsApp(aliceRadio, 'psst');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(alice.meshCoreChats.chats, isEmpty);

      await alice.setMeshCoreAppMessages(true);
      appRadio.writeAsApp(aliceRadio, 'hi from the MeshCore app');
      appRadio.broadcastAsApp(0, 'Dana', 'hello public');
      await until(() => alice.meshCoreChats.chats.length == 2);
      final prefix = hex(appRadio.publicKey.sublist(0, 6));
      final direct = RadioChats.direct(prefix);
      final public = RadioChats.channel(0);
      expect(
        alice.meshCoreChats.chats[direct]!.single.text,
        'hi from the MeshCore app',
      );
      expect(alice.meshCoreChats.chats[public]!.single.name, 'Dana');
      expect(alice.meshCoreChats.chats[public]!.single.text, 'hello public');
      await alice.refreshMeshCoreContacts();
      expect(alice.meshCoreName(prefix), 'Dana');
      expect(alice.meshCoreNodes, {prefix: 'Dana'});

      await alice.sendMeshCoreMessage(direct, 'hi Dana');
      await until(
        () =>
            alice.meshCoreChats.chats[direct]!.last.state ==
            RadioMessageState.delivered,
      );
      expect(
        alice.meshCoreChats.chats[direct]!.last.state,
        RadioMessageState.delivered,
      );
      await alice.sendMeshCoreMessage(public, 'hello everyone');
      expect(aliceRadio.channelSent.last, (0, 'hello everyone'));
      expect(
        () => alice.sendMeshCoreMessage(direct, 'x' * 200),
        throwsArgumentError,
      );
    });

    for (final next in [
      'withdrawal',
      'echo',
      'capabilities',
      'clock correction',
    ]) {
      test('an older heartbeat still allows a refresh for $next', () async {
        final relay = _FakeRelayClient();
        final alice = await _createController(
          relayClient: relay,
          displayName: 'Alice',
        );
        final bob = await _createController(
          relayClient: relay,
          displayName: 'Bob',
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        await _pairControllers(alice, bob);

        final sender = CryptoService(identityProvider: () => alice.identity!);
        final target = alice.contacts.single;
        final invite = (await alice.buildInvite()).encodePayload();
        final at = DateTime.now().toUtc().add(const Duration(seconds: 10));
        var serial = 0;
        Future<void> receive(
          String kind,
          int offset,
          Map<String, Object> fields,
        ) async {
          final update = await sender.encryptPayloadEnvelope(
            kind: kind,
            messageId: 'update-${serial++}',
            conversationId: '${kind.replaceAll('_', '-')}-${target.deviceId}',
            senderAccountId: alice.identity!.accountId,
            senderDeviceId: alice.identity!.deviceId,
            recipientDeviceId: target.deviceId,
            contact: target,
            plaintext: jsonEncode({'invitePayload': invite, ...fields}),
            createdAt: at.add(Duration(seconds: offset)),
          );
          expect(
            await bob.processEnvelopesForTesting([
              update,
            ], failOnProcessingError: true),
            1,
          );
        }

        // The relay can deliver a new profile before an earlier heartbeat.
        await receive('contact_exchange', 0, {
          'exchangeVersion': 2,
          'carrierAddresses': {'nostr': 'direct'},
        });
        expect(
          bob.contacts.single.carrierAddress(TransportKind.nostr),
          'direct',
        );
        int refreshes() => bob.recentDebugLog
            .where(
              (line) =>
                  line.contains('has new routes; asking') ||
                  line.contains('updated; asking what it can do'),
            )
            .length;
        final before = refreshes();
        // The digest of an empty address list, also sent on withdrawal.
        final empty = await Sha256().hash(const []);
        final heartbeat = {
          'reason': 'heartbeat',
          'carrierDigest': base64Encode(empty.bytes.take(9).toList()),
        };
        await receive('route_update', -1, heartbeat);
        expect(refreshes(), before);
        final offset = switch (next) {
          'withdrawal' => 1,
          'clock correction' => -3600,
          _ => -2,
        };
        await receive('route_update', offset, {
          ...heartbeat,
          if (next == 'echo') 'probeId': 'our-probe',
          if (next == 'capabilities') 'capabilityDigest': 'changed',
        });
        expect(refreshes(), before + 1);
        await receive('route_update', 2, {
          ...heartbeat,
          'carrierDigest': 'another',
        });
        expect(refreshes(), before + 1, reason: 'keep the ordinary cooldown');
        if (next == 'withdrawal') {
          await receive('contact_exchange', 3, {
            'exchangeVersion': 2,
            'carrierAddresses': <String, String>{},
          });
          expect(
            bob.contacts.single.carrierAddress(TransportKind.nostr),
            isNull,
          );
        }
      });
    }

    test('two devices talk once their radios know each other', () async {
      final mesh = FakeMeshCoreMesh();
      final relay = _FakeRelayClient();
      final aliceRadio = mesh.radio(1);
      final bobRadio = mesh.radio(2);
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        meshCoreConnector: (_) async => aliceRadio,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        meshCoreConnector: (_) async => bobRadio,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      // The real airtime budget would hold this real-time test for minutes.
      for (final controller in [alice, bob]) {
        controller.limiterBudgetForTesting = (_, budget) => LimiterBudget(
          name: budget.name,
          costInBytes: true,
          quota: 1000000,
          window: const Duration(seconds: 1),
        );
      }
      await _pairControllers(alice, bob);
      await alice.enableMeshCoreCarrier(
        link: MeshCoreLink.serial,
        host: '/dev/ttyACM0',
      );
      await bob.enableMeshCoreCarrier(
        link: MeshCoreLink.serial,
        host: '/dev/ttyACM0',
      );
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while ((alice.contacts.single.carrierAddress(TransportKind.meshCore) ==
                  null ||
              bob.contacts.single.carrierAddress(TransportKind.meshCore) ==
                  null ||
              aliceRadio.contacts.isEmpty) &&
          DateTime.now().isBefore(deadline)) {
        await alice.pollNow();
        await bob.pollNow();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      // Each radio now lists the other device.
      expect(aliceRadio.contacts, hasLength(1));
      expect(alice.meshCoreCarrierConfig?.publicKeyHex, isNotNull);

      relay.shouldFailStore = (_, _, _, _, _) => true;
      await bob.sendMessage(contact: bob.contacts.single, body: 'by meshcore');
      final bobId = bob.identity!.deviceId;
      while (!alice.messagesFor(bobId).any((m) => m.body == 'by meshcore') &&
          DateTime.now().isBefore(deadline.add(const Duration(seconds: 20)))) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final received = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'by meshcore');
      expect(received.route, MessageRoute.meshCore);
      expect(mesh.refused, 0);
    });
  });
}
