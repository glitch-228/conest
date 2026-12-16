part of 'messenger_controller_test.dart';

class _G9MissingOkSocket implements NostrSocket {
  _G9MissingOkSocket(this.inner, this.shouldOmit);
  final NostrSocket inner;
  final bool Function() shouldOmit;
  int omitted = 0;
  bool reading = false;
  bool closed = false;
  @override
  Stream<String> get messages => inner.messages.where((raw) {
    final message = jsonDecode(raw) as List;
    if (shouldOmit() && message.first == 'OK') {
      omitted++;
      return false;
    }
    return true;
  });
  @override
  void send(String raw) {
    final message = jsonDecode(raw) as List;
    if (message.first == 'REQ') reading = true;
    inner.send(raw);
  }

  @override
  Future<void> close() async {
    closed = true;
    await inner.close();
  }
}

void registerG9NostrTimeoutCases() {
  for (final mode in ['omitted-ok', 'episode']) {
    test(
      'G9 Nostr timeout episode $mode',
      () async {
        final clock = DateTime.utc(2026, 12, 16, 12);
        final network = FakeNostrRelays()..relay('wss://degrading.test');
        final sockets = <_G9MissingOkSocket>[];
        int? faultBoundary;
        final relay = _FakeRelayClient();
        final alice = await _createController(
          relayClient: relay,
          displayName: 'Alice',
          debugBuildId: 'debug-local-nostr-episode',
          nowProvider: () => clock,
          nostrConnector: (url) async {
            final index = sockets.length;
            final socket = _G9MissingOkSocket(
              await network.connect(url),
              () => faultBoundary != null && index < faultBoundary,
            );
            sockets.add(socket);
            return socket;
          },
        );
        final bob = await _createController(
          relayClient: relay,
          displayName: 'Bob',
          nowProvider: () => clock,
          nostrConnector: network.connect,
        );
        addTearDown(alice.dispose);
        addTearDown(bob.dispose);
        await _pairControllers(alice, bob);
        await alice.enableNostrCarrier(relays: ['wss://degrading.test']);
        await bob.enableNostrCarrier(relays: ['wss://degrading.test']);
        for (var i = 0; i < 6; i++) {
          await alice.pollNow();
          await bob.pollNow();
        }
        expect(
          alice.contacts.single.carrierAddress(TransportKind.nostr),
          bob.nostrChannel!.localAddress,
        );
        for (final controller in [alice, bob]) {
          await controller.updateGlobalConnectivity(
            controller.identity!.connectivity.copyWith(
              transportPolicies: {
                for (final kind in TransportKind.values)
                  kind: kind == TransportKind.nostr
                      ? TransportPolicy.automatic
                      : TransportPolicy.disabled,
              },
            ),
          );
        }
        await alice.sendMessage(
          contact: alice.contacts.single,
          body: 'healthy',
        );
        for (
          var i = 0;
          i < 200 &&
              alice.messagesFor(bob.identity!.deviceId).last.state !=
                  DeliveryState.delivered;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(
          alice.messagesFor(bob.identity!.deviceId).last.state,
          DeliveryState.delivered,
        );
        await alice.settleReceiptsForTesting();
        await bob.settleReceiptsForTesting();
        relay.fetchDelay = const Duration(hours: 1);
        faultBoundary = sockets.length;
        final activeReaders = sockets
            .where((s) => s.reading && !s.closed)
            .toList();
        expect(activeReaders, isNotEmpty);
        final trace = mode == 'episode'
            ? alice.beginNostrRouteDiagnostics()
            : null;
        await Future.wait([
          alice.sendMessage(contact: alice.contacts.single, body: 'degraded'),
          if (mode == 'episode')
            alice.sendMessage(
              contact: alice.contacts.single,
              body: 'degraded-two',
            ),
        ]);
        final message = alice.messagesFor(bob.identity!.deviceId).last;
        expect(
          activeReaders.where((s) => s.closed),
          isEmpty,
          reason: 'outbound failure must preserve the separate subscription',
        );
        if (mode == 'omitted-ok' || mode == 'episode') {
          final changed = alice
              .messagesFor(bob.identity!.deviceId)
              .where((m) => m.body == 'degraded' || m.body == 'degraded-two')
              .toList();
          expect(changed, hasLength(mode == 'episode' ? 2 : 1));
          expect(
            changed.map((m) => m.state),
            everyElement(DeliveryState.delivered),
          );
          for (final delivered in changed) {
            expect(
              bob
                  .messagesFor(alice.identity!.deviceId)
                  .where((m) => m.id == delivered.id),
              hasLength(1),
            );
          }
          expect(
            message.state,
            DeliveryState.delivered,
            reason: 'missing relay OK cannot erase a genuine peer receipt',
          );
          expect(
            bob
                .messagesFor(alice.identity!.deviceId)
                .where((m) => m.id == message.id),
            hasLength(1),
          );
          expect(sockets.fold<int>(0, (n, s) => n + s.omitted), greaterThan(0));
          if (mode == 'episode') {
            expect(trace, isNotNull);
            final restEvents = (trace!.toJson()['events'] as List)
                .cast<Map<String, Object>>()
                .where((event) => event['stage'] == 'rest');
            expect(restEvents, isNotEmpty);
            expect(
              restEvents.map((e) => e['value'] as int),
              everyElement(lessThanOrEqualTo(5000000)),
              reason: 'real concurrent sends must share the first timeout rest',
            );
          }
        }
        // A delayed relay result must not create another local message.
        expect(
          alice
              .messagesFor(bob.identity!.deviceId)
              .where((m) => m.id == message.id),
          hasLength(1),
        );
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}
