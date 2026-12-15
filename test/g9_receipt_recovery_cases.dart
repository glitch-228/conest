part of 'messenger_controller_test.dart';

class _G9ReceiptRecoveryFixture {
  var clock = DateTime.utc(2026, 12, 15, 12);
  final relay = _FakeRelayClient();
  final vault = _MemoryVaultStore();
  late final MessengerController alice;
  late final MessengerController bob;
  bool failAcks = true;
  int ackAttempts = 0;
  String get peer => alice.identity!.deviceId;

  static Future<_G9ReceiptRecoveryFixture> create() async {
    final f = _G9ReceiptRecoveryFixture();
    f.alice = await _createController(
      relayClient: f.relay,
      displayName: 'Alice',
      nowProvider: () => f.clock,
    );
    f.bob = await _createController(
      relayClient: f.relay,
      displayName: 'Bob',
      vaultStore: f.vault,
      nowProvider: () => f.clock,
    );
    addTearDown(f.alice.dispose);
    addTearDown(f.bob.dispose);
    await _pairControllers(f.alice, f.bob);
    await f.alice.settleReceiptsForTesting();
    await f.bob.settleReceiptsForTesting();
    f.relay.fetchDelay = const Duration(hours: 1);
    f.relay.storedEnvelopes.clear();
    f.relay.shouldFailStore = (_, _, _, _, envelope) {
      if (envelope.kind != 'ack') return false;
      f.ackAttempts++;
      return f.failAcks;
    };
    return f;
  }

  Future<void> queue(String id, {int attempts = 1}) async {
    bob.queueReceiptForTesting(
      contactDeviceId: peer,
      messageId: id,
      conversationId: 'recovery-chat',
      attempts: attempts,
    );
    await bob.settleReceiptsForTesting();
  }

  Future<void> failFirst() async {
    await queue('old');
    expect(ackAttempts, greaterThan(0));
    expect(bob.pendingAckDeliveriesForTesting.single.attempts, 2);
  }

  Future<void> sendProof() =>
      bob.sendMessage(contact: bob.contacts.single, body: 'direct proof');
}

