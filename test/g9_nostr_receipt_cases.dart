part of 'messenger_controller_test.dart';

// Captures the publisher connection, not the ephemeral gift-wrap author.
class _G9ReceiptSocket implements NostrSocket {
  _G9ReceiptSocket(this.inner, this.published, this.sentAt, this.now);
  final NostrSocket inner;
  final List<NostrEvent> published;
  final List<DateTime> sentAt;
  final DateTime Function() now;
  @override
  Stream<String> get messages => inner.messages;
  @override
  Future<void> close() => inner.close();
  @override
  void send(String message) {
    final decoded = jsonDecode(message) as List;
    if (decoded.first == 'EVENT') {
      sentAt.add(now());
      published.add(
        NostrEvent.fromJson(Map<String, Object?>.from(decoded[1] as Map))!,
      );
    }
    inner.send(message);
  }
}

void _g9NostrReceiptTests() {
  group('G9 Nostr receipt limiter', () {
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        done(),
        isTrue,
        reason: 'authenticated carrier event did not arrive',
      );
    }

    for (final mode in ['control', 'blocked', 'rejected']) {
      final blocked = mode == 'blocked';
      final rejected = mode == 'rejected';
      test(
        blocked
            ? 'admission refusals keep the burst durable until relay recovery'
            : rejected
            ? 'on-wire rejection still consumes the receipt allowance'
            : 'successful control confirms an inbound burst over Nostr',
        () async {
          var clock = DateTime.utc(2026, 12, 14, 12);
          DateTime now() => clock;
          final nostr = FakeNostrRelays()..relay('wss://receipts.test');
          final published = <NostrEvent>[];
          final sentAt = <DateTime>[];
          final relay = _FakeRelayClient();
          final vault = _MemoryVaultStore();
          final alice = await _createController(
            relayClient: relay,
            displayName: 'Alice',
            nowProvider: now,
            nostrConnector: nostr.connect,
          );
          final bob = await _createController(
            relayClient: relay,
            displayName: 'Bob',
            vaultStore: vault,
            nowProvider: now,
            nostrConnector: (url) async => _G9ReceiptSocket(
              await nostr.connect(url),
              published,
              sentAt,
              now,
            ),
          );
          addTearDown(alice.dispose);
          addTearDown(bob.dispose);
          await _pairControllers(alice, bob);
          await alice.enableNostrCarrier(relays: ['wss://receipts.test']);
          await bob.enableNostrCarrier(relays: ['wss://receipts.test']);
          for (var i = 0; i < 6; i++) {
            await alice.pollNow();
            await bob.pollNow();
          }
          expect(
            bob.contacts.single.carrierAddress(TransportKind.nostr),
            alice.nostrChannel!.localAddress,
          );
          expect(
            bob.contacts.single.featureCapabilities,
            contains(ApplicationCapability.batchedAcksV1),
          );
          await bob.settleReceiptsForTesting();
          expect(bob.pendingAckDeliveriesForTesting, isEmpty);

          // The sender uses the in-memory relay to construct authenticated
          // envelopes, so no unrelated gift wraps enter the publish counter.
          final aliceAddress = alice.nostrChannel!.localAddress!;
          await alice.updateGlobalConnectivity(
            alice.identity!.connectivity.copyWith(
              transportPolicies: {
                for (final kind in TransportKind.values)
                  kind: kind == TransportKind.nostr
                      ? TransportPolicy.disabled
                      : TransportPolicy.automatic,
              },
            ),
          );
          // Keep Alice's advertised address on Bob; changes are not polled.
          relay.storedEnvelopes.clear();
          relay.fetchDelay = const Duration(hours: 1);
          for (var i = 0; i < 80; i++) {
            await alice.sendMessage(
              contact: alice.contacts.single,
              body: 'g9-$i',
            );
          }
          final inbound = <String, RelayEnvelope>{
            for (final e in relay.storedEnvelopes)
              if (e.kind == 'direct_message' &&
                  e.recipientDeviceId == bob.identity!.deviceId)
                e.messageId: e,
          }.values.toList();
          expect(inbound, hasLength(80));

          final limiter = NetworkLimiter(
            NetworkBudgets.nostrRelay,
            now: now,
            timer: (after, callback) => Timer(Duration.zero, () {
              clock = clock.add(after);
              callback();
            }),
          );
          addTearDown(limiter.close);
          await bob.nostrChannel!.stop();
          bob.nostrChannel!.relayLimiterForTesting = (_) => limiter;
          bob.nostrChannel!.start();
          if (blocked) limiter.pushedBack(retryAfter: const Duration(hours: 1));
          if (rejected) {
            nostr.relay('wss://receipts.test').rejectWith = 'invalid: rejected';
          }
          await bob.updateGlobalConnectivity(
            bob.identity!.connectivity.copyWith(
              transportPolicies: {
                for (final kind in TransportKind.values)
                  kind: kind == TransportKind.nostr
                      ? TransportPolicy.automatic
                      : TransportPolicy.disabled,
              },
            ),
          );
          published.clear();
          sentAt.clear();
          final sentBefore = bob.receiptEnvelopesSent;
          await bob.processEnvelopesForTesting(
            inbound,
            route: MessageRoute.nostrCarrier,
          );
          expect(
            bob
                .messagesFor(alice.identity!.deviceId)
                .where((m) => m.body.startsWith('g9-')),
            hasLength(80),
          );
          if (rejected) {
            expect(published, isNotEmpty);
            expect(bob.receiptEnvelopesSent, sentBefore);
            expect(bob.pendingAckDeliveriesForTesting, hasLength(80));
            expect(
              bob.pendingAckDeliveriesForTesting.any((e) => e.attempts > 1),
              isTrue,
              reason: 'wire rejection was treated as unsent admission',
            );
            for (final entry in bob.pendingAckDeliveriesForTesting) {
              bob.queueReceiptForTesting(
                contactDeviceId: entry.targetDeviceId,
                messageId: entry.acknowledgedMessageId,
                conversationId: entry.conversationId,
                attempts: 29,
                send: false,
              );
            }
            for (var i = 0; i < 2; i++) {
              clock = clock.add(const Duration(seconds: 61));
              await bob.retryPendingAckDeliveriesForTesting(force: false);
            }
            expect(
              bob.pendingAckDeliveriesForTesting.length,
              lessThan(80),
              reason: 'actual failed sends bypassed the existing attempt cap',
            );
            expect(bob.receiptEnvelopesSent, sentBefore);
            return;
          }
          if (blocked) {
            for (var attempt = 0; attempt < 3; attempt++) {
              expect(
                published,
                isEmpty,
                reason: 'limiter refusal reached relay publication',
              );
              expect(bob.receiptEnvelopesSent, sentBefore);
              expect(
                bob.pendingAckDeliveriesForTesting,
                hasLength(80),
                reason: 'refused admission discarded receipt obligations',
              );
              await bob.flushPendingChanges();
              expect(vault._snapshot.pendingAckDeliveries, hasLength(80));
              expect(
                bob.pendingAckDeliveriesForTesting.map((e) => e.targetDeviceId),
                everyElement(alice.identity!.deviceId),
              );
              if (attempt == 0) {
                // Simulate an existing near-cap obligation, without 29 slow
                // retries. Deferring admission must not exhaust its allowance.
                for (final entry in bob.pendingAckDeliveriesForTesting) {
                  bob.queueReceiptForTesting(
                    contactDeviceId: entry.targetDeviceId,
                    messageId: entry.acknowledgedMessageId,
                    conversationId: entry.conversationId,
                    attempts: 29,
                    send: false,
                  );
                }
              }
              clock = clock.add(const Duration(seconds: 61));
              await bob.retryPendingAckDeliveriesForTesting(force: false);
            }
            clock = clock.add(const Duration(hours: 1));
            await bob.retryPendingAckDeliveriesForTesting(force: false);
          }
          expect(bob.pendingAckDeliveriesForTesting, isEmpty);
          await bob.flushPendingChanges();
          expect(vault._snapshot.pendingAckDeliveries, isEmpty);
          expect(bob.receiptEnvelopesSent - sentBefore, inInclusiveRange(3, 5));
          expect(published, hasLength(bob.receiptEnvelopesSent - sentBefore));
          for (var i = 1; i < sentAt.length; i++) {
            expect(
              sentAt[i].difference(sentAt[i - 1]),
              greaterThanOrEqualTo(NetworkBudgets.nostrRelay.gap),
            );
          }
          expect(
            published.map((e) => e.pubkey),
            everyElement(isNot(bob.nostrChannel!.publicKey)),
          );
          expect(
            published.map((e) => e.tags.singleWhere((t) => t.first == 'p')[1]),
            everyElement(NostrAddress.tryParse(aliceAddress)!.publicKey),
          );
          // Restart the sender's read channel without changing its carrier key.
          await alice.updateGlobalConnectivity(
            alice.identity!.connectivity.copyWith(
              transportPolicies: {
                for (final kind in TransportKind.values)
                  kind: kind == TransportKind.nostr
                      ? TransportPolicy.automatic
                      : TransportPolicy.disabled,
              },
            ),
          );
          await until(
            () => alice
                .messagesFor(bob.identity!.deviceId)
                .where((m) => m.body.startsWith('g9-'))
                .every((m) => m.state == DeliveryState.delivered),
          );
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }
  });
}
