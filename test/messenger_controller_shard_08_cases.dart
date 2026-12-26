part of 'messenger_controller_test.dart';

class _StoredPeerNode extends _FakeLocalRelayNode {
  @override
  String? storingPeer;

  void receive(String peer, RelayEnvelope envelope) {
    storingPeer = peer;
    try {
      onEnvelopeStored!(envelope.recipientDeviceId, envelope);
    } finally {
      storingPeer = null;
    }
  }
}

void registerMessengerControllerShard08() {
  for (final lanOnly in [true, false]) {
    test('local store applies actual ingress policy with LAN only $lanOnly', () async {
      final node = _StoredPeerNode();
      final relay = _FakeRelayClient(
        shouldBlackholeStore: (_, _, _, _, e) => e.kind == 'direct_message',
      );
      final alice = await _createController(relayClient: relay, displayName: 'Alice');
      final bob = await _createController(
        relayClient: relay, displayName: 'Bob', localRelayNode: node,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      await bob.updateGlobalConnectivity(bob.identity!.connectivity.copyWith(
        lanEnabled: lanOnly, onlineEnabled: !lanOnly,
      ));
      Future<RelayEnvelope> send(String body) async {
        await alice.sendMessage(contact: alice.contacts.single, body: body);
        final id = alice.messagesFor(bob.identity!.deviceId)
            .singleWhere((m) => m.body == body).id;
        return relay.storedEnvelopes.firstWhere((e) => e.messageId == id);
      }
      final blocked = await send('disabled ingress');
      final allowed = await send('enabled ingress');
      // Both encrypted envelopes were sent identically. Only the transport
      // socket that submitted them to the receiving node is different.
      const local = '192.168.10.3';
      const remote = '203.0.113.7';
      if (lanOnly) {
        // A poll can't prove LAN origin. It consumes the disabled copy's
        // lease without blocking the later authenticated socket arrival.
        relay.strictLeases = true;
        final receiver = bob.identity!.deviceId;
        (relay._rows[receiver] ??= []).add(_LeasedRow(blocked));
        await bob.pollNow();
        expect(relay._rows[receiver]!.where((row) => row.envelope == blocked), isEmpty);
        expect(relay.leasedBatches.expand((b) => b).where((e) => e == blocked), hasLength(1));
      }
      node.receive(lanOnly ? remote : local, blocked);
      node.receive(lanOnly ? local : remote, allowed);
      List<ChatMessage> inbox() => bob.messagesFor(alice.identity!.deviceId);
      await _waitForIroh(() => inbox().any((m) => m.id == allowed.messageId));
      await bob.settleReceiptsForTesting();
      expect(inbox().any((m) => m.id == blocked.messageId), isFalse);
      expect(
        inbox().singleWhere((m) => m.id == allowed.messageId).route,
        lanOnly ? MessageRoute.lanDirect : MessageRoute.internetDirect,
      );
      expect(relay.storedEnvelopes.any((e) => e.acknowledgedMessageId == blocked.messageId), isFalse);
      // The discarded copy cannot retire a permitted retry with the same
      // ID. A later allowed arrival still has to authenticate normally.
      node.receive(lanOnly ? local : remote, blocked);
      await _waitForIroh(() => inbox().any((m) => m.id == blocked.messageId));
      await bob.settleReceiptsForTesting();
      expect(inbox().singleWhere((m) => m.id == blocked.messageId).route,
          lanOnly ? MessageRoute.lanDirect : MessageRoute.internetDirect);
      expect(relay.storedEnvelopes.any((e) => e.acknowledgedMessageId == blocked.messageId), isTrue);
    });
  }

  test('duplicate membership is answered only on permitted ingress', () async {
    final node = _StoredPeerNode();
    final relay = _FakeRelayClient(
      shouldBlackholeStore: (_, _, _, _, e) => e.kind == 'group_membership',
    );
    final alice = await _createController(relayClient: relay, displayName: 'Alice');
    final bob = await _createController(
      relayClient: relay, displayName: 'Bob', localRelayNode: node,
    );
    addTearDown(alice.dispose);
    addTearDown(bob.dispose);
    await _pairControllers(alice, bob);
    await alice.createGroup(title: 'G', members: alice.contacts);
    final update = relay.storedEnvelopes.firstWhere(
      (e) => e.kind == 'group_membership' && e.recipientDeviceId == bob.identity!.deviceId,
    );
    int acks() => relay.storedEnvelopes
        .where((e) => e.kind == 'group_membership_ack')
        .map((e) => e.messageId).toSet().length;
    await bob.processEnvelopesForTesting([update]);
    await _waitForIroh(() => acks() > 0);
    final before = acks();
    await bob.updateGlobalConnectivity(bob.identity!.connectivity.copyWith(
      lanEnabled: true, onlineEnabled: false,
    ));
    await bob.processEnvelopesForTesting([update]);
    expect(acks(), before);
    node.receive('192.168.10.3', update);
    await _waitForIroh(() => acks() > before);
  });

  test('receipt timing survives trace upgrades and legacy records stay unmeasured', () {
    final now = DateTime.utc(2026);
    final legacy = RouteTrace.fromJson({'route': 'lanDirect', 'mark': 'confirmed', 'at': now.toIso8601String()})!;
    expect(legacy.observedAt, isNull);
    expect(legacy.receiptDeviceId, isNull);
    final message = ChatMessage(id: 'm', conversationId: 'peer', senderDeviceId: 'self',
      recipientDeviceId: 'peer', body: 'x', outbound: true, state: DeliveryState.local, createdAt: now,
      routeTrace: [RouteTrace(route: MessageRoute.lanDirect, mark: MessageRouteMark.sent, at: now)]);
    expect(debugRouteTraceForTesting(legacy, message).containsKey('senderReceiptMs'), isFalse);
    final observation = now.add(const Duration(seconds: 1));
    final upgraded = message.tracedWith(RouteTrace(route: MessageRoute.lanDirect,
      mark: MessageRouteMark.confirmed, at: now, signedAt: now,
      observedAt: observation, receiptDeviceId: 'peer')).single;
    expect(upgraded.observedAt, observation);
    expect(upgraded.receiptDeviceId, 'peer');
    final withBytes = message.copyWith(routeTrace: [upgraded]).tracedWith(
      RouteTrace(route: MessageRoute.lanDirect, mark: MessageRouteMark.confirmed, at: now, bytes: 42)).single;
    expect(withBytes.observedAt, observation);
    expect(withBytes.signedAt, now);
    expect(withBytes.receiptDeviceId, 'peer');
  });

  test('receipt timing preserves signed clock and sender observation for direct and group', () async {
    final senderTime = DateTime.utc(2026, 10, 13, 12);
    final receiverTime = senderTime.add(const Duration(seconds: 10));
    final network = _InProcessIrohNetwork();
    final relay = _FakeRelayClient();
    final alice = await _createController(relayClient: relay, displayName: 'Alice',
      transportRegistryFactory: network.registry, nowProvider: () => senderTime);
    final bob = await _createController(relayClient: relay, displayName: 'Bob',
      transportRegistryFactory: network.registry, nowProvider: () => receiverTime);
    addTearDown(alice.dispose);
    addTearDown(bob.dispose);
    await _pairControllers(alice, bob);
    final peerId = bob.identity!.deviceId;
    await alice.sendMessage(contact: alice.contacts.single, body: 'direct timestamp');
    final group = await alice.createGroup(title: 'Timing', members: alice.contacts);
    await bob.pollNow();
    await alice.sendGroupMessage(groupId: group.groupId, body: 'group timestamp');
    Iterable<RouteTrace> confirmed(ChatMessage message) => message.routeTrace.where(
      (trace) => trace.mark == MessageRouteMark.confirmed && trace.observedAt != null);
    await _waitForIroh(() {
      unawaited(bob.pollNow());
      unawaited(alice.pollNow());
      final direct = alice.messagesFor(peerId).where((m) => m.body == 'direct timestamp').firstOrNull;
      final grouped = alice.messagesForGroup(group.groupId).where((m) => m.body == 'group timestamp').firstOrNull;
      return direct != null && grouped != null && confirmed(direct).isNotEmpty && confirmed(grouped).isNotEmpty;
    }, reason: 'receipt traces were not observed');
    final direct = alice.messagesFor(peerId).singleWhere((m) => m.body == 'direct timestamp');
    final grouped = alice.messagesForGroup(group.groupId).singleWhere((m) => m.body == 'group timestamp');
    for (final (message, expectedPeer) in [(direct, null), (grouped, peerId)]) {
      final trace = confirmed(message).first;
      expect(trace.deviceId, expectedPeer);
      expect(trace.receiptDeviceId, peerId);
      final report = debugRouteTraceForTesting(trace, message);
      expect(report['device'], peerId);
      expect(report['signedReceiptAt'], receiverTime.toIso8601String());
      expect(report['senderReceiptMs'], 0);
      expect(trace.signedAt, receiverTime);
      expect(trace.observedAt, senderTime);
      expect(trace.at, senderTime); // Existing future-time clamp remains intact.
      final decoded = RouteTrace.fromJson(trace.toJson())!;
      expect(decoded.receiptDeviceId, peerId);
      expect(decoded.signedAt, receiverTime);
      expect(decoded.observedAt, senderTime);
    }
  });

  test(
    'a route that takes messages but never delivers them gives way',
    () async {
      var now = DateTime.utc(2026, 10, 13, 12);
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: network.registry,
        nowProvider: () => now,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
        nowProvider: () => now,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      // Bob's firewall drops what Alice sends directly; Bob to Alice works.
      network.droppedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      await alice.sendMessage(contact: alice.contacts.single, body: 'one way');
      final aliceId = alice.identity!.deviceId;
      await bob.pollNow();
      expect(
        bob.messagesFor(aliceId).where((m) => m.body == 'one way'),
        isEmpty,
      );

      // No receipt within the timeout: the next try takes another route.
      now = now.add(const Duration(seconds: 9));
      await alice.retryUnacknowledgedMessagesNow();
      await _waitForIroh(() {
        unawaited(bob.pollNow());
        return bob.messagesFor(aliceId).any((m) => m.body == 'one way');
      }, reason: 'the message did not take another route');
      final bobId = bob.identity!.deviceId;
      await _waitForIroh(
        () => {DeliveryState.delivered, DeliveryState.read}.contains(
          alice
              .messagesFor(bobId)
              .singleWhere((m) => m.body == 'one way')
              .state,
        ),
        reason: 'the receipt did not come back',
      );
    },
  );

  test(
    'idle retries index restored chats once and isolate mutable histories',
    () async {
      const n = int.fromEnvironment('M61_CONTACTS', defaultValue: 40);
      const count = int.fromEnvironment('M61_MESSAGES', defaultValue: 2000);
      final relay = _FakeRelayClient();
      final vault = _MemoryVaultStore();
      final owner = await _createController(
        relayClient: relay,
        displayName: 'Owner',
        vaultStore: vault,
      );
      await owner.flushPendingChanges();
      final self = owner.identity!.deviceId;
      owner.dispose();
      final now = DateTime.utc(2026, 1, 1);
      final key = _bobInvite().publicKeyBase64;
      final peers = List.generate(
        n,
        (i) => ContactRecord(
          accountId: 'a$i',
          deviceId: 'd$i',
          alias: 'P$i',
          displayName: 'P$i',
          bio: '',
          relayCapable: false,
          publicKeyBase64: key,
          routeHints: const [],
          safetyNumber: '',
          trustedAt: now,
          pairingState: ContactPairingState.accepted,
        ),
      );
      final room = GroupRecord(
        groupId: 'd0',
        title: 'Group',
        ownerDeviceId: self,
        adminDeviceIds: const [],
        memberDeviceIds: [self, 'd0'],
        removedDeviceIds: const [],
        membershipVersion: 1,
        createdAt: now,
        updatedAt: now,
      );
      ConversationRecord history(int i, int length, {bool group = false}) {
        final peer = 'd$i';
        return ConversationRecord.fromJson(
          ConversationRecord(
            id: group ? room.groupId : 'chat$i',
            peerDeviceId: peer,
            kind: group ? ConversationKind.group : ConversationKind.direct,
            messages: List.generate(
              length,
              (j) => ChatMessage(
                id: 'm$i-$j',
                conversationId: group ? room.groupId : 'chat$i',
                senderDeviceId: self,
                recipientDeviceId: peer,
                body: 'done',
                outbound: true,
                state: DeliveryState.delivered,
                createdAt: now.add(Duration(seconds: j)),
                recipientStates: group ? {peer: DeliveryState.delivered} : null,
              ),
            ),
          ).toJson(),
        );
      }

      final rows = _ReadCountList([
        for (var i = 0; i < n; i++) history(i, count ~/ n),
        history(0, 3, group: true),
      ]);
      vault._snapshot = vault._snapshot.copyWith(
        conversations: rows,
        contacts: peers,
        groups: [room],
      );
      final previous = ActivityCounters.enabled;
      ActivityCounters.enabled = true;
      addTearDown(() => ActivityCounters.enabled = previous);
      int scans() =>
          ActivityCounters.instance.snapshot().rebuilds['textRetryHistory'] ??
          0;
      final before = scans();
      final controller = await _createController(
        relayClient: relay,
        displayName: 'Owner',
        vaultStore: vault,
        createIdentity: false,
      );
      addTearDown(controller.dispose);
      await controller.retryUnacknowledgedMessagesNow();
      rows.reads = 0;
      await controller.retryUnacknowledgedMessagesNow();
      expect(rows.reads, rows.length);
      expect(scans() - before, n + 1);
      expect(() => rows.items.last.messages.clear(), throwsUnsupportedError);
      final mutable = _ReadCountList([...rows.items.first.messages]);
      rows.items[0] = rows.items.first.copyWith(messages: mutable);
      await controller.retryUnacknowledgedMessagesNow();
      expect(mutable.reads, greaterThan(0));
      mutable.reads = 0;
      mutable[0] = mutable.items.first.copyWith(body: 'updated');
      await controller.retryUnacknowledgedMessagesNow();
      expect(mutable.reads, greaterThan(0));
      expect(scans() - before, n + 3);
      expect(
        relay.storedEnvelopes.where(
          (e) => e.kind == 'direct_message' || e.kind == 'group_message',
        ),
        isEmpty,
      );
    },
  );

  test(
    'restored direct and group texts progress past a stalled contact',
    () async {
      final relay = _FakeRelayClient();
      final vault = _MemoryVaultStore();
      var now = DateTime.now().toUtc();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Sender',
        vaultStore: vault,
        nowProvider: () => now,
      );
      final running = {alice};
      addTearDown(() {
        for (final controller in running) {
          controller.dispose();
        }
      });
      Future<void> close(
        MessengerController controller,
        _MemoryVaultStore store,
      ) async {
        await controller.flushPendingChanges();
        controller.dispose();
        running.remove(controller);
        final saved = await store.load();
        await store.save(
          VaultSnapshot.fromJson(jsonDecode(jsonEncode(saved.toJson()))),
        );
      }

      final peers = <String, (MessengerController, _MemoryVaultStore)>{};
      for (final name in ['First', 'Second']) {
        final store = _MemoryVaultStore();
        final peer = await _createController(
          relayClient: relay,
          displayName: name,
          vaultStore: store,
          nowProvider: () => now,
        );
        running.add(peer);
        peers[peer.identity!.deviceId] = (peer, store);
        await _pairControllers(alice, peer);
      }
      final first = alice.contacts.first;
      final next = alice.contacts.last;
      final (receiver, inbox) = peers[next.deviceId]!;
      final group = await alice.createGroup(title: 'Pending', members: [next]);
      await receiver.pollNow();
      await alice.pollNow();
      expect(receiver.groups.any((g) => g.groupId == group.groupId), isTrue);
      // Both routes are unavailable. Date the texts before the retry delay
      // so the normal startup poll, without a forced retry, has work to do.
      now = now.subtract(const Duration(minutes: 1));
      relay.shouldFailStore = (_, _, _, _, e) =>
          e.kind == 'direct_message' || e.kind == 'group_message';
      await alice.sendMessage(contact: first, body: 'slow');
      now = now.add(const Duration(seconds: 1));
      await alice.sendMessage(contact: first, body: 'cancel later');
      now = now.add(const Duration(seconds: 1));
      await alice.sendMessage(contact: first, body: 'edit later');
      await alice.sendMessage(contact: next, body: 'ready');
      await alice.sendGroupMessage(groupId: group.groupId, body: 'group ready');
      final slow = alice
          .messagesFor(first.deviceId)
          .singleWhere((m) => m.body == 'slow');
      final canceled = alice
          .messagesFor(first.deviceId)
          .singleWhere((m) => m.body == 'cancel later');
      final edited = alice
          .messagesFor(first.deviceId)
          .singleWhere((m) => m.body == 'edit later');
      final ready = alice
          .messagesFor(next.deviceId)
          .singleWhere((m) => m.body == 'ready');
      final shared = alice
          .messagesForGroup(group.groupId)
          .singleWhere((m) => m.body == 'group ready');
      for (final message in [slow, canceled, edited, ready, shared]) {
        expect(message.state, DeliveryState.pending);
      }
      await close(alice, vault);
      final entered = Completer<void>();
      final release = Completer<void>();
      final calls = <String>[];
      relay.shouldFailStore = null;
      relay.storeGateFor = (e) {
        if (e.kind != 'direct_message' && e.kind != 'group_message') {
          return null;
        }
        calls.add(e.messageId);
        if (e.messageId != slow.id) return null;
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      final restored = await _createController(
        relayClient: relay,
        displayName: 'Sender',
        vaultStore: vault,
        createIdentity: false,
      );
      running.add(restored);
      try {
        await entered.future.timeout(const Duration(seconds: 5));
        await restored.cancelPendingMessage(
          contact: first,
          messageId: canceled.id,
        );
        await restored.editMessage(
          contact: first,
          messageId: edited.id,
          body: 'latest text',
        );
        await _waitForIroh(
          () => calls.contains(ready.id) && calls.contains(shared.id),
          reason: 'One offline contact blocked independent restored chats',
        );
        final waiting = restored
            .messagesFor(next.deviceId)
            .singleWhere((m) => m.id == ready.id);
        expect(waiting.state.awaitsRecipientAck, isTrue);
        // Lose the return path too. The receiver must retain both signed
        // receipt obligations across its own restart.
        relay.shouldFailStore = (_, _, _, _, e) => e.kind == 'ack';
        await receiver.pollNow();
        await receiver.settleReceiptsForTesting();
        expect(
          receiver
              .messagesFor(restored.identity!.deviceId)
              .where((m) => m.id == ready.id),
          hasLength(1),
        );
        expect(
          receiver
              .messagesForGroup(group.groupId)
              .where((m) => m.id == shared.id),
          hasLength(1),
        );
      } finally {
        release.complete();
      }
      await close(receiver, inbox);
      final ids = {ready.id, shared.id};
      final receipts = (await inbox.load()).pendingAckDeliveries;
      expect(receipts.map((r) => r.acknowledgedMessageId), containsAll(ids));
      relay.shouldFailStore = null;
      final again = await _createController(
        relayClient: relay,
        displayName: 'Recipient',
        vaultStore: inbox,
        createIdentity: false,
      );
      running.add(again);
      await _waitForIroh(
        () => again.pendingAckDeliveries.every(
          (r) => !ids.contains(r.acknowledgedMessageId),
        ),
        reason: 'Restored receipt queue did not drain',
      );
      await restored.pollNow();
      await _waitForIroh(() {
        final direct = restored
            .messagesFor(next.deviceId)
            .singleWhere((m) => m.id == ready.id);
        final grouped = restored
            .messagesForGroup(group.groupId)
            .singleWhere((m) => m.id == shared.id);
        return direct.state == DeliveryState.delivered &&
            grouped.recipientStates[next.deviceId] == DeliveryState.delivered;
      }, reason: 'Missing receipts after restored delivery');
      await _waitForIroh(() => calls.contains(edited.id));
      final delayed = peers[first.deviceId]!.$1;
      await delayed.pollNow();
      expect(
        delayed
            .messagesFor(restored.identity!.deviceId)
            .singleWhere((m) => m.id == edited.id)
            .body,
        'latest text',
      );
      expect(calls, isNot(contains(canceled.id)));
      expect(calls.where((id) => id == slow.id), hasLength(1));
      expect(calls.where((id) => id == ready.id), hasLength(1));
      expect(calls.where((id) => id == shared.id), hasLength(1));
    },
  );

  group('Several routes', () {
    Future<
      (
        MessengerController,
        MessengerController,
        _FakeRelayClient,
        _InProcessIrohNetwork,
      )
    >
    pair({EnergyPolicy? alicePolicy}) async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: network.registry,
        energyPolicy: alicePolicy,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      return (alice, bob, relay, network);
    }

    Set<MessageRoute> families(Iterable<RouteTrace> traces) => {
      for (final trace in traces) trace.route.family,
    };

    for (final groupText in [false, true]) {
      final chat = groupText ? 'group' : 'direct';
      for (final outcome in [
        'working',
        'failed',
        'preferred',
        'disabled',
        'metered',
        'withdrawn',
      ]) {
        if (groupText && outcome != 'working') continue;
        test(
          'Automatic phone $chat reuses only an authorized $outcome fallback',
          () async {
            final (alice, bob, relay, network) = await pair(
              alicePolicy: EnergyPolicy(
                source: _MutablePower(PowerState.unknown),
                isPhone: true,
              ),
            );
            final group = groupText
                ? await alice.createGroup(
                    title: 'Cold',
                    members: [alice.contacts.single],
                  )
                : null;
            if (group != null) {
              await _waitForIroh(
                () => bob.groups.any((g) => g.groupId == group.groupId),
              );
            }
            await alice.setUserMode(UserMode.normal);
            await alice.syncColdMode();
            expect(alice.coldModeActive, isTrue);
            final recipient = bob.identity!.deviceId;
            // Finish the automatic route announcement before the outage.
            await _waitForIroh(() {
              unawaited(bob.pollNow());
              return bob.peerIsColdForTesting(alice.identity!.deviceId);
            });
            // The two phones do not share a LAN.
            const settings = ContactRoutingPreferences(lanEnabled: false);
            await alice.updateContactRoutingPreferences(recipient, settings);
            final attempts = <String>[];
            var first = true;
            network.holdEnvelope = (envelope) async {
              if (envelope.kind == '${chat}_message' &&
                  envelope.recipientDeviceId == recipient) {
                attempts.add('iroh');
              }
              // The whole path is down, including control traffic. A
              // successful route update would correctly end the cooldown.
              if (first || outcome == 'working') {
                throw StateError('Dial failed');
              }
              return false;
            };
            relay.shouldFailStore = (host, port, protocol, deviceId, envelope) {
              if (envelope.kind != '${chat}_message' || deviceId != recipient) {
                return false;
              }
              attempts.add(_FakeRelayClient._isLanHost(host) ? 'lan' : 'relay');
              return !first && (outcome == 'failed' || outcome == 'withdrawn');
            };
            Future<void> send(String body) => group == null
                ? alice.sendMessage(contact: alice.contacts.single, body: body)
                : alice.sendGroupMessage(groupId: group.groupId, body: body);
            if (outcome == 'metered') await alice.noteInitialNetwork('metered');
            await send('offline dial');
            expect(attempts, ['iroh', 'iroh', 'relay']);
            expect(alice.irohRestingForTesting(recipient), isTrue);
            if (outcome == 'disabled' || outcome == 'preferred') {
              await alice.updateContactRoutingPreferences(
                recipient,
                settings.copyWith(
                  transportPolicies: {
                    ...settings.transportPolicies,
                    if (outcome == 'preferred')
                      TransportKind.iroh: TransportPolicy.preferred,
                    if (outcome == 'disabled')
                      TransportKind.conestRelay: TransportPolicy.disabled,
                  },
                ),
              );
            }
            attempts.clear();
            first = false;
            if (outcome == 'withdrawn') {
              final entered = Completer<void>();
              final release = Completer<void>();
              relay.storeGateFor = (e) {
                if (e.kind != '${chat}_message') return null;
                if (!entered.isCompleted) entered.complete();
                return release.future;
              };
              final sending = send('next');
              try {
                await entered.future.timeout(const Duration(seconds: 5));
                await alice.updateContactRoutingPreferences(
                  recipient,
                  settings.copyWith(onlineEnabled: false),
                );
              } finally {
                release.complete();
                await sending;
              }
            } else {
              await send('next');
            }
            expect(attempts, switch (outcome) {
              'working' || 'withdrawn' => ['relay'],
              'failed' => ['relay', 'iroh'],
              _ => ['iroh'],
            });
            final sent =
                (group == null
                        ? alice.messagesFor(recipient)
                        : alice.messagesForGroup(group.groupId))
                    .singleWhere((m) => m.body == 'next');
            expect(sent.state.awaitsRecipientAck, isTrue);
            if (outcome == 'withdrawn') {
              expect(sent.state, DeliveryState.pending);
              expect(
                relay.storedEnvelopes.any((e) => e.messageId == sent.id),
                isFalse,
              );
              return;
            }
            await bob.pollNow();
            await _waitForIroh(
              () =>
                  (group == null
                          ? bob.messagesFor(alice.identity!.deviceId)
                          : bob.messagesForGroup(group.groupId))
                      .any((m) => m.id == sent.id),
            );
          },
        );
      }
      for (final scenario in [
        'arrives',
        'automatic graded',
        'automatic phone',
        'fails',
        'withdrawn',
        'withdrawn before retry',
        'saver',
      ]) {
        if (groupText && ['fails', 'saver'].contains(scenario)) continue;
        final withdrawn = scenario.startsWith('withdrawn');
        final failIroh =
            scenario == 'fails' || scenario == 'withdrawn before retry';
        final phone = scenario == 'automatic phone';
        final graded = scenario == 'automatic graded';
        final blocked = withdrawn || scenario == 'saver' || phone;
        test('stalled $chat Iroh while LAN $scenario', () async {
          final (alice, bob, relay, network) = await pair(
            alicePolicy: graded || phone
                ? EnergyPolicy(
                    source: _MutablePower(PowerState.unknown),
                    isPhone: phone,
                    escalateInterval: const Duration(milliseconds: 150),
                  )
                : EnergyPolicy.fixed(
                    scenario == 'saver'
                        ? EnergyMode.saver
                        : EnergyMode.unconstrained,
                    escalateInterval: const Duration(milliseconds: 100),
                  ),
          );
          final group = groupText
              ? await alice.createGroup(
                  title: 'Overlap',
                  members: [alice.contacts.single],
                )
              : null;
          if (group != null) {
            await _waitForIroh(
              () => bob.groups.any((g) => g.groupId == group.groupId),
            );
          }
          if (phone || graded) {
            await alice.setUserMode(UserMode.normal);
            await alice.syncColdMode();
            expect(alice.coldModeActive, phone);
          }
          final recipient = bob.identity!.deviceId;
          final entered = Completer<RelayEnvelope>();
          final release = Completer<void>();
          var sends = 0;
          var lanCopies = 0;
          var phoneStores = 0;
          // Cold mode may select a proven LAN hint first. Hold whichever
          // permitted route it actually chose and assert no other copy.
          if (phone) {
            relay.storeGateFor = (envelope) {
              if (envelope.kind != '${chat}_message' ||
                  envelope.recipientDeviceId != recipient) {
                return null;
              }
              phoneStores++;
              if (!entered.isCompleted) entered.complete(envelope);
              return release.future;
            };
          }
          final stalled = Stopwatch();
          Duration? firstLan;
          relay.shouldFailStore = (host, port, protocol, deviceId, envelope) {
            if (envelope.kind == '${chat}_message' &&
                deviceId == recipient &&
                _FakeRelayClient._isLanHost(host)) {
              firstLan ??= stalled.elapsed;
              lanCopies++;
              if (scenario == 'fails') return true;
            }
            return false;
          };
          network.holdEnvelope = (envelope) async {
            if (envelope.kind == '${chat}_message' &&
                envelope.recipientDeviceId == recipient &&
                ++sends == 1) {
              stalled.start();
              if (!entered.isCompleted) entered.complete(envelope);
              await release.future;
            }
            if (failIroh && envelope.kind == '${chat}_message') {
              throw StateError('Stream failed');
            }
            return false;
          };
          final sending = group == null
              ? alice.sendMessage(contact: alice.contacts.single, body: 'race')
              : alice.sendGroupMessage(groupId: group.groupId, body: 'race');
          final envelope = await entered.future.timeout(
            const Duration(seconds: 5),
          );
          Iterable<ChatMessage> arrivals() =>
              (group == null
                      ? bob.messagesFor(alice.identity!.deviceId)
                      : bob.messagesForGroup(group.groupId))
                  .where((m) => m.id == envelope.messageId);
          try {
            if (blocked) {
              if (withdrawn) {
                await alice.updateContactRoutingPreferences(
                  recipient,
                  const ContactRoutingPreferences(lanEnabled: false),
                );
              }
              await Future<void>.delayed(const Duration(milliseconds: 350));
              expect(lanCopies, 0);
              if (phone) expect(sends + phoneStores, 1);
            } else {
              await _waitForIroh(
                () => lanCopies > 0,
                reason: 'LAN still waiting',
              );
              if (graded) {
                expect(
                  firstLan,
                  greaterThanOrEqualTo(const Duration(milliseconds: 100)),
                );
              }
              if (scenario == 'arrives' || graded) {
                await sending.timeout(const Duration(seconds: 5));
                final sent =
                    (group == null
                            ? alice.messagesFor(recipient)
                            : alice.messagesForGroup(group.groupId))
                        .singleWhere((m) => m.id == envelope.messageId);
                expect(
                  (group == null ? sent.state : sent.recipientStates[recipient])
                      ?.awaitsRecipientAck,
                  isTrue,
                );
                await bob.pollNow();
                await _waitForIroh(() => arrivals().isNotEmpty);
              } else {
                expect(arrivals(), isEmpty);
              }
            }
          } finally {
            release.complete();
            await sending;
          }
          if (phone) {
            await bob.pollNow();
            await _waitForIroh(() => arrivals().isNotEmpty);
            expect(sends + phoneStores, 1);
            expect(arrivals().single.body, 'race');
            return;
          }
          if (failIroh) {
            // The original retry and store-forward fallback remain available.
            expect(
              relay.storedEnvelopes.where(
                (e) => e.messageId == envelope.messageId,
              ),
              hasLength(1),
            );
            await bob.pollNow();
            await _waitForIroh(() => arrivals().isNotEmpty);
          } else {
            await _waitForIroh(
              () =>
                  arrivals().isNotEmpty &&
                  families(
                    arrivals().single.routeTrace,
                  ).contains(MessageRoute.irohDirect),
            );
          }
          expect(arrivals().single.body, 'race');
          expect(lanCopies, blocked ? 0 : 1);
          expect(sends, failIroh ? 2 : 1);
        });
      }

      test('a $chat receipt stops a delayed Iroh retry', () async {
        final (alice, bob, relay, network) = await pair(
          alicePolicy: EnergyPolicy.fixed(EnergyMode.saver),
        );
        final group = groupText
            ? await alice.createGroup(
                title: 'Retry',
                members: [alice.contacts.single],
              )
            : null;
        if (group != null) {
          await _waitForIroh(
            () => bob.groups.any((g) => g.groupId == group.groupId),
          );
        }
        final recipient = bob.identity!.deviceId;
        final entered = Completer<RelayEnvelope>();
        final release = Completer<void>();
        var sends = 0;
        network.holdEnvelope = (envelope) async {
          if (envelope.kind == '${chat}_message' &&
              envelope.recipientDeviceId == recipient &&
              ++sends == 1) {
            entered.complete(envelope);
            await release.future;
            throw StateError('Late stream failure');
          }
          return false;
        };
        final sending = group == null
            ? alice.sendMessage(contact: alice.contacts.single, body: 'once')
            : alice.sendGroupMessage(groupId: group.groupId, body: 'once');
        final envelope = await entered.future.timeout(
          const Duration(seconds: 5),
        );
        try {
          await bob.processEnvelopesForTesting([
            envelope,
          ], route: MessageRoute.irohDirect);
          await _waitForIroh(() {
            final state = group == null
                ? alice
                      .messagesFor(recipient)
                      .singleWhere((m) => m.id == envelope.messageId)
                      .state
                : alice
                      .messagesForGroup(group.groupId)
                      .singleWhere((m) => m.id == envelope.messageId)
                      .recipientStates[recipient];
            return state?.awaitsRecipientAck == false;
          }, reason: 'Missing recipient confirmation');
        } finally {
          release.complete();
          await sending;
        }
        expect(sends, 1);
        expect(
          relay.storedEnvelopes.where((e) => e.messageId == envelope.messageId),
          isEmpty,
        );
      });
    }

    test('on mains power a message goes on every route, and the receipt '
        'names each one', () async {
      final (alice, bob, relay, _) = await pair(
        alicePolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
      );
      final aliceId = alice.identity!.deviceId;
      final bobId = bob.identity!.deviceId;
      await alice.sendMessage(contact: alice.contacts.single, body: 'twice');
      final sent = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'twice');
      // The copy went to the relay as well as straight to Bob.
      await _waitForIroh(
        () => relay.storedEnvelopes.any((e) => e.messageId == sent.id),
        reason: 'no copy went to the relay',
      );
      await _waitForIroh(() {
        unawaited(bob.pollNow());
        final received = bob
            .messagesFor(aliceId)
            .where((m) => m.body == 'twice')
            .firstOrNull;
        return received != null && received.routeTrace.length >= 2;
      }, reason: 'Bob did not list both routes');
      final received = bob
          .messagesFor(aliceId)
          .singleWhere((m) => m.body == 'twice');
      final arrivedBy = families(received.routeTrace);
      expect(arrivedBy, contains(MessageRoute.irohDirect));
      expect(arrivedBy.length, greaterThanOrEqualTo(2));
      expect(
        received.routeTrace.every(
          (trace) => trace.mark == MessageRouteMark.confirmed,
        ),
        isTrue,
      );
      // Alice learns that both routes reached Bob.
      await _waitForIroh(() {
        final traces = alice
            .messagesFor(bobId)
            .singleWhere((m) => m.body == 'twice')
            .routeTrace
            .where((trace) => trace.mark == MessageRouteMark.confirmed);
        return families(traces).containsAll(arrivedBy);
      }, reason: 'the receipts did not name every route');
      // One message, however many copies.
      expect(
        bob.messagesFor(aliceId).where((m) => m.body == 'twice').length,
        1,
      );
    });

    test('in battery saver a message goes on one route, as before', () async {
      final (alice, bob, relay, _) = await pair(
        alicePolicy: EnergyPolicy.fixed(EnergyMode.saver),
      );
      final aliceId = alice.identity!.deviceId;
      final bobId = bob.identity!.deviceId;
      await alice.sendMessage(contact: alice.contacts.single, body: 'once');
      final sent = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'once');
      await _waitForIroh(
        () => bob.messagesFor(aliceId).any((m) => m.body == 'once'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        relay.storedEnvelopes.where((e) => e.messageId == sent.id),
        isEmpty,
      );
    });

    test('on battery a copy waits for the receipt first', () async {
      final (alice, bob, relay, _) = await pair(
        alicePolicy: EnergyPolicy.fixed(
          EnergyMode.limited,
          escalateInterval: const Duration(seconds: 30),
        ),
      );
      final aliceId = alice.identity!.deviceId;
      final bobId = bob.identity!.deviceId;
      await alice.sendMessage(contact: alice.contacts.single, body: 'patient');
      final sent = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'patient');
      await _waitForIroh(
        () => {DeliveryState.delivered, DeliveryState.read}.contains(
          alice.messagesFor(bobId).singleWhere((m) => m.id == sent.id).state,
        ),
      );
      // The receipt came within the interval: no copy went anywhere.
      expect(
        relay.storedEnvelopes.where((e) => e.messageId == sent.id),
        isEmpty,
      );
      expect(
        alice
            .messagesFor(bobId)
            .singleWhere((m) => m.id == sent.id)
            .routeTrace
            .map((trace) => trace.route.family)
            .toSet(),
        {MessageRoute.irohDirect},
      );
      expect(
        bob.messagesFor(aliceId).where((m) => m.body == 'patient').length,
        1,
      );
    });

    test('on battery, no receipt within the interval sends a copy on the '
        'next route', () async {
      final (alice, bob, _, network) = await pair(
        alicePolicy: EnergyPolicy.fixed(
          EnergyMode.limited,
          escalateInterval: const Duration(seconds: 1),
        ),
      );
      // What Alice sends straight to Bob is lost on the way.
      network.droppedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      final aliceId = alice.identity!.deviceId;
      await alice.sendMessage(
        contact: alice.contacts.single,
        body: 'lost once',
      );
      // No retry pass: the copy alone gets it there.
      await _waitForIroh(() {
        unawaited(bob.pollNow());
        return bob.messagesFor(aliceId).any((m) => m.body == 'lost once');
      }, reason: 'no copy went on another route');
    });

    test('copies arriving together get one receipt', () async {
      final (alice, bob, relay, _) = await pair(
        alicePolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
      );
      final aliceId = alice.identity!.deviceId;
      await alice.sendMessage(contact: alice.contacts.single, body: 'thrice');
      final id = alice
          .messagesFor(bob.identity!.deviceId)
          .singleWhere((m) => m.body == 'thrice')
          .id;
      // The copies left on the relay and the LAN queue wait for one poll.
      await _waitForIroh(
        () => relay.storedEnvelopes.where((e) => e.messageId == id).length >= 2,
        reason: 'the copies did not go out',
      );
      await _waitForIroh(
        () => bob.messagesFor(aliceId).any((m) => m.body == 'thrice'),
      );
      // Two more copies come by two other routes, one right after the
      // other: one more receipt names both.
      final copy = relay.storedEnvelopes.firstWhere((e) => e.messageId == id);
      final before = bob.messageReceiptsSent;
      await bob.processEnvelopesForTesting([
        copy,
      ], route: MessageRoute.nostrCarrier);
      await bob.processEnvelopesForTesting([
        copy,
      ], route: MessageRoute.emailCarrier);
      // The same copy again from the other relay, same route: no extra.
      await bob.processEnvelopesForTesting([
        copy,
      ], route: MessageRoute.emailCarrier);
      // Bob is in battery saver (the test default): it gathers for 3 s.
      await Future<void>.delayed(const Duration(milliseconds: 3500));
      final received = bob
          .messagesFor(aliceId)
          .singleWhere((m) => m.body == 'thrice');
      expect(
        received.routeTrace.map((trace) => trace.route),
        containsAll([MessageRoute.nostrCarrier, MessageRoute.emailCarrier]),
      );
      expect(bob.messageReceiptsSent - before, 1);
    });

    test('retries do not send the same copies again', () async {
      var now = DateTime.now().toUtc();
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: network.registry,
        nowProvider: () => now,
        energyPolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
        nowProvider: () => now,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      final bobId = bob.identity!.deviceId;
      // Bob is away: nothing reaches him, nothing comes back.
      network.droppedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      await alice.sendMessage(contact: alice.contacts.single, body: 'away');
      final id = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'away')
          .id;
      int stores() =>
          relay.storedEnvelopes.where((e) => e.messageId == id).length;
      await Future<void>.delayed(const Duration(seconds: 2));
      final afterFirst = stores();
      for (var pass = 0; pass < 3; pass++) {
        now = now.add(const Duration(minutes: 6));
        await alice.retryUnacknowledgedMessagesNow();
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      // Each retry may hand the message to one route again; copies to the
      // other routes went once, on the first pass.
      final perRetry = (stores() - afterFirst) / 3;
      expect(perRetry, lessThan(2));
      expect(id, isNotEmpty);
    });

    test('copies reach every member of a group', () async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: network.registry,
        energyPolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
        // Answers copies after 1 s (3 s in battery saver).
        energyPolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      final group = await alice.createGroup(
        title: 'Both ways',
        members: [alice.contacts.single],
      );
      await _waitForIroh(
        () => bob.groups.any((g) => g.groupId == group.groupId),
        reason: 'Bob did not join',
      );
      await alice.sendGroupMessage(groupId: group.groupId, body: 'all routes');
      final bobId = bob.identity!.deviceId;
      await _waitForIroh(() {
        unawaited(bob.pollNow());
        final traces = alice
            .messagesForGroup(group.groupId)
            .singleWhere((m) => m.body == 'all routes')
            .routeTrace
            .where(
              (trace) =>
                  trace.deviceId == bobId &&
                  trace.mark == MessageRouteMark.confirmed,
            );
        return families(traces).length >= 2;
      }, reason: 'the group receipt did not name two routes');
    });

    group('Bluetooth mesh copies', () {
      Future<
        (
          MessengerController,
          MessengerController,
          _KeepingAdapter,
          _KeepingAdapter,
        )
      >
      meshPair(DateTime Function() now) async {
        final network = _InProcessIrohNetwork();
        final relay = _FakeRelayClient();
        final mesh = _KeepingAdapter(
          kind: TransportKind.bitchat,
          path: TransportPathKind.direct,
        );
        final mailbox = _KeepingAdapter();
        Future<TransportRegistry?> withMesh(IdentityRecord identity) async {
          final base = (await network.registry(identity))!;
          return TransportRegistry([...base.adapters, mesh, mailbox]);
        }

        final alice = await _createController(
          relayClient: relay,
          displayName: 'Alice',
          transportRegistryFactory: withMesh,
          nowProvider: now,
          energyPolicy: EnergyPolicy.fixed(EnergyMode.unconstrained),
        );
        final bob = await _createController(
          relayClient: relay,
          displayName: 'Bob',
          transportRegistryFactory: network.registry,
          nowProvider: now,
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        await _pairControllers(alice, bob);
        final bobId = bob.identity!.deviceId;
        // A first exchange: Bob answers, so a route works with him lately.
        await alice.sendMessage(contact: alice.contacts.single, body: 'warm');
        await _waitForIroh(
          () => alice
              .messagesFor(bobId)
              .any((m) => m.body == 'warm' && !m.state.awaitsRecipientAck),
          reason: 'the first message was never confirmed',
        );
        return (alice, bob, mesh, mailbox);
      }

      Future<String> sendAndWaitForCopies(
        MessengerController alice,
        String bobId,
        String body,
        _KeepingAdapter mailbox,
      ) async {
        await alice.sendMessage(contact: alice.contacts.single, body: body);
        final id = alice
            .messagesFor(bobId)
            .singleWhere((m) => m.body == body)
            .id;
        // The mailbox copy shows that the copies went out.
        await _waitForIroh(
          () => mailbox.stored.contains(id),
          reason: 'no copy went out at all',
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return id;
      }

      test('a contact not heard on the mesh gets no mesh copy while another '
          'route works', () async {
        final now = DateTime.now().toUtc();
        final (alice, bob, mesh, mailbox) = await meshPair(() => now);
        final id = await sendAndWaitForCopies(
          alice,
          bob.identity!.deviceId,
          'far away',
          mailbox,
        );
        expect(mesh.stored, isNot(contains(id)));
      });

      test('a contact heard on the mesh lately gets a mesh copy', () async {
        final now = DateTime.now().toUtc();
        final (alice, bob, mesh, mailbox) = await meshPair(() => now);
        alice.noteMeshHeardForTesting(bob.identity!.deviceId);
        final id = await sendAndWaitForCopies(
          alice,
          bob.identity!.deviceId,
          'next door',
          mailbox,
        );
        expect(mesh.stored, contains(id));
      });

      test('when no other route has worked lately the mesh gets a copy '
          'too', () async {
        var now = DateTime.now().toUtc();
        final (alice, bob, mesh, mailbox) = await meshPair(() => now);
        now = now.add(const Duration(minutes: 10));
        final id = await sendAndWaitForCopies(
          alice,
          bob.identity!.deviceId,
          'silence',
          mailbox,
        );
        expect(mesh.stored, contains(id));
      });
    });

    // A relay that stores a message has not delivered it. The message keeps
    // going to the other routes, in every energy mode.
    // Iroh plus a mailbox carrier that takes every message and keeps it
    // from the contact (a server that stores, the contact never fetches).
    Future<
      (
        MessengerController,
        MessengerController,
        _InProcessIrohNetwork,
        _KeepingAdapter,
        _KeepingAdapter,
        _KeepingAdapter,
      )
    >
    storeOnlyPair(EnergyMode mode, DateTime Function() now) async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      // The LAN and the relay are not ways to Bob here.
      relay.shouldFailStore = (_, _, _, _, envelope) =>
          envelope.kind == 'direct_message';
      final keeper = _KeepingAdapter();
      // A second route, behind the first, that takes the message and
      // loses it (a firewall dropping what arrives).
      final swallower = _KeepingAdapter(
        kind: TransportKind.tor,
        path: TransportPathKind.manual,
      );
      final swallower2 = _KeepingAdapter(
        kind: TransportKind.telegram,
        path: TransportPathKind.manual,
      );
      Future<TransportRegistry?> withKeeper(IdentityRecord identity) async {
        final base = (await network.registry(identity))!;
        return TransportRegistry([
          ...base.adapters,
          keeper,
          swallower,
          swallower2,
        ]);
      }

      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: withKeeper,
        nowProvider: now,
        energyPolicy: EnergyPolicy.fixed(
          mode,
          escalateInterval: const Duration(milliseconds: 100),
        ),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
        nowProvider: now,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      return (alice, bob, network, keeper, swallower, swallower2);
    }

    for (final (label, mode) in [
      ('battery saver', EnergyMode.saver),
      ('on battery', EnergyMode.limited),
      ('on mains power', EnergyMode.unconstrained),
    ]) {
      test('a message stored on a relay still goes on to a route that was '
          'failing ($label)', () async {
        var now = DateTime.now().toUtc();
        final (alice, bob, network, _, _, _) = await storeOnlyPair(
          mode,
          () => now,
        );
        final aliceId = alice.identity!.deviceId;
        final bobId = bob.identity!.deviceId;
        // Straight to Bob fails for now; the relay takes the message and
        // keeps it from him.
        network.blockedPairs.add((
          alice.identity!.irohEndpointId!,
          bob.identity!.irohEndpointId!,
        ));
        await alice.sendMessage(contact: alice.contacts.single, body: 'kept');
        ChatMessage sent() =>
            alice.messagesFor(bobId).singleWhere((m) => m.body == 'kept');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await bob.pollNow();
        expect(
          bob.messagesFor(aliceId).where((m) => m.body == 'kept'),
          isEmpty,
        );
        // Stored on a relay is not delivered: no tick.
        expect(sent().state.awaitsRecipientAck, isTrue);

        // The direct route works again. The next try must find it, though
        // it just failed and the relay would take the message again.
        network.blockedPairs.clear();
        // Each pass goes on to a route not tried yet.
        for (var pass = 0; pass < 3; pass++) {
          now = now.add(const Duration(seconds: 20));
          await alice.retryUnacknowledgedMessagesNow();
          await bob.pollNow();
          if (bob.messagesFor(aliceId).any((m) => m.body == 'kept')) break;
        }
        await _waitForIroh(() {
          unawaited(bob.pollNow());
          return bob.messagesFor(aliceId).any((m) => m.body == 'kept');
        }, reason: 'the message stayed on the relay that held it');
        await _waitForIroh(
          () => {
            DeliveryState.delivered,
            DeliveryState.read,
          }.contains(sent().state),
          reason: 'no receipt came back',
        );
      });
    }

    test('a retry that finds only the store that holds the message is '
        'quiet: no send error for every pass', () async {
      // Build 308, Matrix alone: 40 "found no route: No eligible transport
      // route" per device, one for each forced pass over messages that the
      // carrier already stored. The pass is right to leave them; it is not
      // an error.
      final relay = _FakeRelayClient();
      relay.shouldFailStore = (_, _, _, _, envelope) =>
          envelope.kind == 'direct_message';
      // The store is the only route for messages; the relay carries the
      // pairing while the store is down.
      final keeper = _KeepingAdapter()..accepting = false;
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        keepErrorHistory: true,
        transportRegistryFactory: (_) async => TransportRegistry([keeper]),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      keeper.accepting = true;
      // Only this carrier, as the gate's single-transport runs.
      await alice.updateGlobalConnectivity(
        alice.identity!.connectivity.copyWith(
          lanEnabled: false,
          transportPolicies: {
            for (final kind in TransportKind.values)
              kind: kind == keeper.kind
                  ? TransportPolicy.automatic
                  : TransportPolicy.disabled,
          },
        ),
      );
      await alice.sendMessage(contact: alice.contacts.single, body: 'stored');
      final id = alice
          .messagesFor(bob.identity!.deviceId)
          .singleWhere((m) => m.body == 'stored')
          .id;
      expect(keeper.stored, contains(id));
      expect(
        alice.errorHistoryEntries.where(
          (e) => e.kind == 'send' && e.text.contains('No eligible'),
        ),
        isEmpty,
        reason: 'the first send found a route',
      );
      for (var pass = 0; pass < 3; pass++) {
        await alice.retryUnacknowledgedMessagesNow();
      }
      expect(
        alice.errorHistoryEntries.where(
          (e) => e.kind == 'send' && e.text.contains('No eligible'),
        ),
        isEmpty,
        reason: 'a pass that only finds the store holding it is no error',
      );
      // It was not sent again to the store: held there, not forgotten.
      expect(keeper.stored.where((stored) => stored == id), hasLength(1));
    });

    test('the time spent on incoming envelopes is kept per kind, for the '
        'gate\'s report', () async {
      // Linux batches took up to 35 s on the gate and nothing said which
      // handler held them.
      final relay = _FakeRelayClient();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        debugBuildId: 'stage-test',
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        debugBuildId: 'stage-test',
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      await alice.sendMessage(contact: alice.contacts.single, body: 'timed');
      for (var i = 0; i < 20; i++) {
        await bob.pollNow();
        await alice.pollNow();
        if (bob.messagesFor(alice.identity!.deviceId).isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final kinds = bob.envelopeKindTimings.toJson(top: 64);
      expect(kinds, contains('direct_message'));
      expect((kinds['direct_message']! as Map)['count'], greaterThan(0));
      expect(
        bob.envelopeKindTimings.slowestMicros,
        greaterThanOrEqualTo(0),
        reason: 'the slowest envelope is named',
      );
      expect(bob.envelopeKindTimings.slowestKind, isNotNull);
      if (Platform.isLinux) {
        expect(bob.envelopeStageTimings.toJson(), contains('batchDispatch'));
        expect(alice.envelopeStageTimings.toJson(), contains('ackDecrypt'));
        expect(alice.envelopeStageTimings.toJson(), contains('ackDispatch'));
        expect(
          alice.envelopeStageTimings.matchedJson()['completedCount'],
          greaterThan(0),
        );
      } else {
        expect(bob.envelopeStageTimings.toJson(), isEmpty);
      }
    });

    test('a group message stored on a relay still goes on to a route that '
        'was failing', () async {
      var now = DateTime.now().toUtc();
      final (alice, bob, network, _, _, _) = await storeOnlyPair(
        EnergyMode.saver,
        () => now,
      );
      final group = await alice.createGroup(
        title: 'Kept',
        members: alice.contacts,
      );
      await _waitForIroh(
        () => bob.groups.any((g) => g.groupId == group.groupId),
        reason: 'Bob did not join',
      );
      network.blockedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      await alice.sendGroupMessage(groupId: group.groupId, body: 'kept');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        bob.messagesForGroup(group.groupId).where((m) => m.body == 'kept'),
        isEmpty,
      );
      network.blockedPairs.clear();
      for (var pass = 0; pass < 3; pass++) {
        now = now.add(const Duration(seconds: 20));
        await alice.retryUnacknowledgedMessagesNow();
        await bob.pollNow();
        if (bob.messagesForGroup(group.groupId).any((m) => m.body == 'kept')) {
          break;
        }
      }
      await _waitForIroh(() {
        unawaited(bob.pollNow());
        return bob.messagesForGroup(group.groupId).any((m) => m.body == 'kept');
      }, reason: 'the group message stayed on the relay that held it');
    });

    test('a stale store is stored again on its own, not every store at each '
        'pass', () async {
      var now = DateTime.now().toUtc();
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      relay.shouldFailStore = (_, _, _, _, envelope) =>
          envelope.kind == 'direct_message';
      final first = _KeepingAdapter();
      final second = _KeepingAdapter(kind: TransportKind.telegram);
      Future<TransportRegistry?> withStores(IdentityRecord identity) async {
        final base = (await network.registry(identity))!;
        return TransportRegistry([...base.adapters, first, second]);
      }

      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        transportRegistryFactory: withStores,
        nowProvider: () => now,
        energyPolicy: EnergyPolicy.fixed(EnergyMode.saver),
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        transportRegistryFactory: network.registry,
        nowProvider: () => now,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      // Bob cannot be reached directly, only through the two stores.
      network.blockedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      second.accepting = false;
      await alice.sendMessage(contact: alice.contacts.single, body: 'stores');
      final id = alice
          .messagesFor(bob.identity!.deviceId)
          .singleWhere((m) => m.body == 'stores')
          .id;
      int stores(_KeepingAdapter a) => a.stored.where((e) => e == id).length;
      Future<void> pass(Duration after) async {
        now = now.add(after);
        await alice.retryUnacknowledgedMessagesNow();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }

      await pass(const Duration(minutes: 1));
      expect(stores(first), 1);
      expect(stores(second), 0);
      // The second store comes back 20 minutes on and takes it.
      second.accepting = true;
      await pass(const Duration(minutes: 20));
      expect(stores(first), 1);
      expect(stores(second), 1);
      // 20 minutes later the first copy is stale, the second is not.
      await pass(const Duration(minutes: 20));
      expect(stores(first), 2);
      expect(stores(second), 1);
      await pass(const Duration(minutes: 1));
      expect(stores(first), 2, reason: 'stored again too soon');
      expect(stores(second), 1, reason: 'a fresh store was stored again');
    });

    for (final (label, mode) in [
      ('on battery', EnergyMode.limited),
      ('on mains power', EnergyMode.unconstrained),
    ]) {
      test('every route took the message and none delivered it: the routes '
          'are tried over later ($label)', () async {
        var now = DateTime.now().toUtc();
        final (alice, bob, network, keeper, swallower, swallower2) =
            await storeOnlyPair(mode, () => now);
        final bobId = bob.identity!.deviceId;
        // Straight to Bob nothing works; the mailbox keeps the message and
        // the other route takes it and loses it.
        network.blockedPairs.add((
          alice.identity!.irohEndpointId!,
          bob.identity!.irohEndpointId!,
        ));
        await alice.sendMessage(
          contact: alice.contacts.single,
          body: 'swallowed',
        );
        final id = alice
            .messagesFor(bobId)
            .singleWhere((m) => m.body == 'swallowed')
            .id;
        int triesOnLosingRoute() => [
          swallower.stored.where((e) => e == id).length,
          swallower2.stored.where((e) => e == id).length,
        ].reduce(min);
        await _waitForIroh(
          () => triesOnLosingRoute() >= 1,
          reason: 'the first pass never used the second route',
        );
        // Passes follow with backoff; after a while the routes that only
        // took it are tried over (the mailbox that holds it is not).
        final keptBefore = keeper.stored.where((e) => e == id).length;
        for (var pass = 0; pass < 4; pass++) {
          now = now.add(const Duration(minutes: 5));
          await alice.retryUnacknowledgedMessagesNow();
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        expect(
          triesOnLosingRoute(),
          greaterThanOrEqualTo(2),
          reason: 'a route that took the message was never tried again',
        );
        expect(
          alice
              .messagesFor(bobId)
              .singleWhere((m) => m.id == id)
              .state
              .awaitsRecipientAck,
          isTrue,
        );
        expect(keptBefore, greaterThanOrEqualTo(1));
      });
    }
  });
}
