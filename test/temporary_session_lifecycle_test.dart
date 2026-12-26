import 'dart:async';

import 'package:conest/src/temporary_session_lifecycle.dart';
import 'package:conest/src/temporary_vault_key.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('invalid expiry leaves the key with its caller', () async {
    final key = TemporaryVaultKey();
    addTearDown(key.clear);
    expect(
      () => TemporarySessionLifecycle(
        key: key,
        expiresAt: Duration.zero,
        now: () => Duration.zero,
      ),
      throwsArgumentError,
    );
    expect(await key.readOrCreateKey(), hasLength(32));
  });

  test(
    'expiry retires admission, drains held work, then clears the key',
    () async {
      var now = Duration.zero;
      final key = TemporaryVaultKey();
      final session = TemporarySessionLifecycle(
        key: key,
        expiresAt: const Duration(minutes: 1),
        now: () => now,
      );
      final held = Completer<void>();
      final running = session.run(() async {
        await key.readOrCreateKey();
        await held.future;
        return 1;
      });
      final retired = expectLater(running, throwsStateError);
      now = const Duration(minutes: 1);
      session.expireIfDue();
      expect(session.state, TemporarySessionState.draining);
      await expectLater(session.run(() async => 2), throwsStateError);
      expect(await key.readOrCreateKey(), hasLength(32));
      final closing = session.close();
      held.complete();
      await retired;
      await closing;
      expect(session.state, TemporarySessionState.disposed);
      await expectLater(key.readOrCreateKey(), throwsStateError);
      await session.close();
    },
  );

  test('failed work releases its slot and revoke drains', () async {
    final key = TemporaryVaultKey();
    final session = TemporarySessionLifecycle(
      key: key,
      expiresAt: const Duration(seconds: 10),
      now: () => Duration.zero,
    );
    await expectLater(
      session.run<void>(() => throw StateError('failed')),
      throwsStateError,
    );
    expect(await session.run(() async => 42), 42);
    await session.close();
    await expectLater(key.readOrCreateKey(), throwsStateError);
  });

  test('clock rollback fails closed and cannot extend the session', () async {
    var now = const Duration(seconds: 2);
    final key = TemporaryVaultKey();
    final session = TemporarySessionLifecycle(
      key: key,
      expiresAt: const Duration(seconds: 10),
      now: () => now,
    );
    now = const Duration(seconds: 1);
    await expectLater(session.run(() async => 1), throwsStateError);
    await session.close();
    expect(session.state, TemporarySessionState.disposed);
  });

  test('clock failure retires admission', () async {
    var failed = false;
    final key = TemporaryVaultKey();
    final session = TemporarySessionLifecycle(
      key: key,
      expiresAt: const Duration(seconds: 10),
      now: () {
        if (failed) throw StateError('clock failed');
        return Duration.zero;
      },
    );
    failed = true;
    await expectLater(session.run(() async => 1), throwsStateError);
    await session.close();
    await expectLater(key.readOrCreateKey(), throwsStateError);
  });

  test(
    'a full session refuses another operation without discarding held work',
    () async {
      final key = TemporaryVaultKey();
      final session = TemporarySessionLifecycle(
        key: key,
        expiresAt: const Duration(seconds: 10),
        now: () => Duration.zero,
      );
      final held = Completer<void>();
      final operations = List.generate(
        TemporarySessionLifecycle.maxActive,
        (_) => session.run(() => held.future),
      );
      await expectLater(session.run(() async {}), throwsStateError);
      held.complete();
      await Future.wait(operations);
      await session.close();
    },
  );
}
