import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/carrier.dart';
import 'package:conest/src/error_history.dart';
import 'package:conest/src/limits/network_budgets.dart';
import 'package:conest/src/limits/network_limiter.dart';
import 'package:conest/src/models.dart';
import 'package:conest/src/network_errors.dart';
import 'package:conest/src/nostr/event.dart';
import 'package:conest/src/nostr/relay.dart';
import 'package:conest/src/nostr/secp256k1.dart';
import 'package:conest/src/nostr_carrier.dart';
import 'package:conest/src/transport.dart';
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

// Deliberately count at the socket boundary, independently of relay storage.
class _PublishSocket implements NostrSocket {
  final incoming = StreamController<String>.broadcast();
  int publications = 0;
  String? eventId;

  @override
  Stream<String> get messages => incoming.stream;

  @override
  void send(String raw) {
    final message = jsonDecode(raw) as List;
    if (message.first != 'EVENT') return;
    publications++;
    eventId = (message[1] as Map)['id'] as String;
  }

  void ok(String id, {bool accepted = true, String message = ''}) =>
      incoming.add(jsonEncode(['OK', id, accepted, message]));

  @override
  Future<void> close() => incoming.close();
}

// Framing and transport aggregation run normally; only the outer seal is a stub.
class _FixtureSealer implements CarrierSealer {
  @override
  Future<Uint8List> seal(
    TransportKind kind,
    String peer,
    Uint8List envelope,
  ) async => envelope;

  @override
  bool acceptsSender(TransportKind kind, String sender) => false;

  @override
  Future<({String peerDeviceId, Uint8List envelope})?> open(
    TransportKind kind,
    String sender,
    Uint8List sealed,
  ) async => null;
}

class _PublishResult {
  _PublishResult(Future<void> future) {
    unawaited(
      future
          .then<void>(
            (_) {
              succeeded = true;
            },
            onError: (Object error) {
              failure = error;
            },
          )
          .whenComplete(() => done = true),
    );
  }

  bool done = false;
  bool succeeded = false;
  Object? failure;
}

NostrEvent _event(int index) => NostrEvent.sign(
  secretKey: Uint8List.fromList([...List.filled(31, 0), 1]),
  kind: NostrKind.giftWrap,
  tags: const [],
  content: 'timeout fixture $index',
  createdAt: 1700000000 + index,
);

