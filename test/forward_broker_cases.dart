part of 'messenger_controller_test.dart';

class _ForwardVault extends _MemoryVaultStore {
  final queued = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> save(VaultSnapshot snapshot) async {
    if (snapshot.pendingForwards.isNotEmpty && !queued.isCompleted) {
      queued.complete();
      await release.future;
    }
    await super.save(snapshot);
  }
}

class _ReplyVault extends _MemoryVaultStore {
  final queued = <String>{};

  @override
  Future<void> save(VaultSnapshot snapshot) async {
    for (final entry in snapshot.pendingForwards) {
      if (entry.fromDeviceId.startsWith('iroh:')) {
        queued.add(entry.envelope.messageId);
      }
    }
    await super.save(snapshot);
  }
}

class _ForwardFixture {
  final relay = _FakeRelayClient();
  final network = _InProcessIrohNetwork();
  late final MessengerController holder;
  late final MessengerController client;
  late TransportRegistry registry;
  var now = DateTime.now().toUtc();
  final entered = Completer<void>();
  final release = Completer<void>();
  final attempts = <String>[];
  static const first = 'first.example.org';
  static const second = 'second.example.org';
  static const target = 'dev-remote';
  final endpoint = 'a' * 64;
  int sequence = 0;

  Future<void> start({bool sibling = false, VaultStore? vault}) async {
    holder = await _createController(
      relayClient: relay,
      displayName: 'Holder',
      vaultStore: vault,
      nowProvider: () => now,
      transportRegistryFactory: (identity) async =>
          registry = (await network.registry(identity))!,
    );
    addTearDown(holder.dispose);
    client = await _createController(
      relayClient: relay,
      displayName: 'Client',
      nowProvider: () => now,
      transportRegistryFactory: network.registry,
    );
    addTearDown(client.dispose);
    if (sibling) {
      final qr = await client.startLinkAsNewDevice();
      await holder.startLinkFromQrCode(qr);
      await _waitForIroh(
        () => holder.linkCode != null && client.linkCode != null,
      );
      await client.confirmLinkCode();
      await holder.confirmLinkCode();
      await _waitForIroh(
        () =>
            client.linkState == LinkState.linked &&
            holder.ownDevices.isNotEmpty &&
            client.ownDevices.isNotEmpty,
      );
    } else {
      await _pairControllers(client, holder);
      await consent(true);
    }
    addTearDown(unblock);
    relay.storeGateFor = (envelope) {
      if (envelope.recipientDeviceId != target || entered.isCompleted) {
        return null;
      }
      entered.complete();
      return release.future;
    };
    relay.shouldFailStore = (host, _, _, _, envelope) {
      if (envelope.recipientDeviceId != target) return false;
      attempts.add(host);
      return host == first;
    };
  }

  void unblock() {
    if (!release.isCompleted) release.complete();
  }

  Future<void> consent(bool value) {
    final peer = holder.contacts.single;
    return holder.updateContactRoutingPreferences(
      peer.deviceId,
      peer.routing.copyWith(carryForContact: value),
    );
  }

