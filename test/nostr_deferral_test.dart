import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/limits/network_budgets.dart';
import 'package:conest/src/limits/network_limiter.dart';
import 'package:conest/src/nostr/relay.dart';
import 'package:conest/src/nostr/secp256k1.dart';
import 'package:conest/src/nostr_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_nostr_relay.dart';

class _PublishCounter implements NostrSocket {
  _PublishCounter(this.inner, this.count);
  final NostrSocket inner;
  final void Function() count;
  @override
  Stream<String> get messages => inner.messages;
  @override
  Future<void> close() => inner.close();
  @override
  void send(String message) {
    if ((jsonDecode(message) as List).first == 'EVENT') count();
    inner.send(message);
  }
}

void main() {
  for (final mixed in [false, true]) {
    test(
      mixed
          ? 'mixed relay outcomes cannot claim zero publication'
          : 'all refused relay turns preserve admission proof and retry time',
      () async {
        final clock = DateTime.utc(2026, 12, 14);
        final relays = FakeNostrRelays()..relay('wss://first.test');
        relays.relay('wss://second.test').rejectWith = 'invalid: rejected';
        var publications = 0;
        final limiters = <NetworkLimiter>[];
        final channel = NostrCarrierChannel(
          secretKey: Secp256k1.generateSecretKey(),
          relays: [Uri.parse('wss://first.test')],
          connector: (url) async =>
              _PublishCounter(await relays.connect(url), () => publications++),
          now: () => clock,
          onFrame: (_, _) {},
        );
        channel.relayLimiterForTesting = (url) {
          final limiter = NetworkLimiter(
            NetworkBudgets.nostrRelay,
            now: () => clock,
          );
          if (!mixed || url.host == 'first.test') {
            limiter.pushedBack(retryAfter: const Duration(minutes: 1));
          }
          limiters.add(limiter);
          return limiter;
        };
        addTearDown(() async {
          await channel.stop();
          for (final limiter in limiters) {
            limiter.close();
          }
        });
        channel.start();
        final address = NostrAddress(
          publicKey: hexEncode(
            Secp256k1.publicKey(Secp256k1.generateSecretKey()),
          ),
          relays: [
            Uri.parse('wss://first.test'),
            Uri.parse('wss://second.test'),
          ],
        ).encode();
        await expectLater(
          channel.sendFrame(address, Uint8List.fromList([1])),
          mixed
              ? throwsA(isA<NostrCarrierRateLimited>())
              : throwsA(
                  isA<LimiterRefused>()
                      .having(
                        (error) => error.sendAttempted,
                        'sendAttempted',
                        isFalse,
                      )
                      .having(
                        (error) => error.retryIn,
                        'retryIn',
                        greaterThanOrEqualTo(const Duration(minutes: 1)),
                      ),
                ),
        );
        expect(publications, mixed ? 1 : 0);
      },
    );
  }
}
