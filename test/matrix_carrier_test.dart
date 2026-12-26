import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/limits/network_limiter.dart';
import 'package:conest/src/matrix_carrier.dart';
import 'package:conest/src/matrix_client.dart';
import 'package:conest/src/matrix_service.dart';
import 'package:conest/src/transport.dart';
import 'package:conest/src/transport_models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_homeserver.dart';
import 'support/fake_matrix_native.dart';

void main() {
  late FakeHomeserver server;

  setUp(() async {
    server = await FakeHomeserver.start();
    server.register('alice', 'alice-pass');
    server.register('bob', 'bob-pass');
  });
  tearDown(() => server.close());

  Future<MatrixSession> login(String user, String password) =>
      MatrixClient.login(
        homeserver: server.url,
        user: user,
        password: password,
        deviceId: 'CONEST_$user',
      );

  group('MatrixClient', () {
    test('resolves, logs in and identifies the device', () async {
      final homeserver = await MatrixClient.resolveHomeserver(
        server.url.toString(),
      );
      expect(homeserver.port, server.url.port);
      final session = await login('alice', 'alice-pass');
      expect(session.userId, '@alice:fake.test');
      expect(session.deviceId, 'CONEST_alice');
      final client = MatrixClient(session);
      addTearDown(client.close);
      expect(await client.whoami(), '@alice:fake.test');
      expect(
        MatrixSession.tryFromJson(
          jsonDecode(jsonEncode(session.toJson())),
        )?.accessToken,
        session.accessToken,
      );
    });

    test('credentials only go to HTTPS or this machine', () {
      expect(
        () => requireSecureHomeserver(Uri.parse('http://matrix.example')),
        throwsA(isA<MatrixException>()),
      );
      requireSecureHomeserver(Uri.parse('https://matrix.example'));
      requireSecureHomeserver(Uri.parse('http://127.0.0.1:8008'));
      requireSecureHomeserver(Uri.parse('http://localhost:8008'));
    });

    test('a wrong password is a typed error', () async {
      await expectLater(
        login('alice', 'nope'),
        throwsA(
          isA<MatrixException>().having(
            (error) => error.errcode,
            'errcode',
            'M_FORBIDDEN',
          ),
        ),
      );
    });

    test(
      'to-device messages stay until the next sync acknowledges them',
      () async {
        final alice = MatrixClient(await login('alice', 'alice-pass'));
        final bob = MatrixClient(await login('bob', 'bob-pass'));
        addTearDown(alice.close);
        addTearDown(bob.close);
        await alice.sendToDevice('dev.test', {
          '@bob:fake.test': {
            'CONEST_bob': {'n': 1},
          },
        });
        final first = await bob.sync(timeout: Duration.zero);
        expect(first.toDevice.single.content, {'n': 1});
        expect(first.toDevice.single.sender, '@alice:fake.test');
        // Without the token the batch is delivered again...
        final again = await bob.sync(timeout: Duration.zero);
        expect(again.toDevice, hasLength(1));
        // ...and with it, it is gone.
        final acked = await bob.sync(
          since: again.nextBatch,
          timeout: Duration.zero,
        );
        expect(acked.toDevice, isEmpty);
      },
    );

    test('rate limits carry the retry delay', () async {
      final alice = MatrixClient(await login('alice', 'alice-pass'));
      addTearDown(alice.close);
      server.rateLimitSends = 1;
      await expectLater(
        alice.sendToDevice('dev.test', {
          '@bob:fake.test': {
            'X': {'n': 1},
          },
        }),
        throwsA(
          isA<MatrixException>()
              .having((error) => error.isRateLimited, 'rate limited', isTrue)
              .having(
                (error) => error.retryAfter,
                'retryAfter',
                const Duration(seconds: 1),
              ),
        ),
      );
    });
  });

  group('carrier frames', () {
    test('split and reassemble in any order', () {
      final sealed = Uint8List.fromList(
        List<int>.generate(100 * 1024, (index) => index % 251),
      );
      final frames = matrixCarrierFrames('env-1', sealed);
      expect(frames, hasLength(3));
      final reassembler = MatrixCarrierReassembler();
      Uint8List? result;
      for (final frame in frames.reversed) {
        result = reassembler.add(
          '@alice:fake.test',
          jsonDecode(jsonEncode(frame)) as Map<String, dynamic>,
        );
      }
      expect(result, sealed);
    });

    test('reject malformed and oversized frames', () {
      final reassembler = MatrixCarrierReassembler();
      for (final content in <Map<String, dynamic>>[
        {'v': 2, 'id': 'x', 'i': 0, 'n': 1, 'd': 'AA=='},
        {'v': 1, 'id': 'x', 'i': 1, 'n': 1, 'd': 'AA=='},
        {'v': 1, 'id': 'x', 'i': 0, 'n': 100, 'd': 'AA=='},
        {'v': 1, 'id': 'x', 'i': 0, 'n': 1, 'd': '!!'},
        {'v': 1, 'id': '', 'i': 0, 'n': 1, 'd': 'AA=='},
      ]) {
        expect(reassembler.add('@a:b', content), isNull);
      }
      expect(
        () => matrixCarrierFrames(
          'big',
          Uint8List(matrixCarrierMaxSealedBytes + 1),
        ),
        throwsArgumentError,
      );
    });

    test('frames fit the 64 KiB event limit', () {
      final frames = matrixCarrierFrames(
        MatrixClient.newTransactionId(),
        Uint8List(matrixCarrierMaxSealedBytes),
      );
      for (final frame in frames) {
        expect(utf8.encode(jsonEncode(frame)).length, lessThan(60 * 1024));
      }
    });

    test('MatrixAddress round-trips and validates', () {
      final address = MatrixAddress(
        userId: '@bob:fake.test',
        deviceId: 'CONEST_bob',
      );
      expect(MatrixAddress.decode(address.encode()), address);
      expect(MatrixAddress.fromJson(address.toJson()), address);
      expect(MatrixAddress.tryCreate('bob', 'X'), isNull);
      expect(MatrixAddress.tryCreate('@bob:fake.test', 'a|b'), isNull);
      expect(MatrixAddress.decode('nonsense'), isNull);
    });
  });

  group('MatrixTransportAdapter', () {
    Future<MatrixTransportAdapter> adapter(
      String user,
      String password, {
      _PrefixSealer? sealer,
      void Function()? onRevoked,
    }) async {
      final transport = MatrixTransportAdapter(
        sealer: sealer ?? _PrefixSealer(user),
        syncTimeout: const Duration(milliseconds: 200),
        onSessionRevoked: onRevoked,
      )..attach(await login(user, password));
      await transport.start();
      addTearDown(transport.stop);
      return transport;
    }

    TransportPeer peer(String deviceId, String user) => TransportPeer(
      deviceId: deviceId,
      transportAddresses: {
        TransportKind.matrix: MatrixAddress(
          userId: '@$user:fake.test',
          deviceId: 'CONEST_$user',
        ).encode(),
      },
    );

    test('delivers a large sealed envelope to the peer device', () async {
      final alice = await adapter('alice', 'alice-pass');
      final bob = await adapter('bob', 'bob-pass');
      final received = bob.inboundEnvelopes.first;
      final routes = await alice.discoverRoutes(peer('dev-bob', 'bob'));
      expect(routes.single.path, TransportPathKind.storeForward);
      final payload = Uint8List.fromList(
        List<int>.generate(120 * 1024, (index) => index % 13),
      );
      final receipt = await alice.sendEnvelope(
        peer: peer('dev-bob', 'bob'),
        route: routes.single,
        envelope: TransportEnvelope(
          id: 'm1',
          recipientDeviceId: 'dev-bob',
          bytes: payload,
          createdAt: DateTime.now().toUtc(),
        ),
      );
      expect(receipt.state, DeliveryReceiptState.storedForPeer);
      final inbound = await received.timeout(const Duration(seconds: 5));
      expect(inbound.transport, TransportKind.matrix);
      expect(inbound.senderTransportIdentity, 'dev-alice');
      expect(inbound.bytes, payload);
      // The homeserver only ever saw sealed bytes.
      for (final frame in server.sent.where((f) => f.content['i'] == 0)) {
        expect(
          utf8.decode(
            base64Decode(frame.content['d'] as String),
            allowMalformed: true,
          ),
          startsWith('sealed:'),
        );
      }
    });

    test(
      'channel mode sends through the owner and holds early frames',
      () async {
        final sent = <(MatrixAddress, Map<String, Object?>)>[];
        final channel = _RecordingChannel(sent);
        final session = MatrixSession(
          homeserver: Uri.parse('https://hs.example'),
          userId: '@alice:fake.test',
          deviceId: 'CONEST_alice',
          accessToken: 'unused',
        );
        final adapter = MatrixTransportAdapter(
          sealer: _PrefixSealer('alice'),
          channel: channel,
        )..attach(session);
        expect(adapter.status.signedIn, isTrue);
        final route = (await adapter.discoverRoutes(
          peer('dev-bob', 'bob'),
        )).single;
        expect(route.label, 'Matrix (hs.example)');
        await adapter.sendEnvelope(
          peer: peer('dev-bob', 'bob'),
          route: route,
          envelope: TransportEnvelope(
            id: 'c1',
            recipientDeviceId: 'dev-bob',
            bytes: Uint8List.fromList([5, 6]),
            createdAt: DateTime.now().toUtc(),
          ),
        );
        expect(sent.single.$1.userId, '@bob:fake.test');

        // A frame forwarded before start waits, then arrives.
        final frame = matrixCarrierFrames(
          'x1',
          Uint8List.fromList([...utf8.encode('sealed:'), 42]),
        ).single;
        adapter.receiveExternal(
          MatrixToDeviceEvent(
            type: matrixCarrierEventType,
            sender: '@bob:fake.test',
            content: jsonDecode(jsonEncode(frame)) as Map<String, dynamic>,
          ),
        );
        final received = adapter.inboundEnvelopes.first;
        await adapter.start();
        addTearDown(adapter.stop);
        final inbound = await received.timeout(const Duration(seconds: 2));
        expect(inbound.bytes, [42]);
        expect(inbound.senderTransportIdentity, 'dev-bob');
      },
    );

    MatrixSession localSession() => MatrixSession(
      homeserver: Uri.parse('https://hs.example'),
      userId: '@alice:fake.test',
      deviceId: 'CONEST_alice',
      accessToken: 'unused',
    );

    for (final scenario in [
      'stale route',
      'stop',
      'reattach',
      'handoff',
      'second',
      'issued',
    ]) {
      test('Matrix frame ownership after $scenario', () async {
        final sent = <(MatrixAddress, Map<String, Object?>)>[];
        final channel = _RecordingChannel(sent);
        final session = localSession();
        final adapter = MatrixTransportAdapter(
          sealer: _PrefixSealer('alice'),
          channel: channel,
        )..attach(session);
        final target = peer('dev-bob', 'bob');
        final route = (await adapter.discoverRoutes(target)).single;
        if (scenario == 'stale route') adapter.attach(session);
        if (scenario == 'issued') channel.afterSend = adapter.detach;
        final entered = Completer<void>();
        final released = Completer<void>();
        final held = scenario == 'stop' || scenario == 'reattach';
        final sending = adapter.sendEnvelope(
          peer: target,
          route: route,
          envelope: TransportEnvelope(
            id: 'm',
            recipientDeviceId: target.deviceId,
            bytes: Uint8List(scenario == 'second' ? 100 * 1024 : 100),
            createdAt: DateTime.utc(2026),
            seal: held
                ? () async {
                    entered.complete();
                    await released.future;
                    return Uint8List(80);
                  }
                : null,
            beforeHandoff: () {
              if (scenario == 'handoff' ||
                  (scenario == 'second' && sent.length == 1)) {
                adapter.detach();
              }
            },
          ),
        );
        if (held) {
          await entered.future;
          if (scenario == 'stop') {
            await adapter.stop();
            expect(await adapter.discoverRoutes(target), isEmpty);
            await adapter.start();
            expect(await adapter.discoverRoutes(target), hasLength(1));
          } else {
            adapter.attach(session);
          }
          released.complete();
        }
        if (scenario == 'issued') {
          expect((await sending).accepted, isTrue);
          expect(sent, hasLength(1));
        } else {
          await expectLater(
            sending,
            throwsA(isA<TransportRegistrationRetired>()),
          );
          expect(sent, hasLength(scenario == 'second' ? 1 : 0));
        }
      });
    }

    for (final change in ['relogin', 'refresh', 'revoked', 'server']) {
      test(
        'Matrix frame ownership across client $change while waiting for a turn',
        () async {
          final native = FakeMatrixNative(FakeMatrixHub());
          final service = MatrixClientService(
            api: native,
            store: () async => (path: '/unused', passphrase: 'unused'),
            onSession: (_) async {},
          );
          addTearDown(service.dispose);
          final current = localSession();
          Future<void> loginAgain() => service.signInWithPassword(
            homeserver: current.homeserver.toString(),
            user: 'alice',
            password: 'unused',
            deviceId: current.deviceId,
          );
          final sent = <(MatrixAddress, Map<String, Object?>)>[];
          final limiter = _HeldMatrixTurn();
          final adapter =
              MatrixTransportAdapter(
                  sealer: _PrefixSealer('alice'),
                  channel: _RecordingChannel(sent),
                  sessionOwner: service.sessionIncarnationFor,
                )
                ..attach(current)
                ..limiter = limiter;
          final target = peer('dev-bob', 'bob');
          expect(await adapter.discoverRoutes(target), isEmpty);
          await loginAgain();
          expect(
            service.sessionIncarnationFor(
              'other',
              current.deviceId,
              current.homeserver,
            ),
            isNull,
          );
          expect(
            service.sessionIncarnationFor(
              current.userId,
              'other',
              current.homeserver,
            ),
            isNull,
          );
          final route = (await adapter.discoverRoutes(target)).single;
          final sending = adapter.sendEnvelope(
            peer: target,
            route: route,
            envelope: TransportEnvelope(
              id: 'm',
              recipientDeviceId: target.deviceId,
              bytes: Uint8List(20),
              createdAt: DateTime.utc(2026),
            ),
          );
          await limiter.entered.future;
          if (change == 'relogin') {
            await service.signOut(force: true);
            await loginAgain();
          } else {
            native.emit(
              change == 'revoked'
                  ? {'type': 'session_revoked'}
                  : {
                      'type': 'session',
                      'session': <String, dynamic>{
                        ...service.session!,
                        if (change == 'server')
                          'homeserver': 'https://other.invalid',
                        'accessToken': 'updated',
                      },
                    },
            );
            await Future<void>.delayed(Duration.zero);
            if (change == 'refresh') {
              expect(service.session!['accessToken'], 'updated');
            }
          }
          limiter.release.complete();
          if (change == 'refresh') {
            expect((await sending).accepted, isTrue);
            expect(sent, hasLength(1));
          } else {
            await expectLater(
              sending,
              throwsA(isA<TransportRegistrationRetired>()),
            );
            expect(sent, isEmpty);
          }
          expect(
            (await adapter.discoverRoutes(target)).isEmpty,
            change == 'server' || change == 'revoked',
          );
        },
      );
    }

    for (final timeout in [false, true]) {
      test(
        'Matrix registry ownership during a held turn timeout=$timeout',
        () async {
          final limiter = _HeldMatrixTurn();
          addTearDown(limiter.close);
          final sent = <(MatrixAddress, Map<String, Object?>)>[];
          final adapter =
              MatrixTransportAdapter(
                  sealer: _PrefixSealer('alice'),
                  channel: _RecordingChannel(sent),
                )
                ..attach(localSession())
                ..limiter = limiter;
          final registry = TransportRegistry([adapter]);
          final target = peer('dev-bob', 'bob');
          var seals = 0;
          Future<TransportDeliveryResult> send({Duration? deadline}) =>
              registry.deliverEnvelope(
                peer: target,
                policies: const {},
                attemptTimeout: deadline,
                envelope: TransportEnvelope(
                  id: 'm',
                  recipientDeviceId: target.deviceId,
                  bytes: Uint8List(20),
                  createdAt: DateTime.utc(2026),
                  seal: () async {
                    seals++;
                    return Uint8List(10);
                  },
                ),
              );
          final old = expectLater(
            send(deadline: timeout ? Duration.zero : null),
            throwsStateError,
          );
          await limiter.entered.future;
          if (timeout) {
            await old;
          } else {
            registry.register(adapter);
          }
          limiter.release.complete();
          await old;
          await Future<void>.delayed(Duration.zero);
          expect(sent, isEmpty);
          expect(seals, 0);
          final health = registry.statsFor(target.deviceId, adapter.kind);
          // The extra gate holds after the limiter has issued its turn.
          expect(health?.failureStreak, timeout ? 1 : null);
          expect((await send()).receipt.accepted, isTrue);
          expect(sent, hasLength(1));
          expect(seals, 1);
          await registry.stop();
        },
      );
    }

    test('Matrix frame ownership after a rate limit', () async {
      final http = _RateLimitedHttp();
      final adapter = MatrixTransportAdapter(
        sealer: _PrefixSealer('alice'),
        clientFactory: (session) => MatrixClient(session, http: http),
      )..attach(localSession());
      final target = peer('dev-bob', 'bob');
      final route = (await adapter.discoverRoutes(target)).single;
      final sending = adapter.sendEnvelope(
        peer: target,
        route: route,
        envelope: TransportEnvelope(
          id: 'rate',
          recipientDeviceId: target.deviceId,
          bytes: Uint8List(20),
          createdAt: DateTime.utc(2026),
        ),
      );
      await http.entered.future;
      adapter.attach(localSession());
      http.release.complete();
      await expectLater(sending, throwsA(isA<TransportRegistrationRetired>()));
      expect(http.sends, 1);
    });

    test('a later frame never waits past the attempt timeout', () async {
      final limiter = NetworkLimiter(
        const LimiterBudget(name: 'matrix', maxWait: Duration(seconds: 30)),
      );
      final sent = <(MatrixAddress, Map<String, Object?>)>[];
      final channel = _RecordingChannel(sent)
        ..afterSend = () =>
            limiter.pushedBack(retryAfter: const Duration(minutes: 5));
      final adapter =
          MatrixTransportAdapter(
            sealer: _PrefixSealer('alice'),
            channel: channel,
          )..attach(
            MatrixSession(
              homeserver: Uri.parse('https://hs.example'),
              userId: '@alice:fake.test',
              deviceId: 'CONEST_alice',
              accessToken: 'unused',
            ),
          );
      adapter.limiter = limiter;
      final route = (await adapter.discoverRoutes(
        peer('dev-bob', 'bob'),
      )).single;
      await expectLater(
        adapter.sendEnvelope(
          peer: peer('dev-bob', 'bob'),
          route: route,
          envelope: TransportEnvelope(
            id: 'big',
            recipientDeviceId: 'dev-bob',
            bytes: Uint8List(100 * 1024),
            createdAt: DateTime.now().toUtc(),
          ),
        ),
        throwsA(isA<LimiterRefused>()),
      );
      expect(sent, hasLength(1));
    });

    test(
      'a session-encrypted envelope is sealed after its Matrix turn',
      () async {
        final limiter = NetworkLimiter(
          const LimiterBudget(
            name: 'matrix',
            gap: Duration(milliseconds: 300),
            burst: 1,
            maxWait: Duration(seconds: 30),
          ),
        );
        final sent = <(MatrixAddress, Map<String, Object?>)>[];
        final adapter =
            MatrixTransportAdapter(
              sealer: _PrefixSealer('alice'),
              channel: _RecordingChannel(sent),
            )..attach(
              MatrixSession(
                homeserver: Uri.parse('https://hs.example'),
                userId: '@alice:fake.test',
                deviceId: 'CONEST_alice',
                accessToken: 'unused',
              ),
            );
        adapter.limiter = limiter;
        final route = (await adapter.discoverRoutes(
          peer('dev-bob', 'bob'),
        )).single;
        var seals = 0;
        TransportEnvelope envelope(String id) => TransportEnvelope(
          id: id,
          recipientDeviceId: 'dev-bob',
          bytes: Uint8List(300),
          seal: () async {
            seals++;
            return Uint8List(200);
          },
          createdAt: DateTime.now().toUtc(),
        );
        await adapter.sendEnvelope(
          peer: peer('dev-bob', 'bob'),
          route: route,
          envelope: envelope('m1'),
        );
        expect(seals, 1);
        final waiting = adapter.sendEnvelope(
          peer: peer('dev-bob', 'bob'),
          route: route,
          envelope: envelope('m2'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(seals, 1, reason: 'sealed before its turn');
        await waiting;
        expect(seals, 2);
      },
    );

    test('a peer without a Matrix address gets no route', () async {
      final alice = await adapter('alice', 'alice-pass');
      expect(
        await alice.discoverRoutes(const TransportPeer(deviceId: 'dev-x')),
        isEmpty,
      );
    });

    test('a rate-limited frame is retried once', () async {
      final alice = await adapter('alice', 'alice-pass');
      final bob = await adapter('bob', 'bob-pass');
      final received = bob.inboundEnvelopes.first;
      server
        ..rateLimitSends = 1
        ..retryAfter = const Duration(seconds: 1);
      final route = (await alice.discoverRoutes(peer('dev-bob', 'bob'))).single;
      await alice.sendEnvelope(
        peer: peer('dev-bob', 'bob'),
        route: route,
        envelope: TransportEnvelope(
          id: 'm2',
          recipientDeviceId: 'dev-bob',
          bytes: Uint8List.fromList([1, 2, 3]),
          createdAt: DateTime.now().toUtc(),
        ),
      );
      expect((await received.timeout(const Duration(seconds: 5))).bytes, [
        1,
        2,
        3,
      ]);
    });

    test('an unopenable frame does not block later ones', () async {
      final bobSealer = _PrefixSealer('bob')..failNextOpen = true;
      final alice = await adapter('alice', 'alice-pass');
      final bob = await adapter('bob', 'bob-pass', sealer: bobSealer);
      final received = bob.inboundEnvelopes.first;
      final route = (await alice.discoverRoutes(peer('dev-bob', 'bob'))).single;
      for (final bytes in [
        [9],
        [7],
      ]) {
        await alice.sendEnvelope(
          peer: peer('dev-bob', 'bob'),
          route: route,
          envelope: TransportEnvelope(
            id: 'm$bytes',
            recipientDeviceId: 'dev-bob',
            bytes: Uint8List.fromList(bytes),
            createdAt: DateTime.now().toUtc(),
          ),
        );
      }
      expect((await received.timeout(const Duration(seconds: 5))).bytes, [7]);
    });

    test('a revoked session stops syncing and reports it', () async {
      final revoked = Completer<void>();
      final bob = await adapter('bob', 'bob-pass', onRevoked: revoked.complete);
      server.revoke('@bob:fake.test');
      await revoked.future.timeout(const Duration(seconds: 5));
      expect(bob.status.signedIn, isFalse);
    });
  });
}

/// Test sealer: prefixes and strips a marker, and names the sender device
/// after the Matrix localpart.
class _PrefixSealer implements MatrixCarrierSealer {
  _PrefixSealer(this.owner);

  final String owner;
  bool failNextOpen = false;

  @override
  bool acceptsSender(String senderUserId) => true;

  @override
  Future<Uint8List> seal(String peerDeviceId, Uint8List envelope) async =>
      Uint8List.fromList([...utf8.encode('sealed:'), ...envelope]);

  @override
  Future<({String peerDeviceId, Uint8List envelope})?> open(
    String senderUserId,
    Uint8List sealed,
  ) async {
    if (failNextOpen) {
      failNextOpen = false;
      throw StateError('cannot open');
    }
    final marker = utf8.encode('sealed:');
    final localpart = senderUserId.substring(1, senderUserId.indexOf(':'));
    return (
      peerDeviceId: 'dev-$localpart',
      envelope: Uint8List.sublistView(sealed, marker.length),
    );
  }
}

class _RecordingChannel implements MatrixCarrierChannel {
  _RecordingChannel(this.sent);
  final List<(MatrixAddress, Map<String, Object?>)> sent;
  void Function()? afterSend;

  @override
  Future<void> sendFrame(
    MatrixAddress to,
    Map<String, Object?> frame,
    String transactionId,
  ) async {
    sent.add((to, frame));
    afterSend?.call();
  }
}

class _RateLimitedHttp implements MatrixHttp {
  final entered = Completer<void>();
  final release = Completer<void>();
  int sends = 0;

  @override
  Future<MatrixHttpResponse> send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
    required Duration timeout,
  }) async {
    sends++;
    if (sends == 1) {
      entered.complete();
      await release.future;
      return MatrixHttpResponse(
        status: 429,
        body: utf8.encode('{"errcode":"M_LIMIT_EXCEEDED","retry_after_ms":1}'),
      );
    }
    return MatrixHttpResponse(status: 200, body: utf8.encode('{}'));
  }

  @override
  void close() {}
}

class _HeldMatrixTurn extends NetworkLimiter {
  _HeldMatrixTurn()
    : super(const LimiterBudget(name: 'held carrier', gap: Duration.zero));

  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> acquire({
    int cost = 1,
    Duration? maxWait,
    LimiterPriority priority = LimiterPriority.interactive,
  }) async {
    await super.acquire(cost: cost, maxWait: maxWait, priority: priority);
    if (!entered.isCompleted) entered.complete();
    await release.future;
  }
}
