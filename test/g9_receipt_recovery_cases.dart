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

  bool _closed = false;
  void disposeBob() {
    if (_closed) return;
    _closed = true;
    bob.dispose();
  }

  static Future<_G9ReceiptRecoveryFixture> create({
    bool diagnostics = false,
  }) async {
    final f = _G9ReceiptRecoveryFixture();
    f.alice = await _createController(
      relayClient: f.relay,
      displayName: 'Alice',
      nowProvider: () => f.clock,
    );
    f.bob = await _createController(
      relayClient: f.relay,
      displayName: 'Bob',
      debugBuildId: diagnostics ? 'test@receipt-trace' : null,
      vaultStore: f.vault,
      nowProvider: () => f.clock,
    );
    addTearDown(f.alice.dispose);
    addTearDown(f.disposeBob);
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
    'receipt diagnostic flag is explicit, guarded and scoped to one lab run',
    () async {
      final parsed = DebugRunRequest.fromArgs(const [
        '--debug-run=none',
        '--debug-receipt-diagnostics',
      ])!;
      expect(parsed.receiptDiagnostics, isTrue);
      expect(
        DebugRunRequest.fromArgs(const [
          '--debug-run=none',
        ])!.receiptDiagnostics,
        isFalse,
      );
      final root = _tempDirRemovedAfterTest('conest_receipt_trace_flag_');
      final relay = _FakeRelayClient();
      for (final debug in [false, true]) {
        final controller = await _createController(
          relayClient: relay,
          displayName: 'trace',
          debugBuildId: debug ? 'test@trace' : null,
        );
        addTearDown(controller.dispose);
        for (final requested in [false, true]) {
          var activeAtPath = false;
          final path = await runDebugRequest(
            controller,
            DebugRunRequest(
              what: 'none',
              wait: Duration.zero,
              receiptDiagnostics: requested,
            ),
            defaultReportPath: () async {
              activeAtPath =
                  controller.activeReceiptDiagnosticsForTesting != null;
              return '${root.path}/$debug-$requested.json';
            },
          );
          final report = jsonDecode(File(path).readAsStringSync()) as Map;
          expect(report.containsKey('receiptTrace'), debug && requested);
          expect(activeAtPath, debug && requested);
          expect(controller.activeReceiptDiagnosticsForTesting, isNull);
        }
      }
    },
  );

  Future<(_G9ReceiptRecoveryFixture, MessengerController, GroupRecord)>
  threePeerReceiptFixture() async {
    final f = await _G9ReceiptRecoveryFixture.create(diagnostics: true);
    f.failAcks = false;
    f.relay.fetchDelay = Duration.zero;
    final carol = await _createController(
      relayClient: f.relay,
      displayName: 'Carol',
      nowProvider: () => f.clock,
    );
    addTearDown(carol.dispose);
    await _pairControllers(f.bob, carol);
    final group = await f.bob.createGroup(
      title: 'receipt-probe',
      members: [f.bob.contacts.singleWhere((c) => c.deviceId == f.peer)],
    );
    await Future.wait([
      f.alice.settleReceiptsForTesting(),
      f.bob.settleReceiptsForTesting(),
      carol.settleReceiptsForTesting(),
    ]);
    f.relay.fetchDelay = const Duration(hours: 1);
    f.relay.storedEnvelopes.clear();
    return (f, carol, group);
  }

  test(
    'a stalled direct receipt does not hold first group or unrelated peer receipt',
    () async {
      final (f, carol, group) = await threePeerReceiptFixture();
      final trace = f.bob.beginReceiptDiagnostics()!;
      final firstEntered = Completer<void>();
      final groupEntered = Completer<void>();
      final otherEntered = Completer<void>();
      final release = Completer<void>();
      final attempts = <String, RelayEnvelope>{};
      f.relay.storeGateFor = (envelope) {
        if (envelope.kind != 'ack') return null;
        final id = envelope.acknowledgedMessageId!;
        attempts[id] = envelope;
        if (id == 'direct-first') {
          if (!firstEntered.isCompleted) firstEntered.complete();
          return release.future;
        }
        if (id == 'group-first' && !groupEntered.isCompleted) {
          groupEntered.complete();
        }
        if (id == 'other' && !otherEntered.isCompleted) otherEntered.complete();
        return null;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      f.bob.queueReceiptForTesting(
        contactDeviceId: f.peer,
        messageId: 'direct-first',
        conversationId: 'direct-chat',
      );
      await firstEntered.future.timeout(const Duration(seconds: 5));
      f.clock = f.clock.add(const Duration(seconds: 30));
      final queuedAt = f.clock;
      f.bob.queueReceiptForTesting(
        contactDeviceId: f.peer,
        messageId: 'direct-next',
        conversationId: 'direct-chat',
      );
      f.bob.queueReceiptForTesting(
        contactDeviceId: f.peer,
        messageId: 'group-first',
        conversationId: group.groupId,
      );
      f.bob.queueReceiptForTesting(
        contactDeviceId: carol.identity!.deviceId,
        messageId: 'other',
        conversationId: 'other-chat',
      );
      try {
        await Future.wait([
          groupEntered.future,
          otherEntered.future,
        ]).timeout(const Duration(seconds: 5));
        expect(
          attempts.keys,
          containsAll(['direct-first', 'group-first', 'other']),
        );
        expect(attempts.containsKey('direct-next'), isFalse);
        final diagnostic = trace.toJson();
        final receipts = diagnostic['receipts'] as List;
        expect(receipts[1]['queuedDuringWorker'], 1);
        expect(receipts[1].containsKey('firstDispatchUs'), isFalse);
        expect(receipts[2]['firstDispatchUs'], isA<int>());
        expect(receipts[3]['firstDispatchUs'], isA<int>());
        expect(
          (diagnostic['attempts'] as List).first.containsKey('end'),
          isFalse,
        );
        expect(
          (diagnostic['clockShiftUs'] as Map)['max'],
          greaterThan(29000000),
        );
        expect(attempts['group-first']!.createdAt, queuedAt);
        expect(attempts['other']!.createdAt, queuedAt);
        expect(
          release.isCompleted,
          isFalse,
          reason: 'independent conversations progressed before the held send',
        );
        f.clock = f.clock.add(const Duration(seconds: 30));
      } finally {
        release.complete();
        await f.bob.settleReceiptsForTesting();
      }
      expect(attempts['direct-next']!.createdAt, f.clock);
      expect(f.bob.pendingAckDeliveriesForTesting, isEmpty);
    },
  );

  test(
    'a failed peer rests direct and first group receipts but not unrelated peer',
    () async {
      final (f, carol, group) = await threePeerReceiptFixture();
      final trace = f.bob.beginReceiptDiagnostics()!;
      final attempts = <RelayEnvelope>[];
      f.relay.shouldFailStore = (_, _, _, _, envelope) {
        if (envelope.kind != 'ack') return false;
        attempts.add(envelope);
        return envelope.recipientDeviceId == f.peer;
      };
      await f.queue('failed-first');
      final failedAttempts = attempts.length;
      expect(failedAttempts, greaterThan(0));
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.relay.shouldFailStore = (_, _, _, _, envelope) {
        if (envelope.kind == 'ack') attempts.add(envelope);
        return false;
      };
      for (final (id, conversation) in [
        ('fresh-direct', 'recovery-chat'),
        ('first-group', group.groupId),
      ]) {
        f.bob.queueReceiptForTesting(
          contactDeviceId: f.peer,
          messageId: id,
          conversationId: conversation,
        );
      }
      f.bob.queueReceiptForTesting(
        contactDeviceId: carol.identity!.deviceId,
        messageId: 'healthy-other',
        conversationId: 'other-chat',
      );
      await f.bob.settleReceiptsForTesting();
      expect(
        attempts.skip(failedAttempts).map((e) => e.acknowledgedMessageId),
        ['healthy-other'],
      );
      expect(
        f.bob.pendingAckDeliveriesForTesting.map(
          (e) => e.acknowledgedMessageId,
        ),
        containsAll(['failed-first', 'fresh-direct', 'first-group']),
      );
      final diagnostic = trace.toJson();
      final receipts = diagnostic['receipts'] as List;
      expect(receipts[1]['restEpoch'], receipts[2]['restEpoch']);
      expect(receipts[1]['restRemainingMs'], 54000);
      expect(receipts[1]['firstRest'], isA<Map>());
      expect(receipts[2].containsKey('firstDispatchUs'), isFalse);
      expect(receipts[3]['firstDispatchUs'], isA<int>());
      // Clearing network failure does not bypass the established dead-peer
      // rest. Once the original deadline passes, both conversations run.
      f.clock = f.clock.add(const Duration(seconds: 55));
      await f.bob.retryPendingAckDeliveriesForTesting(force: true);
      await f.bob.settleReceiptsForTesting();
      expect(
        attempts.skip(failedAttempts).map((e) => e.acknowledgedMessageId),
        containsAll(['healthy-other', 'first-group']),
      );
      expect(f.bob.pendingAckDeliveriesForTesting, isEmpty);
    },
  );

  test(
    'earlier direct and group receipt waits delay their own next receipts together',
    () async {
      final (f, carol, group) = await threePeerReceiptFixture();
      final trace = f.bob.beginReceiptDiagnostics()!;
      final entered = {
        'prior-direct': Completer<void>(),
        'prior-group': Completer<void>(),
      };
      final healthyEntered = Completer<void>();
      final release = Completer<void>();
      final attempts = <String, RelayEnvelope>{};
      f.relay.storeGateFor = (envelope) {
        if (envelope.kind != 'ack') return null;
        final id = envelope.acknowledgedMessageId!;
        attempts[id] = envelope;
        if (entered[id] case final gate?) {
          if (!gate.isCompleted) gate.complete();
          return release.future;
        }
        if (id == 'healthy' && !healthyEntered.isCompleted) {
          healthyEntered.complete();
        }
        return null;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      for (final (id, conversation) in [
        ('prior-direct', 'direct-chat'),
        ('prior-group', group.groupId),
      ]) {
        f.bob.queueReceiptForTesting(
          contactDeviceId: f.peer,
          messageId: id,
          conversationId: conversation,
        );
      }
      await Future.wait(
        entered.values.map((gate) => gate.future),
      ).timeout(const Duration(seconds: 5));
      f.clock = f.clock.add(const Duration(seconds: 30));
      for (final (id, conversation) in [
        ('text-direct', 'direct-chat'),
        ('first-text-group', group.groupId),
      ]) {
        f.bob.queueReceiptForTesting(
          contactDeviceId: f.peer,
          messageId: id,
          conversationId: conversation,
        );
      }
      f.bob.queueReceiptForTesting(
        contactDeviceId: carol.identity!.deviceId,
        messageId: 'healthy',
        conversationId: 'other-chat',
      );
      try {
        await healthyEntered.future.timeout(const Duration(seconds: 5));
        expect(attempts.containsKey('text-direct'), isFalse);
        expect(attempts.containsKey('first-text-group'), isFalse);
        final receipts = trace.toJson()['receipts'] as List;
        expect(receipts[2]['queuedDuringWorker'], 1);
        expect(receipts[3]['queuedDuringWorker'], 2);
        expect(receipts[2].containsKey('firstDispatchUs'), isFalse);
        expect(receipts[3].containsKey('firstDispatchUs'), isFalse);
        expect(receipts[4]['firstDispatchUs'], isA<int>());
        expect(attempts['healthy']!.createdAt, f.clock);
        expect(
          f.bob.pendingAckDeliveriesForTesting.map(
            (entry) => entry.acknowledgedMessageId,
          ),
          containsAll([
            'prior-direct',
            'prior-group',
            'text-direct',
            'first-text-group',
          ]),
        );
        f.clock = f.clock.add(const Duration(seconds: 30));
      } finally {
        release.complete();
        await f.bob.settleReceiptsForTesting();
      }
      expect(attempts['text-direct']!.createdAt, f.clock);
      expect(attempts['first-text-group']!.createdAt, f.clock);
      expect(f.bob.pendingAckDeliveriesForTesting, isEmpty);
    },
  );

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
    'direct recovery wakes a group receipt that already rested for that peer',
    () async {
      final f = await _G9ReceiptRecoveryFixture.create();
      final peer = f.bob.identity!.deviceId;
      f.relay.fetchDelay = Duration.zero;
      f.failAcks = false;
      final group = await f.alice.createGroup(
        title: 'Recovery',
        members: f.alice.contacts,
      );
      await f.bob.pollNow();
      await f.alice.pollNow();
      await f.bob.settleReceiptsForTesting();
      f.relay.fetchDelay = const Duration(hours: 1);
      f.relay.storedEnvelopes.clear();
      f.failAcks = true;
      await f.failFirst();
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.failAcks = false;
      await f.alice.sendGroupMessage(groupId: group.groupId, body: 'queued');
      ChatMessage sent() => f.alice
          .messagesForGroup(group.groupId)
          .singleWhere((message) => message.body == 'queued');
      final id = sent().id;
      final packet = f.relay.storedEnvelopes.firstWhere(
        (e) => e.messageId == id,
      );
      await f.bob.processEnvelopesForTesting([
        packet,
      ], route: MessageRoute.lanDirect);
      await f.bob.settleReceiptsForTesting();
      expect(
        f.bob.messagesForGroup(group.groupId).where((m) => m.id == id),
        hasLength(1),
      );
      expect(
        f.bob.pendingAckDeliveriesForTesting.map(
          (e) => e.acknowledgedMessageId,
        ),
        containsAll(['old', id]),
      );
      await f.sendProof();
      await f.bob.settleReceiptsForTesting();
      // A successful network handoff alone cannot confirm the group message.
      expect(sent().recipientStates[peer]!.awaitsRecipientAck, isTrue);
      final receipts = f.relay.storedEnvelopes
          .where((e) => e.kind == 'ack' && e.acknowledgedMessageId == id)
          .toList();
      expect(
        receipts,
        isNotEmpty,
        reason: 'the group queue must wake without polling',
      );
      f.clock = f.clock.add(const Duration(milliseconds: 25));
      await f.alice.processEnvelopesForTesting([
        receipts.first,
      ], route: MessageRoute.lanDirect);
      expect(sent().recipientStates[peer], DeliveryState.delivered);
      expect(
        sent().routeTrace.any(
          (t) =>
              t.receiptDeviceId == peer &&
              t.mark == MessageRouteMark.confirmed &&
              t.observedAt == f.clock,
        ),
        isTrue,
      );
    },
  );

  test(
    'a recovery completing after disposal cannot wake deferred chats',
    () async {
      final f = await _G9ReceiptRecoveryFixture.create();
      await f.failFirst();
      f.clock = f.clock.add(const Duration(seconds: 6));
      f.failAcks = false;
      f.bob.queueReceiptForTesting(
        contactDeviceId: f.peer,
        messageId: 'deferred',
        conversationId: 'other-chat',
      );
      await f.bob.settleReceiptsForTesting();
      final entered = Completer<void>();
      final release = Completer<void>();
      final attempts = <String>[];
      f.relay.storeGateFor = (envelope) {
        if (envelope.kind != 'ack') return null;
        attempts.add(envelope.acknowledgedMessageId!);
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      try {
        await f.sendProof();
        await entered.future.timeout(const Duration(seconds: 5));
        f.disposeBob();
      } finally {
        release.complete();
      }
      await f.bob.settleReceiptsForTesting();
      expect(attempts, isNotEmpty);
      expect(attempts, everyElement('old'));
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
      f.bob.contacts.single.routing.copyWith(lanEnabled: false),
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