void registerG9ReceiptRecoveryCases() {
  test(
    'a fresh successful direct send releases one resting receipt pass',
    () async {
      var clock = DateTime.utc(2026, 12, 15, 12);
      final relay = _FakeRelayClient();
      final vault = _MemoryVaultStore();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        nowProvider: () => clock,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        vaultStore: vault,
        nowProvider: () => clock,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      await alice.settleReceiptsForTesting();
      await bob.settleReceiptsForTesting();
      relay.fetchDelay = const Duration(hours: 1);
      relay.storedEnvelopes.clear();
      relay.shouldFailStore = (_, _, _, _, envelope) => envelope.kind == 'ack';
      final peer = alice.identity!.deviceId;
      bob.queueReceiptForTesting(
        contactDeviceId: peer,
        messageId: 'old',
        conversationId: 'recovery-chat',
      );
      await bob.settleReceiptsForTesting();
      expect(bob.pendingAckDeliveriesForTesting.single.attempts, 2);

      // The failed send is settled: nothing is holding the receipt queue.
      // Let the route's shorter backoff end while the peer's 60s rest remains.
      clock = clock.add(const Duration(seconds: 6));
      relay.shouldFailStore = null;
      await bob.sendMessage(contact: bob.contacts.single, body: 'direct proof');
      expect(
        bob
            .messagesFor(peer)
            .last
            .routeTrace
            .any(
              (trace) =>
                  trace.route == MessageRoute.lanDirect &&
                  trace.mark == MessageRouteMark.sent,
            ),
        isTrue,
        reason: 'proof must be a successful send on an eligible direct route',
      );
      bob.queueReceiptForTesting(
        contactDeviceId: peer,
        messageId: 'fresh',
        conversationId: 'recovery-chat',
      );
      await bob.settleReceiptsForTesting();
      await bob.retryPendingAckDeliveriesForTesting(force: true);
      expect(
        relay.storedEnvelopes.where((e) => e.kind == 'ack'),
        isNotEmpty,
        reason:
            'an idle queue still suppresses fresh receipts after direct recovery',
      );
      expect(bob.pendingAckDeliveriesForTesting, isEmpty);
    },
  );

  test(
    'no successful route leaves fresh and forced receipts resting',
    () async {
      final f = await _G9ReceiptRecoveryFixture.create();
      await f.failFirst();
      final attempts = f.ackAttempts;
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.relay.shouldFailStore = (_, _, _, _, e) {
        if (e.kind == 'ack') f.ackAttempts++;
        return true;
      };
      await f.sendProof();
      await f.queue('fresh');
      await f.bob.retryPendingAckDeliveriesForTesting();
      expect(f.ackAttempts, attempts);
      expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
      expect(
        (await f.vault.load()).pendingAckDeliveries.map(
          (e) => e.acknowledgedMessageId,
        ),
        containsAll(['old', 'fresh']),
      );
    },
  );

  test('relay acceptance alone does not release the peer rest', () async {
    final f = await _G9ReceiptRecoveryFixture.create();
    await f.failFirst();
    f.clock = f.clock.add(const Duration(seconds: 16));
    f.failAcks = false;
    await f.bob.updateContactRoutingPreferences(
      f.peer,
      f.bob.contacts.single.routing.copyWith(lanEnabled: false),
    );
    await f.sendProof();
    expect(
      f.bob
          .messagesFor(f.peer)
          .last
          .routeTrace
          .any((t) => t.mark == MessageRouteMark.stored),
      isTrue,
    );
    final attempts = f.ackAttempts;
    await f.queue('fresh');
    await f.bob.retryPendingAckDeliveriesForTesting();
    expect(f.ackAttempts, attempts);
    expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
  });

  test(
    'a direct send begun before the failure cannot release its rest',
    () async {
      final f = await _G9ReceiptRecoveryFixture.create();
      final entered = Completer<void>();
      final release = Completer<void>();
      f.relay.storeGateFor = (e) {
        if (e.kind != 'direct_message') return null;
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final proof = f.sendProof();
      await entered.future;
      await f.failFirst();
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.failAcks = false;
      release.complete();
      await proof;
      final attempts = f.ackAttempts;
      await f.queue('fresh');
      await f.bob.retryPendingAckDeliveriesForTesting();
      expect(f.ackAttempts, attempts);
      expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
    },
  );

  test(
    'one failed recovery is spent and keeps the original rest deadline',
    () async {
      final f = await _G9ReceiptRecoveryFixture.create();
      await f.failFirst();
      final failedAt = f.clock;
      final before = f.ackAttempts;
      f.clock = failedAt.add(const Duration(seconds: 6));
      await f.sendProof();
      await f.bob.settleReceiptsForTesting();
      expect(f.ackAttempts, greaterThan(before));
      final afterProbe = f.ackAttempts;
      f.clock = failedAt.add(const Duration(seconds: 12));
      await f.sendProof();
      await f.queue('fresh');
      await f.bob.retryPendingAckDeliveriesForTesting();
      expect(f.ackAttempts, afterProbe, reason: 'duplicate recovery probe');
      expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
      f.clock = failedAt.add(const Duration(seconds: 59));
      await f.bob.retryPendingAckDeliveriesForTesting();
      expect(f.ackAttempts, afterProbe);
      f.clock = failedAt.add(const Duration(seconds: 60));
      f.failAcks = false;
      await f.bob.retryPendingAckDeliveriesForTesting();
      expect(f.ackAttempts, greaterThan(afterProbe));
      expect(f.bob.pendingAckDeliveriesForTesting, isEmpty);
    },
  );

  test('receipt policy is checked when a direct proof completes', () async {
    final f = await _G9ReceiptRecoveryFixture.create();
    await f.failFirst();
    f.clock = f.clock.add(const Duration(seconds: 6));
    final entered = Completer<void>();
    final release = Completer<void>();
    f.relay.storeGateFor = (e) {
      if (e.kind != 'direct_message') return null;
      if (!entered.isCompleted) entered.complete();
      return release.future;
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final proof = f.sendProof();
    await entered.future;
    await f.bob.updateContactRoutingPreferences(
      f.peer,
      f.bob.contacts.single.routing.copyWith(
        lanEnabled: false,
      ),
    );
    f.failAcks = false;
    release.complete();
    await proof;
    final attempts = f.ackAttempts;
    await f.queue('fresh');
    await f.bob.retryPendingAckDeliveriesForTesting();
    expect(f.ackAttempts, attempts);
    expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
  });

  test('recovery cannot revive a receipt at its attempt cap', () async {
    final f = await _G9ReceiptRecoveryFixture.create();
    await f.failFirst();
    await f.queue('old', attempts: 30);
    final attempts = f.ackAttempts;
    f.clock = f.clock.add(const Duration(seconds: 6));
    f.failAcks = false;
    await f.sendProof();
    await f.bob.settleReceiptsForTesting();
    expect(f.ackAttempts, attempts);
    await f.bob.retryPendingAckDeliveriesForTesting();
    expect(f.bob.pendingAckDeliveriesForTesting, isEmpty);
  });

  test('an old direct completion cannot release a newer rest epoch', () async {
    final f = await _G9ReceiptRecoveryFixture.create();
    await f.failFirst();
    final failedAt = f.clock;
    f.clock = failedAt.add(const Duration(seconds: 6));
    final entered = Completer<void>();
    final release = Completer<void>();
    f.relay.storeGateFor = (e) {
      if (e.kind != 'direct_message') return null;
      if (!entered.isCompleted) entered.complete();
      return release.future;
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final proof = f.sendProof();
    await entered.future;
    // The old rest expires while the direct send is still in flight. A
    // different conversation fails and starts a distinct epoch.
    f.clock = failedAt.add(const Duration(seconds: 60));
    f.bob.queueReceiptForTesting(
      contactDeviceId: f.peer,
      messageId: 'new-epoch',
      conversationId: 'another-chat',
    );
    await f.bob.settleReceiptsForTesting();
    final attempts = f.ackAttempts;
    f.failAcks = false;
    release.complete();
    await proof;
    await f.bob.retryPendingAckDeliveriesForTesting();
    expect(f.ackAttempts, attempts);
    expect(f.bob.pendingAckDeliveriesForTesting, hasLength(2));
  });
}
