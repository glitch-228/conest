import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/nostr/relay.dart';
import 'package:conest/src/nostr/event.dart';
import 'package:conest/src/nostr/route_diagnostics.dart';
import 'package:conest/src/nostr/secp256k1.dart';
import 'package:conest/src/nostr_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_nostr_relay.dart';

class _ObservedSocket implements NostrSocket {
  _ObservedSocket(this.inner, this.onPublish);
  final NostrSocket inner;
  final void Function() onPublish;
  @override
  Stream<String> get messages => inner.messages;
  @override
  Future<void> close() => inner.close();
  @override
  void send(String raw) {
    if ((jsonDecode(raw) as List).first == 'EVENT') onPublish();
    inner.send(raw);
  }
}

class _Fixture {
  _Fixture(int blockedCount) {
    relays.relay('wss://nos.lol');
    relays.relay('wss://reader.test');
    for (var i = 0; i < blockedCount; i++) {
      blocked['blocked$i.test'] = Completer<NostrSocket>();
    }
    receiver = NostrCarrierChannel(
      secretKey: Secp256k1.generateSecretKey(),
      relays: [Uri.parse('wss://nos.lol')],
      connector: relays.connect,
      onFrame: (_, bytes) {
        received.add(bytes.single);
        if (received.length == expected && !delivered.isCompleted) {
          delivered.complete();
        }
      },
    )..start();
    sender =
        NostrCarrierChannel(
            secretKey: Secp256k1.generateSecretKey(),
            relays: [Uri.parse('wss://reader.test')],
            connector: (url) async {
              attempts.update(url.host, (n) => n + 1, ifAbsent: () => 1);
              if (!blockedStarted.isCompleted &&
                  blocked.keys.every(attempts.containsKey)) {
                blockedStarted.complete();
              }
              final gate = blocked[url.host];
              if (gate != null) return gate.future;
              return _ObservedSocket(
                await relays.connect(url),
                () => publications++,
              );
            },
            onFrame: (_, _) {},
          )
          ..setRouteDiagnostics(trace)
          ..start();
    trace.pairing(receiver.publicKey, invite: 1);
  }
  final trace = NostrRouteDiagnostics();
  final relays = FakeNostrRelays();
  final blocked = <String, Completer<NostrSocket>>{};
  final attempts = <String, int>{};
  final blockedStarted = Completer<void>();
  final received = <int>[];
  final delivered = Completer<void>();
  int expected = 1;
  int publications = 0;
  late final NostrCarrierChannel receiver;
  late final NostrCarrierChannel sender;
  String get address => NostrAddress(
    publicKey: receiver.publicKey,
    relays: [
      for (final host in blocked.keys) Uri.parse('wss://$host'),
      Uri.parse('wss://nos.lol'),
    ],
  ).encode();
  Future<void> close() async {
    trace.close();
    await sender.stop();
    for (final gate in blocked.values) {
      if (!gate.isCompleted) gate.completeError(StateError('fixture ends'));
    }
    await receiver.stop();
  }
}

