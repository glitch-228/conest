import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/limits/network_budgets.dart';
import 'package:conest/src/limits/network_limiter.dart';
import 'package:conest/src/nostr/event.dart';
import 'package:conest/src/nostr/relay.dart';
import 'package:flutter_test/flutter_test.dart';

// Scripted EVENT replies; the connection stays open until explicitly stopped.
class _DegradingSocket implements NostrSocket {
  _DegradingSocket({required this.acknowledge});
  final bool Function(int) acknowledge;
  final incoming = StreamController<String>();
  int publications = 0;
  final eventIds = <String>[];
  bool closed = false;
  @override
  Stream<String> get messages => incoming.stream;
  @override
  void send(String raw) {
    final message = jsonDecode(raw) as List;
    if (message.first != 'EVENT') return;
    publications++;
    eventIds.add((message[1] as Map)['id'] as String);
    if (acknowledge(publications)) {
      incoming.add(jsonEncode(['OK', (message[1] as Map)['id'], true, '']));
    }
  }

  void reply(int index, {bool accepted = true, String message = ''}) {
    incoming.add(jsonEncode(['OK', eventIds[index], accepted, message]));
  }

  @override
  Future<void> close() async {
    closed = true;
    await incoming.close();
  }
}

class _Outcome {
  _Outcome(Future<void> future) {
    unawaited(
      future.then<void>(
        (_) {
          succeeded = true;
        },
        onError: (Object e) {
          error = e;
        },
      ),
    );
  }
  bool succeeded = false;
  Object? error;
}

NostrEvent _event(int i) => NostrEvent.sign(
  secretKey: Uint8List.fromList([...List.filled(31, 0), 1]),
  kind: NostrKind.giftWrap,
  tags: const [],
  content: 'bounded degradation $i',
  createdAt: 1700000000 + i,
);

