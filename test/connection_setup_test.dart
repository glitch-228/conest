import 'dart:async';

import 'package:conest/src/connection_setup.dart';
import 'package:conest/src/transport_models.dart';
import 'package:conest/src/xmpp/xmpp_registration.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> settled(ConnectionSetup setup) async {
  if (!setup.busy) return;
  final done = Completer<void>();
  void listen() {
    if (!setup.busy && !done.isCompleted) done.complete();
  }

  setup.addListener(listen);
  try {
    await done.future.timeout(const Duration(seconds: 5));
  } finally {
    setup.removeListener(listen);
  }
}

void main() {
  test(
    'skip schedules every automatic route once with bounded concurrency',
    () async {
      final called = <TransportKind>[];
      final gate = Completer<void>();
      final setup = ConnectionSetup(
        current: () => true,
        attempt: (kind, {required background, required solve}) async {
          expect(background, isTrue);
          called.add(kind);
          await gate.future;
          return SetupResult.configured;
        },
      );
      for (var i = 0; i < 2; i++) {
        setup.start(
          automaticRoutes,
          background: true,
          solve: (_) async => null,
        );
      }
      expect(called, hasLength(2));
      gate.complete();
      await settled(setup);
      expect(called, unorderedEquals(automaticRoutes));
      expect(setup.states.values, everyElement(SetupResult.configured));
      expect(called, isNot(contains(TransportKind.discord)));
      expect(called, isNot(contains(TransportKind.telegram)));
    },
  );

  test(
    'registration owns its retry budget and cancelled input stays deferred',
    () async {
      final called = <TransportKind, int>{};
      final setup = ConnectionSetup(
        current: () => true,
        attempt: (kind, {required background, required solve}) async {
          called[kind] = (called[kind] ?? 0) + 1;
          if (kind == TransportKind.xmpp) {
            throw const XmppRegistrationCancelled();
          }
          if (kind == TransportKind.bitchat && !background) {
            return SetupResult.configured;
          }
          return SetupResult.failed;
        },
      );
      setup.start(
        [
          TransportKind.xmpp,
          TransportKind.nostr,
          TransportKind.deltaChat,
          TransportKind.bitchat,
        ],
        background: true,
        solve: (_) async => null,
      );
      await settled(setup);
      expect(called, {
        TransportKind.xmpp: 1,
        TransportKind.nostr: 2,
        TransportKind.deltaChat: 1,
        TransportKind.bitchat: 2,
      });
      expect(setup.states[TransportKind.xmpp], SetupResult.needsInput);
      setup.start(
        [TransportKind.bitchat],
        background: false,
        solve: (_) async => null,
      );
      await settled(setup);
      expect(setup.states[TransportKind.bitchat], SetupResult.configured);
      expect(called[TransportKind.bitchat], 3);
      expect(called[TransportKind.xmpp], 1);
    },
  );

  test(
    'queued account checks never turn into registrations after removal',
    () async {
      final called = <TransportKind>[];
      final gate = Completer<void>();
      final saved = {TransportKind.deltaChat, TransportKind.xmpp};
      final setup = ConnectionSetup(
        current: () => true,
        stillConfigured: saved.contains,
        attempt: (kind, {required background, required solve}) async {
          called.add(kind);
          await gate.future;
          return SetupResult.configured;
        },
      );
      setup.start(
        [TransportKind.lan, TransportKind.iroh, ...saved],
        background: true,
        solve: (_) async => null,
      );
      expect(called, [TransportKind.lan, TransportKind.iroh]);
      saved.clear();
      gate.complete();
      await settled(setup);
      for (final route in [TransportKind.deltaChat, TransportKind.xmpp]) {
        expect(setup.states[route], SetupResult.needsInput);
        setup.start([route], background: true, solve: (_) async => null);
      }
      await settled(setup);
      expect(called, [TransportKind.lan, TransportKind.iroh]);
      setup.start(
        [TransportKind.xmpp],
        background: false,
        solve: (_) async => null,
      );
      await settled(setup);
      expect(called, [
        TransportKind.lan,
        TransportKind.iroh,
        TransportKind.xmpp,
      ]);
    },
  );

  test('profile replacement drops pending routes and late results', () async {
    var current = true;
    final gate = Completer<void>();
    var calls = 0;
    final setup = ConnectionSetup(
      current: () => current,
      attempt: (kind, {required background, required solve}) async {
        calls++;
        await gate.future;
        return SetupResult.configured;
      },
    );
    setup.start(automaticRoutes, background: false, solve: (_) async => null);
    current = false;
    gate.complete();
    await settled(setup);
    expect(calls, 2);
    expect(setup.states.values, isNot(contains(SetupResult.configured)));
  });
}