void main() {
  test('one connecting relay cannot block a healthy chosen relay', () async {
    final f = _Fixture(1);
    addTearDown(f.close);
    var made = 0;
    await f.sender
        .sendFrameLazy(f.address, () async {
          made++;
          return Uint8List.fromList([7]);
        })
        .timeout(const Duration(seconds: 4));
    await f.delivered.future.timeout(const Duration(seconds: 2));
    expect(f.blocked.values.every((g) => !g.isCompleted), isTrue);
    expect(f.received, [7]);
    expect(made, 1);
    expect(f.publications, 1);
    expect(f.attempts['blocked0.test'], 1);
    final events = f.trace.toJson()['events'] as List;
    final send = events.singleWhere((e) => e['stage'] == 'send');
    final write = events.singleWhere((e) => e['stage'] == 'eventWrite');
    final ok = events.singleWhere((e) => e['stage'] == 'ok');
    final invite = (f.trace.toJson()['markers'] as List).singleWhere(
      (e) => e['stage'] == 'invite',
    );
    expect(write['attempt'], send['attempt']);
    expect(ok['attempt'], send['attempt']);
    expect(ok['relay'], write['relay']);
    expect(ok['generation'], write['generation']);
    expect(ok['instance'], write['instance']);
    expect(invite['peer'], send['peer']);
    expect(ok['outcome'], 'accepted');
    expect(
      events.any((e) => e['stage'] == 'limiterWait' && e['outcome'] == 'done'),
      isTrue,
    );
    expect(
      events.any(
        (e) => e['stage'] == 'relay' && ((e['value'] as int) & 2) != 0,
      ),
      isTrue,
    );
    for (final event in events) {
      expect(
        (event as Map).keys,
        everyElement(
          isIn(const [
            'seq',
            'us',
            'stage',
            'attempt',
            'peer',
            'relay',
            'instance',
            'generation',
            'socket',
            'value',
            'waitUs',
            'outcome',
          ]),
        ),
      );
      expect(event['stage'], isIn(NostrRouteStage.values.map((e) => e.name)));
      for (final entry in event.entries) {
        if (entry.key == 'outcome') {
          expect(
            entry.value,
            isIn(NostrRouteOutcome.values.map((e) => e.name)),
          );
        } else if (entry.key != 'stage') {
          expect(entry.value, isA<int>());
        }
      }
    }
    final exported = jsonEncode(f.trace.toJson());
    for (final secret in [
      'nos.lol',
      'reader.test',
      'blocked0.test',
      f.receiver.publicKey,
      f.sender.publicKey,
      f.address,
    ]) {
      expect(exported, isNot(contains(secret)));
    }
  });

  test(
    'healthy unchosen relay is hedged while both chosen connectors wait',
    () async {
      final f = _Fixture(2);
      addTearDown(f.close);
      f.sender.noteDelivered(f.address);
      var done = false;
      final send = f.sender
          .sendFrame(f.address, Uint8List.fromList([8]))
          .then<void>((_) => done = true);
      await f.blockedStarted.future.timeout(const Duration(seconds: 1));
      expect(done, isFalse);
      expect(f.publications, 0);
      await send.timeout(const Duration(seconds: 5));
      await f.delivered.future.timeout(const Duration(seconds: 2));
      expect(f.received, [8]);
      expect(f.blocked.values.every((g) => !g.isCompleted), isTrue);
      expect(f.publications, 1);
      final events = f.trace.toJson()['events'] as List;
      final fallback = events.singleWhere((e) => e['stage'] == 'fallback');
      expect(fallback['us'], greaterThanOrEqualTo(1900000));
      expect(
        events.any(
          (e) =>
              e['stage'] == 'eventWrite' &&
              e['relay'] == fallback['relay'] &&
              e['attempt'] == fallback['attempt'],
        ),
        isTrue,
      );
    },
  );

  test(
    'queued lazy frames keep the healthy relay usable while another connects',
    () async {
      final f = _Fixture(1)..expected = 6;
      addTearDown(f.close);
      var made = 0;
      await Future.wait([
        for (var i = 0; i < 6; i++)
          f.sender.sendFrameLazy(f.address, () async {
            made++;
            return Uint8List.fromList([i]);
          }),
      ]).timeout(const Duration(seconds: 6));
      await f.delivered.future.timeout(const Duration(seconds: 2));
      expect(f.received, orderedEquals(List.generate(6, (i) => i)));
      expect(made, 6);
      expect(f.publications, 6);
      expect(f.attempts['blocked0.test'], 1);
      expect(f.blocked.values.every((g) => !g.isCompleted), isTrue);
      final events = f.trace.toJson()['events'] as List;
      final sends = events.where((e) => e['stage'] == 'send').toList();
      expect(sends.map((e) => e['attempt']).toSet(), hasLength(6));
      expect(sends.map((e) => e['peer']).toSet(), hasLength(1));
      expect(
        events
            .where((e) => e['stage'] == 'limiterWait' && e['outcome'] == 'done')
            .any((e) => e['waitUs'] > 0),
        isTrue,
      );
    },
  );

  test(
    'diagnostic storage is bounded and closed or replaced runs ignore late work',
    () {
      var micros = 0;
      final trace = NostrRouteDiagnostics(micros: () => micros++);
      for (var i = 0; i < 1000; i++) {
        trace.peer('secret-peer-$i');
        trace.relay('secret-url-$i', configured: false, defaultPool: false);
        trace.record(NostrRouteStage.connectionWait, elapsed: i);
      }
      final snapshot = trace.toJson();
      expect(
        snapshot['events'] as List,
        hasLength(NostrRouteDiagnostics.maxEvents ~/ 2),
      );
      expect(snapshot['relaySlots'], NostrRouteDiagnostics.maxRelays ~/ 2);
      expect(snapshot['peerSlots'], NostrRouteDiagnostics.maxPeers ~/ 2);
      expect(snapshot['relayOverflow'], greaterThan(0));
      expect(snapshot['peerOverflow'], greaterThan(0));
      expect(snapshot['droppedEvents'], greaterThan(0));
      trace.pairing('first-invite', invite: 1);
      final old = trace.send('first-invite')!;
      trace.record(NostrRouteStage.eventWrite, attempt: old);
      expect(old.peer, greaterThan(0));
      for (var i = 0; i < 64; i++) {
        trace.peer('pairing-peer-$i');
        trace.relay('pairing-relay-$i', configured: false, defaultPool: false);
      }
      expect(trace.toJson()['relaySlots'], NostrRouteDiagnostics.maxRelays);
      expect(trace.toJson()['peerSlots'], NostrRouteDiagnostics.maxPeers);
      for (var i = 0; i < 1000; i++) {
        trace.record(NostrRouteStage.chosen, attempt: old);
      }
      trace.pairing('first-invite');
      expect(
        trace.toJson()['events'] as List,
        hasLength(NostrRouteDiagnostics.maxEvents),
      );
      expect(
        (trace.toJson()['markers'] as List).any(
          (e) => e['stage'] == 'paired' && e['peer'] == old.peer,
        ),
        isTrue,
      );
      final inviteMarker = (trace.toJson()['markers'] as List).singleWhere(
        (e) => e['stage'] == 'invite',
      );
      expect(inviteMarker['value'], 1);
      expect(inviteMarker['peer'], old.peer);
      expect(
        (trace.toJson()['events'] as List).any(
          (e) => e['stage'] == 'send' && e['attempt'] == old.id,
        ),
        isTrue,
      );
      for (var i = 0; i < 256; i++) {
        trace.expectOk(1, 1, 'secret-event-$i', old);
      }
      expect(trace.toJson()['pendingOverflow'], greaterThan(0));
      expect(trace.toJson()['okSlots'], NostrRouteDiagnostics.maxPending);
      expect(
        (trace.toJson()['totals'] as Map).length,
        lessThanOrEqualTo(NostrRouteStage.values.length),
      );
      for (var i = 0; i < 256; i++) {
        trace.record(NostrRouteStage.invite, peer: old.peer, value: i);
      }
      expect(
        trace.toJson()['markers'] as List,
        hasLength(NostrRouteDiagnostics.maxMarkers),
      );
      expect(trace.toJson()['droppedMarkers'], greaterThan(0));
      expect(
        (trace.toJson()['markers'] as List).firstWhere(
          (e) => e['stage'] == 'invite',
        )['value'],
        1,
      );
      final replacement = NostrRouteDiagnostics(micros: () => 1);
      replacement.record(NostrRouteStage.stored, attempt: old);
      expect(replacement.toJson()['events'], isEmpty);
      trace.close();
      final before = jsonEncode(trace.toJson());
      trace.record(NostrRouteStage.stored, attempt: old);
      expect(jsonEncode(trace.toJson()), before);
      final serialized = jsonEncode(snapshot);
      expect(serialized, isNot(contains('secret')));
    },
  );

  test(
    'failed connector records bounded backoff and a new connection generation',
    () async {
      final hub = FakeNostrRelays()..relay('wss://private.test');
      final trace = NostrRouteDiagnostics();
      var calls = 0;
      final relay = NostrRelay(
        url: Uri.parse('wss://private.test'),
        authKey: () => Secp256k1.generateSecretKey(),
        connector: (url) {
          if (++calls == 1) return Future.error(StateError('private-error'));
          return hub.connect(url);
        },
      );
      relay.routeDiagnostics = trace.relay(
        'private-url',
        configured: false,
        defaultPool: false,
      );
      relay.start();
      addTearDown(relay.stop);
      await relay
          .publishLazy(
            () async => _event(),
            diagnosticAttempt: trace.send('private-recipient'),
          )
          .timeout(const Duration(seconds: 4));
      final events = trace.toJson()['events'] as List;
      expect(
        events
            .where((e) => e['stage'] == 'connect')
            .map((e) => e['generation']),
        [1, 2],
      );
      expect(
        events.singleWhere((e) => e['stage'] == 'backoff')['value'],
        2000000,
      );
      expect(
        events.singleWhere((e) => e['stage'] == 'connectFailed')['outcome'],
        'error',
      );
      expect(jsonEncode(trace.toJson()), isNot(contains('private')));
    },
  );

  test(
    'connection timeout records its own stage and never writes an event',
    () async {
      final gate = Completer<NostrSocket>();
      final trace = NostrRouteDiagnostics();
      final relay = NostrRelay(
        url: Uri.parse('wss://private.test'),
        authKey: () => Secp256k1.generateSecretKey(),
        connector: (_) => gate.future,
        publishTimeout: const Duration(milliseconds: 250),
      );
      relay.routeDiagnostics = trace.relay(
        'private-url',
        configured: false,
        defaultPool: false,
      );
      relay.start();
      var made = 0;
      await expectLater(
        relay.publishLazy(() async {
          made++;
          return _event();
        }, diagnosticAttempt: trace.send('private-recipient')),
        throwsA(isA<TimeoutException>()),
      );
      expect(made, 0);
      final events = trace.toJson()['events'] as List;
      expect(events.where((e) => e['stage'] == 'eventWrite'), isEmpty);
      final failure = events.singleWhere((e) => e['stage'] == 'publishFailed');
      expect(failure['value'], NostrRouteStage.connectionWait.index);
      expect(failure['outcome'], 'timeout');
      trace.close();
      await relay.stop();
      final before = jsonEncode(trace.toJson());
      final late = _ManualSocket();
      gate.complete(late);
      await late.closed.future.timeout(const Duration(seconds: 1));
      expect(jsonEncode(trace.toJson()), before);
    },
  );

  for (final scenario in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    final fail = scenario.$1;
    final replace = scenario.$2;
    test(
      '${replace ? 'replacing' : 'attaching'} while a connector is pending observes its ${fail ? 'failure' : 'socket lifetime'}',
      () async {
        final gate = Completer<NostrSocket>();
        final settled = Completer<void>();
        late final NostrCarrierChannel channel;
        channel = NostrCarrierChannel(
          secretKey: Secp256k1.generateSecretKey(),
          relays: [Uri.parse('wss://private.test')],
          connector: (_) => gate.future,
          onFrame: (_, _) {},
          onStatusChanged: () {
            final state = channel.relayStates.values.single.$1;
            if (state ==
                    (fail
                        ? NostrRelayState.disconnected
                        : NostrRelayState.connected) &&
                !settled.isCompleted) {
              settled.complete();
            }
          },
        );
        addTearDown(channel.stop);
        final old = NostrRouteDiagnostics();
        if (replace) channel.setRouteDiagnostics(old);
        channel.start();
        old.close();
        final oldSnapshot = jsonEncode(old.toJson());
        final trace = NostrRouteDiagnostics();
        channel.setRouteDiagnostics(trace);
        final socket = _ManualSocket();
        if (fail) {
          gate.completeError(StateError('private-error'));
        } else {
          gate.complete(socket);
        }
        await settled.future.timeout(const Duration(seconds: 1));
        expect(jsonEncode(old.toJson()), oldSnapshot);
        var events = trace.toJson()['events'] as List;
        expect(events.where((e) => e['stage'] == 'connect'), isEmpty);
        expect(
          events.singleWhere(
            (e) => e['stage'] == (fail ? 'connectFailed' : 'connected'),
          )['generation'],
          1,
        );
        await socket.close();
        events = trace.toJson()['events'] as List;
        expect(
          events.any((e) => e['stage'] == 'backoff' && e['value'] == 2000000),
          isTrue,
        );
        if (!fail) {
          expect(
            events.any(
              (e) => e['stage'] == 'disconnected' && e['generation'] == 1,
            ),
            isTrue,
          );
        }
      },
    );
  }

  for (final fail in [false, true]) {
    test(
      'an unowned connector ${fail ? 'failing' : 'finishing'} after stop cannot enter a replacement trace',
      () async {
        final gate = Completer<NostrSocket>();
        final relay = NostrRelay(
          url: Uri.parse('wss://private.test'),
          authKey: Secp256k1.generateSecretKey,
          connector: (_) => gate.future,
        );
        relay.start();
        await relay.stop();
        final replacement = NostrRouteDiagnostics();
        relay.routeDiagnostics = replacement.relay(
          'private-url',
          configured: false,
          defaultPool: false,
        );
        final snapshot = jsonEncode(replacement.toJson());
        final socket = _ManualSocket();
        if (fail) {
          gate.completeError(StateError('private-error'));
          // The connector's previously registered error handler runs first.
          await gate.future.catchError((Object _) => socket);
        } else {
          gate.complete(socket);
          await socket.closed.future.timeout(const Duration(seconds: 1));
        }
        expect(jsonEncode(replacement.toJson()), snapshot);
        await relay.stop();
      },
    );
  }

  test(
    'replacement after connection observes owned state and disabling stops observation',
    () async {
      final firstSocket = _ManualSocket();
      final secondSocket = _ManualSocket();
      final firstConnected = Completer<void>();
      final secondConnected = Completer<void>();
      var connectors = 0;
      late final NostrCarrierChannel channel;
      channel = NostrCarrierChannel(
        secretKey: Secp256k1.generateSecretKey(),
        relays: [Uri.parse('wss://private.test')],
        connector: (_) async => ++connectors == 1 ? firstSocket : secondSocket,
        onFrame: (_, _) {},
        onStatusChanged: () {
          if (channel.relayStates.values.single.$1 ==
              NostrRelayState.connected) {
            final target = connectors == 1 ? firstConnected : secondConnected;
            if (!target.isCompleted) target.complete();
          }
        },
      );
      addTearDown(channel.stop);
      channel.start();
      await firstConnected.future.timeout(const Duration(seconds: 1));
      final old = NostrRouteDiagnostics();
      channel.setRouteDiagnostics(old);
      old.close();
      final oldSnapshot = jsonEncode(old.toJson());
      final active = NostrRouteDiagnostics();
      channel.setRouteDiagnostics(active);
      await firstSocket.close();
      expect(jsonEncode(old.toJson()), oldSnapshot);
      final events = active.toJson()['events'] as List;
      expect(events.where((e) => e['stage'] == 'connect'), isEmpty);
      expect(
        events.any((e) => e['stage'] == 'disconnected' && e['generation'] == 1),
        isTrue,
      );
      expect(events.any((e) => e['stage'] == 'backoff'), isTrue);
      channel.setRouteDiagnostics(null);
      final disabledSnapshot = jsonEncode(active.toJson());
      await secondConnected.future.timeout(const Duration(seconds: 3));
      await secondSocket.close();
      expect(jsonEncode(active.toJson()), disabledSnapshot);
    },
  );

  test(
    'late matching OK retains its local attempt and cannot enter a new trace',
    () async {
      final socket = _ManualSocket();
      final trace = NostrRouteDiagnostics();
      final relay = NostrRelay(
        url: Uri.parse('wss://private.test'),
        authKey: () => Secp256k1.generateSecretKey(),
        connector: (_) async => socket,
        publishTimeout: const Duration(milliseconds: 250),
      );
      relay.routeDiagnostics = trace.relay(
        'private-url',
        configured: false,
        defaultPool: false,
      );
      relay.start();
      addTearDown(relay.stop);
      final attempt = trace.send('private-recipient');
      final event = _event();
      await expectLater(
        relay.publishLazy(() async => event, diagnosticAttempt: attempt),
        throwsA(isA<TimeoutException>()),
      );
      final binding = relay.routeDiagnostics!;
      trace.ok(
        binding.ordinal,
        binding.instance,
        event.id,
        0,
        NostrRouteOutcome.accepted,
        late: true,
      );
      expect(
        (trace.toJson()['events'] as List).where((e) => e['stage'] == 'lateOk'),
        isEmpty,
      );
      socket.messagesController.add(
        jsonEncode(['OK', event.id, true, 'private-error']),
      );
      final late = (trace.toJson()['events'] as List).singleWhere(
        (e) => e['stage'] == 'lateOk',
      );
      expect(late['attempt'], attempt!.id);
      trace.close();
      final replacement = NostrRouteDiagnostics();
      relay.routeDiagnostics = replacement.relay(
        'private-url',
        configured: false,
        defaultPool: false,
      );
      socket.messagesController.add(jsonEncode(['OK', event.id, true, '']));
      expect(
        (replacement.toJson()['events'] as List).where(
          (e) => e['stage'] == 'lateOk',
        ),
        isEmpty,
      );
    },
  );
}

NostrEvent _event() => NostrEvent.sign(
  secretKey: Secp256k1.generateSecretKey(),
  kind: 1,
  tags: [],
  content: 'private-payload',
  createdAt: 1,
);

class _ManualSocket implements NostrSocket {
  final messagesController = StreamController<String>.broadcast(sync: true);
  final closed = Completer<void>();
  @override
  Stream<String> get messages => messagesController.stream;
  void Function(String raw)? onSend;
  @override
  void send(String raw) => onSend?.call(raw);
  @override
  Future<void> close() async {
    await messagesController.close();
    if (!closed.isCompleted) closed.complete();
  }
}