void main() {
  (NostrRelay, _DegradingSocket) manualRelay(WidgetTester tester) {
    final socket = _DegradingSocket(acknowledge: (_) => false);
    final limiter = NetworkLimiter(
      NetworkBudgets.nostrRelay,
      now: tester.binding.clock.now,
    );
    final relay = NostrRelay(
      url: Uri.parse('wss://degrading.test'),
      authKey: () => Uint8List.fromList([...List.filled(31, 0), 1]),
      connector: (_) async =>
          socket.closed ? _DegradingSocket(acknowledge: (_) => true) : socket,
      limiter: limiter,
    )..clock = tester.binding.clock.now;
    relay.start();
    addTearDown(() async {
      await tester.runAsync(relay.stop);
      limiter.close();
    });
    return (relay, socket);
  }

  testWidgets(
    'a late missing OK cannot penalize newer successful publication',
    (tester) async {
      final (relay, socket) = manualRelay(tester);
      final old = _Outcome(relay.publish(_event(0)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final newer = _Outcome(relay.publish(_event(1)));
      await tester.pump();
      socket.reply(1);
      await tester.pump();
      expect(newer.succeeded, isTrue);
      await tester.pump(const Duration(seconds: 16));
      expect(old.error, isA<TimeoutException>());
      expect(old.succeeded, isFalse);
      expect(
        relay.restRemaining,
        Duration.zero,
        reason: 'newer matching OK proves this publisher made progress',
      );
      expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing);
    },
  );

  testWidgets('old local timeout cannot compound explicit server slowdown', (
    tester,
  ) async {
    final (relay, socket) = manualRelay(tester);
    final old = _Outcome(relay.publish(_event(0)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final refused = _Outcome(relay.publish(_event(1)));
    await tester.pump();
    socket.reply(1, accepted: false, message: 'rate-limited: slow down');
    await tester.pump();
    expect(refused.error, isA<NostrRelayException>());
    expect(
      relay.restRemaining,
      allOf(
        greaterThan(Duration.zero),
        lessThanOrEqualTo(const Duration(seconds: 5)),
      ),
    );
    final resting = _Outcome(relay.publish(_event(2)));
    await tester.pump();
    expect(resting.error, isA<NostrRelayException>());
    expect(socket.publications, 2);
    await tester.pump(const Duration(seconds: 16));
    expect(old.error, isA<TimeoutException>());
    expect(
      relay.restRemaining,
      Duration.zero,
      reason: 'old timeout cannot replace the server refusal epoch',
    );
    final next = _Outcome(relay.publish(_event(3)));
    await tester.pump();
    socket.reply(2, accepted: false, message: 'rate-limited: slow down');
    await tester.pump();
    expect(next.error, isA<NostrRelayException>());
    expect(
      relay.restRemaining,
      allOf(
        greaterThan(const Duration(seconds: 8)),
        lessThanOrEqualTo(const Duration(seconds: 10)),
      ),
      reason: 'independent explicit refusals still escalate',
    );
  });

  testWidgets('a rejected publication does not count as accepted progress', (
    tester,
  ) async {
    final (relay, socket) = manualRelay(tester);
    final old = _Outcome(relay.publish(_event(0)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final rejected = _Outcome(relay.publish(_event(1)));
    await tester.pump();
    socket.reply(1, accepted: false, message: 'invalid: fixture rejection');
    await tester.pump();
    expect(rejected.error, isA<NostrRelayException>());
    expect(relay.restRemaining, Duration.zero);
    await tester.pump(const Duration(seconds: 16));
    expect(old.error, isA<TimeoutException>());
    expect(
      relay.restRemaining,
      allOf(
        greaterThan(Duration.zero),
        lessThanOrEqualTo(const Duration(seconds: 5)),
      ),
    );
    expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing * 2);
  });

  testWidgets(
    'unrelated inbound traffic does not hide a missing publication OK',
    (tester) async {
      final (relay, socket) = manualRelay(tester);
      final pending = _Outcome(relay.publish(_event(0)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 14));
      socket.incoming.add(jsonEncode(['NOTICE', 'fixture still connected']));
      socket.incoming.add(jsonEncode(['OK', 'unrelated-id', true, '']));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(pending.error, isA<TimeoutException>());
      expect(
        relay.restRemaining,
        allOf(
          greaterThan(Duration.zero),
          lessThanOrEqualTo(const Duration(seconds: 5)),
        ),
      );
      expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing * 2);
    },
  );

  testWidgets('stopped publisher does not gain a timeout rest or send again', (
    tester,
  ) async {
    final (relay, socket) = manualRelay(tester);
    final pending = _Outcome(relay.publish(_event(0)));
    await tester.pump();
    expect(socket.publications, 1);
    await tester.runAsync(relay.stop);
    await tester.pump(const Duration(seconds: 16));
    expect(pending.succeeded, isFalse);
    expect(relay.restRemaining, Duration.zero);
    expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing);
    expect(socket.publications, 1);
    expect(socket.closed, isTrue);
  });

  testWidgets('old generation timeout cannot penalize a restarted publisher', (
    tester,
  ) async {
    final (relay, socket) = manualRelay(tester);
    final old = _Outcome(relay.publish(_event(0)));
    await tester.pump();
    final generation = relay.socketGeneration;
    await tester.runAsync(relay.stop);
    relay.start();
    await tester.pump();
    expect(relay.socketGeneration, greaterThan(generation));
    await tester.pump(const Duration(seconds: 16));
    expect(old.error, isA<TimeoutException>());
    expect(relay.restRemaining, Duration.zero);
    expect(relay.currentPublishSpacing, NostrRelay.defaultPublishSpacing);
    final fresh = _Outcome(relay.publish(_event(1)));
    await tester.pump();
    expect(fresh.succeeded, isTrue);
    expect(socket.closed, isTrue);
  });

  testWidgets(
    'pre-rest admitted lazy frame cannot claim a new timeout episode',
    (tester) async {
      final (relay, socket) = manualRelay(tester);
      final first = _Outcome(relay.publish(_event(0)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final frame = Completer<NostrEvent>();
      var making = false;
      final queued = _Outcome(
        relay.publishLazy(() {
          making = true;
          return frame.future;
        }),
      );
      await tester.pump();
      expect(making, isTrue);
      await tester.pump(const Duration(seconds: 16));
      expect(first.error, isA<TimeoutException>());
      expect(
        relay.restRemaining,
        allOf(
          greaterThan(Duration.zero),
          lessThanOrEqualTo(const Duration(seconds: 5)),
        ),
      );
      await tester.pump(const Duration(seconds: 6));
      frame.complete(_event(1));
      await tester.pump();
      expect(socket.publications, 2);
      await tester.pump(const Duration(seconds: 16));
      expect(queued.error, isA<TimeoutException>());
      expect(
        relay.restRemaining,
        Duration.zero,
        reason: 'work admitted before first failure is still the old episode',
      );
      final fresh = _Outcome(relay.publish(_event(2)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 16));
      expect(fresh.error, isA<TimeoutException>());
      expect(
        relay.restRemaining,
        allOf(
          greaterThan(const Duration(seconds: 8)),
          lessThanOrEqualTo(const Duration(seconds: 10)),
        ),
      );
    },
  );

  testWidgets('one silent publication episode does not multiply relay rest', (
    tester,
  ) async {
    final socket = _DegradingSocket(acknowledge: (n) => n <= 4);
    final limiter = NetworkLimiter(
      NetworkBudgets.nostrRelay,
      now: tester.binding.clock.now,
    );
    final relay = NostrRelay(
      url: Uri.parse('wss://degrading.test'),
      authKey: () => Uint8List.fromList([...List.filled(31, 0), 1]),
      connector: (_) async => socket,
      limiter: limiter,
    )..start();
    addTearDown(() async {
      await tester.runAsync(relay.stop);
      limiter.close();
    });
    for (var i = 0; i < 4; i++) {
      final good = _Outcome(relay.publish(_event(i)));
      await tester.pump(const Duration(seconds: 1));
      expect(good.succeeded, isTrue);
    }
    final first = _Outcome(relay.publish(_event(4)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final second = _Outcome(relay.publish(_event(5)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    expect(first.error, isA<TimeoutException>());
    expect(second.error, isA<TimeoutException>());
    expect(socket.publications, 6);
    expect(
      relay.restRemaining,
      lessThanOrEqualTo(const Duration(seconds: 5)),
      reason: 'two in-flight timeouts belong to the same unresponsive episode',
    );
    expect(
      relay.currentPublishSpacing,
      NostrRelay.defaultPublishSpacing * 2,
      reason: 'the same episode must not multiply the send gap either',
    );
    // A genuinely new attempt after that rest may escalate the next episode.
    relay.clock = () => DateTime.now().add(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 6));
    final later = _Outcome(relay.publish(_event(6)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    expect(later.error, isA<TimeoutException>());
    expect(relay.restRemaining, greaterThan(const Duration(seconds: 9)));
    expect(relay.restRemaining, lessThanOrEqualTo(const Duration(seconds: 10)));
  });
}