void main() {
  testWidgets(
    'connection timeout publishes nothing and keeps transient semantics',
    (tester) async {
      final connecting = Completer<NostrSocket>();
      final socket = _PublishSocket();
      final relay = NostrRelay(
        url: Uri.parse('wss://timeout.test'),
        authKey: Secp256k1.generateSecretKey,
        connector: (_) => connecting.future,
      )..start();
      addTearDown(() => tester.runAsync(relay.stop));
      var made = 0;
      final result = _PublishResult(
        relay.publishLazy(() async {
          made++;
          return _event(0);
        }),
      );
      await tester.pump(const Duration(seconds: 14));
      expect(result.done, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(
        result.failure,
        isA<TimeoutException>().having(
          (e) => e.message,
          'stage',
          'Nostr publish: waiting for connection',
        ),
      );
      expect(
        (result.failure as TimeoutException).duration!.inMilliseconds,
        inInclusiveRange(14000, 15000),
      );
      expect(isTransientNetworkError(result.failure!), isTrue);
      expect(socket.publications, 0);
      expect(made, 0);
      expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing);
      expect(relay.restRemaining, Duration.zero);

      // Opening late does not resurrect the failed publication.
      connecting.complete(socket);
      await tester.pump();
      expect(socket.publications, 0);
      expect(made, 0);
      final next = _PublishResult(relay.publish(_event(1)));
      await tester.pump();
      expect(socket.publications, 1);
      socket.ok(socket.eventId!);
      await tester.pump();
      expect(next.succeeded, isTrue);
      expect(result.succeeded, isFalse);
      await tester.runAsync(relay.stop);
    },
  );

  testWidgets(
    'relay OK timeout follows one EVENT and late OK cannot complete it',
    (tester) async {
      final socket = _PublishSocket();
      final limiter = NetworkLimiter(
        NetworkBudgets.nostrRelay,
        now: tester.binding.clock.now,
      );
      addTearDown(limiter.close);
      final relay = NostrRelay(
        url: Uri.parse('wss://timeout.test'),
        authKey: Secp256k1.generateSecretKey,
        connector: (_) async => socket,
        limiter: limiter,
      )..start();
      addTearDown(() => tester.runAsync(relay.stop));
      final result = _PublishResult(relay.publish(_event(0)));
      await tester.pump();
      expect(socket.publications, 1);
      final expiredId = socket.eventId!;
      socket.ok('unrelated');
      await tester.pump(const Duration(seconds: 14));
      expect(result.done, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(
        result.failure,
        isA<TimeoutException>().having(
          (e) => e.message,
          'stage',
          'Nostr publish: waiting for relay OK',
        ),
      );
      expect(
        (result.failure as TimeoutException).duration!.inMilliseconds,
        inInclusiveRange(14000, 15000),
      );
      expect(isTransientNetworkError(result.failure!), isTrue);
      expect(socket.publications, 1);
      expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing * 2);
      expect(relay.restRemaining, greaterThan(Duration.zero));
      socket.ok(expiredId);
      await tester.pump();
      expect(result.succeeded, isFalse);
      expect(socket.publications, 1);
      expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing * 2);

      // A genuine OK for the next event is still needed after the rest.
      relay.clock = () => DateTime.now().add(const Duration(minutes: 1));
      final next = _PublishResult(relay.publish(_event(1)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(socket.publications, 2);
      socket.ok(expiredId);
      await tester.pump();
      expect(next.done, isFalse);
      socket.ok(socket.eventId!);
      await tester.pump();
      expect(next.succeeded, isTrue);
      expect(result.succeeded, isFalse);
      await tester.runAsync(relay.stop);
    },
  );

  for (final accepted in [false, true]) {
    testWidgets(
      'matching relay OK ${accepted ? 'accepts' : 'rejects'} one EVENT',
      (tester) async {
        final socket = _PublishSocket();
        final relay = NostrRelay(
          url: Uri.parse('wss://timeout.test'),
          authKey: Secp256k1.generateSecretKey,
          connector: (_) async => socket,
        )..start();
        addTearDown(() => tester.runAsync(relay.stop));
        final result = _PublishResult(relay.publish(_event(0)));
        await tester.pump();
        expect(socket.publications, 1);
        socket.ok(
          socket.eventId!,
          accepted: accepted,
          message: 'invalid: fixture',
        );
        await tester.pump();
        expect(result.succeeded, accepted);
        if (!accepted) {
          expect(
            result.failure,
            isA<NostrRelayException>().having(
              (e) => e.message,
              'refusal',
              'invalid: fixture',
            ),
          );
        }
        expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing);
        expect(relay.restRemaining, Duration.zero);
        await tester.pump(const Duration(seconds: 16));
        expect(socket.publications, 1);
        expect(result.succeeded, accepted);
        await tester.runAsync(relay.stop);
      },
    );
  }

  for (final connected in [false, true]) {
    testWidgets('carrier exposes ${connected ? 'relay OK' : 'connection'} '
        'timeout in existing error history', (tester) async {
      final socket = _PublishSocket();
      final reading = _PublishSocket();
      final channel = NostrCarrierChannel(
        secretKey: Secp256k1.generateSecretKey(),
        relays: [Uri.parse('wss://reader.test')],
        connector: (url) => url.host == 'reader.test'
            ? Future.value(reading)
            : connected
            ? Future.value(socket)
            : Completer<NostrSocket>().future,
        onFrame: (_, _) {},
      )..start();
      final address = NostrAddress(
        publicKey: hexEncode(
          Secp256k1.publicKey(Secp256k1.generateSecretKey()),
        ),
        relays: [Uri.parse('wss://timeout.test')],
      ).encode();
      final adapter = createNostrCarrierAdapter(sealer: _FixtureSealer())
        ..attach(channel);
      addTearDown(() => tester.runAsync(adapter.stop));
      await adapter.start();
      final registry = TransportRegistry([adapter]);
      final result = _PublishResult(
        registry
            .deliverEnvelope(
              peer: TransportPeer(
                deviceId: 'fixture',
                transportAddresses: {TransportKind.nostr: address},
              ),
              envelope: TransportEnvelope(
                id: 'fixture-envelope',
                recipientDeviceId: 'fixture',
                bytes: Uint8List(1),
                createdAt: DateTime.utc(2026, 12, 14),
              ),
              policies: const {},
            )
            .then<void>((_) {}),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 16));
      expect(socket.publications, connected ? 1 : 0);
      final stage =
          'Nostr publish: waiting for ${connected ? 'relay OK' : 'connection'}';
      expect(result.failure, isA<StateError>());
      expect(describeActionError(result.failure!), contains(stage));
      // The carrier's aggregate is the text the controller records and
      // exports to the lab. Its summary separately retains fixed stage labels.
      final history = ErrorHistory();
      history.add(
        'send',
        'contact_exchange to fixture (fixture) found no route: '
            '${result.failure}',
      );
      final exported = history.exportText();
      expect(exported, contains(stage));
      expect(exported, contains('All transport routes failed:'));
      expect(exported, isNot(contains(address)));
      expect(exported, isNot(contains(socket.eventId ?? 'unused-event-id')));
      await tester.runAsync(adapter.stop);
    });
  }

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