  Future<void> reply(String id) async {
    final inner = RelayEnvelope(
      kind: 'direct_message',
      messageId: id,
      conversationId: 'c',
      senderAccountId: 'acc-remote',
      senderDeviceId: target,
      recipientDeviceId: client.identity!.deviceId,
      createdAt: now,
      nonceBase64: base64Encode(Uint8List(12)),
      ciphertextBase64: base64Encode(Uint8List(4)),
      macBase64: base64Encode(Uint8List(16)),
    );
    final bridge = network.bridges[holder.identity!.irohEndpointId!]!;
    bridge._inbound.add(
      IrohBridgeInbound(
        senderEndpointId: endpoint,
        bytes: Uint8List.fromList(
          utf8.encode(
            jsonEncode({'conestForwarded': 1, 'envelope': inner.toJson()}),
          ),
        ),
        relayed: false,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    await holder.flushPendingChanges();
  }

  Future<void> request({bool iroh = false, bool onlyFirst = false}) async {
    final me = client.identity!;
    final peer = client.ownDevices.isEmpty
        ? client.contacts.single
        : client.ownDevices.single;
    final crypto = CryptoService(identityProvider: () => me);
    final inner = RelayEnvelope(
      kind: 'direct_message',
      messageId: 'held-forward',
      conversationId: 'c',
      senderAccountId: me.accountId,
      senderDeviceId: me.deviceId,
      recipientDeviceId: target,
      createdAt: now,
      nonceBase64: base64Encode(Uint8List(12)),
      ciphertextBase64: base64Encode(Uint8List(4)),
      macBase64: base64Encode(Uint8List(16)),
    );
    final envelope = await crypto.encryptPayloadEnvelope(
      kind: 'forward_request',
      messageId: 'fwd-${++sequence}',
      conversationId: crypto.conversationIdFor(peer.deviceId),
      senderAccountId: me.accountId,
      senderDeviceId: me.deviceId,
      recipientDeviceId: peer.deviceId,
      contact: peer,
      createdAt: now,
      plaintext: jsonEncode({
        'v': 1,
        'to': target,
        'envelope': inner.toJson(),
        'hints': {
          if (iroh) 'iroh': endpoint,
          'routes': [
            for (final host in [first, if (!onlyFirst && !iroh) second])
              PeerEndpoint(
                kind: PeerRouteKind.relay,
                host: host,
                port: defaultRelayPort,
              ).toJson(),
          ],
        },
      }),
    );
    relay.deliverDirectly(peer.deviceId, envelope);
    await holder.pollNow();
  }
}

void registerForwardBrokerCases() {
  group('forward broker', () {
    test('opt-out during the vault write prevents the first store', () async {
      final f = _ForwardFixture();
      final vault = _ForwardVault();
      await f.start(vault: vault);
      f.unblock();
      final request = f.request();
      await vault.queued.future.timeout(const Duration(seconds: 5));
      final off = f.consent(false);
      vault.release.complete();
      await Future.wait([off, request]);
      await Future<void>.delayed(Duration.zero);
      expect(f.holder.pendingForwardsForTesting, isEmpty);
      expect(f.entered.isCompleted, isFalse);
    });

    test(
      'only one attempt owns a held request across the scheduled drain',
      () async {
        final f = _ForwardFixture();
        await f.start();
        await f.request();
        await f.entered.future.timeout(const Duration(seconds: 5));
        await f.holder.retryUnacknowledgedMessagesNow();
        await Future<void>.delayed(Duration.zero);
        expect(f.attempts, isEmpty);
        f.unblock();
        await _waitForIroh(() => f.holder.pendingForwardsForTesting.isEmpty);
        expect(f.attempts, [_ForwardFixture.first, _ForwardFixture.second]);
      },
    );

    test(
      'opt-out stops the next hinted store even after consent returns',
      () async {
        final f = _ForwardFixture();
        await f.start();
        await f.request();
        await f.entered.future.timeout(const Duration(seconds: 5));
        await f.consent(false);
        await f.consent(true);
        f.unblock();
        await _waitForIroh(() => f.attempts.isNotEmpty);
        expect(f.attempts, [_ForwardFixture.first]);
        expect(f.holder.pendingForwardsForTesting, isEmpty);
      },
    );

    test('a held completion cannot settle a new same-id request', () async {
      final f = _ForwardFixture();
      await f.start();
      await f.request();
      await f.entered.future.timeout(const Duration(seconds: 5));
      await f.consent(false);
      await f.consent(true);
      await f.request(onlyFirst: true);
      await _waitForIroh(
        () => f.holder.pendingForwardsForTesting.singleOrNull?.attempts == 1,
      );
      final replacement = f.holder.pendingForwardsForTesting.single;
      f.unblock();
      await _waitForIroh(() => f.attempts.length >= 2);
      expect(f.holder.pendingForwardsForTesting.single, same(replacement));
      expect(f.attempts, [_ForwardFixture.first, _ForwardFixture.first]);
    });

    test('revocation retires a confirmed sibling during a store', () async {
      final f = _ForwardFixture();
      await f.start(sibling: true);
      await f.request();
      await f.entered.future.timeout(const Duration(seconds: 5));
      await f.holder.revokeAccountDevice(f.client.identity!.deviceId);
      f.unblock();
      await _waitForIroh(() => f.attempts.isNotEmpty);
      f.now = f.now.add(const Duration(minutes: 20));
      await f.holder.retryUnacknowledgedMessagesNow();
      await Future<void>.delayed(Duration.zero);
      expect(f.attempts, [_ForwardFixture.first]);
      expect(f.holder.pendingForwardsForTesting, isEmpty);
    });

    for (final change in ['opt-out', 'profile reload', 'none']) {
      test('return permission after $change', () async {
        final vault = _ReplyVault();
        final f = _ForwardFixture();
        await f.start(vault: vault);
        f.unblock();
        await f.request();
        await _waitForIroh(
          () =>
              f.attempts.isNotEmpty &&
              f.holder.pendingForwardsForTesting.isEmpty,
        );
        await f.holder.flushPendingChanges();
        if (change == 'opt-out') {
          await f.consent(false);
          await f.consent(true);
        } else if (change == 'profile reload') {
          await f.holder.initialize(requireUnlock: true);
        }
        await f.reply('return');
        expect(vault.queued, change == 'none' ? {'return'} : isEmpty);
        expect(f.holder.contacts.single.routing.carryForContact, isTrue);
      });
    }

    test(
      'an expired row cannot discard a fresh same-id row on restore',
      () async {
        final vault = _MemoryVaultStore();
        final f = _ForwardFixture();
        await f.start(vault: vault);
        f.unblock();
        await f.request(onlyFirst: true);
        await _waitForIroh(
          () => f.holder.pendingForwardsForTesting.singleOrNull?.attempts == 1,
        );
        await f.holder.flushPendingChanges();
        final fresh = f.holder.pendingForwardsForTesting.single;
        final expired = PendingForward(
          fromDeviceId: fresh.fromDeviceId,
          toDeviceId: fresh.toDeviceId,
          envelope: fresh.envelope,
          hints: fresh.hints,
          receivedAt: f.now.subtract(const Duration(days: 8)),
        );
        vault._snapshot = vault._snapshot.copyWith(
          pendingForwards: [expired, fresh],
        );
        await f.holder.initialize(requireUnlock: true);
        await f.holder.retryUnacknowledgedMessagesNow();
        await Future<void>.delayed(Duration.zero);
        expect(f.holder.pendingForwardsForTesting, [same(fresh)]);
      },
    );

    for (final issued in [true, false]) {
      test(
        'Iroh retirement preserves issued acceptance $issued without redial',
        () async {
          final f = _ForwardFixture();
          await f.start();
          f.network.bridges[f.endpoint] = _InProcessIrohBridge(
            f.network,
            f.endpoint,
          );
          final dial = Completer<void>();
          final finish = Completer<void>();
          addTearDown(() {
            if (!finish.isCompleted) finish.complete();
          });
          f.network.holdEnvelope = (envelope) async {
            if (envelope.recipientDeviceId != _ForwardFixture.target) {
              return false;
            }
            if (!dial.isCompleted) dial.complete();
            await finish.future;
            if (!issued) throw StateError('First stream refused.');
            return true;
          };
          f.unblock();
          await f.request(iroh: true);
          await dial.future.timeout(const Duration(seconds: 5));
          final original = f.holder.pendingForwardsForTesting.single;
          f.registry.register(f.registry.adapterFor(TransportKind.iroh)!);
          finish.complete();
          await Future<void>.delayed(Duration.zero);
          if (issued) {
            expect(f.holder.pendingForwardsForTesting, isEmpty);
          } else {
            expect(f.holder.pendingForwardsForTesting, [same(original)]);
            expect(original.attempts, 0);
            expect(original.lastAttemptAt, isNull);
          }
          expect(
            f.network.hintsSent.where((hint) => hint.$2 == f.endpoint),
            hasLength(1),
          );
        },
      );
    }

    test(
      'Iroh replacement retires fallback, a fresh retry uses the current default',
      () async {
        final f = _ForwardFixture();
        await f.start();
        await f.request(iroh: true);
        await f.entered.future.timeout(const Duration(seconds: 5));
        final iroh = f.registry.adapterFor(TransportKind.iroh)!;
        f.registry.register(iroh);
        f.unblock();
        await _waitForIroh(() => f.attempts.isNotEmpty);
        Iterable<Object> issued() =>
            f.network.hintsSent.where((hint) => hint.$2 == f.endpoint);
        expect(issued(), isEmpty);
        final retained = f.holder.pendingForwardsForTesting.single;
        expect(retained.attempts, 0);
        expect(retained.lastAttemptAt, isNull);
        await f.holder.retryUnacknowledgedMessagesNow();
        await _waitForIroh(() => issued().isNotEmpty);
        expect(f.holder.pendingForwardsForTesting.single.attempts, 1);
        expect(f.attempts, [_ForwardFixture.first, _ForwardFixture.first]);
      },
    );
  });
}
