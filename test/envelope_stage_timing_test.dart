import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:conest/src/envelope_stage_timing.dart';
import 'package:conest/src/ratchet.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ratchet_engine.dart';

void main() {
  test(
    'awaited failure is recorded and rethrown, reset fences old work',
    () async {
      final timings = EnvelopeStageTimings();
      final gate = Completer<void>();
      final pending = timings.measure(
        EnvelopeStage.ackDecrypt,
        () => gate.future,
      );
      expect(timings.toJson(), isEmpty);
      timings.clear();
      gate.complete();
      await pending;
      expect(timings.toJson(), isEmpty);

      final error = StateError('failed');
      await expectLater(
        timings.measure(
          EnvelopeStage.attachmentPrepare,
          () async => throw error,
        ),
        throwsA(same(error)),
      );
      expect((timings.toJson()['attachmentPrepare']! as Map)['count'], 1);
    },
  );

  test('fixed stages retain bounded samples and finish only once', () {
    final timings = EnvelopeStageTimings();
    for (var i = 0; i < 300; i++) {
      final finish = timings.start(EnvelopeStage.ratchetEngine);
      finish();
      finish();
    }
    final stats = timings.toJson()['ratchetEngine']! as Map;
    expect(stats['count'], 300);
    expect(stats['sampleCount'], 256);
    expect(timings.toJson().length, 1);
    timings.clear();
    expect(timings.toJson(), isEmpty);
    timings.close();
    timings.start(EnvelopeStage.ackDecrypt)();
    expect(timings.toJson(), isEmpty);
  });

  test(
    'peer queue and durable store wait are separate, without releasing data',
    () async {
      final engine = FakeRatchetEngine(random: Random(7));
      final store = _GatedStore();
      final timings = EnvelopeStageTimings();
      final alice = RatchetSessions(
        engine: engine,
        store: store,
        stageTimings: timings,
      );
      final bob = RatchetSessions(engine: engine, store: MemoryRatchetStore());
      await alice.startSession('bob', await bob.createBundle());
      timings.clear();
      store.gate = Completer<void>();
      store.entered = Completer<void>();
      var encrypted = false;
      final send = alice.encrypt('bob', utf8.encode('one')).then((value) {
        encrypted = true;
        return value;
      });
      await store.entered!.future;
      var inspected = false;
      final status = alice.hasSession('bob').then((value) {
        inspected = true;
        return value;
      });
      await Future<void>.delayed(Duration.zero);
      expect(encrypted, isFalse, reason: 'ciphertext waits for durable state');
      expect(
        inspected,
        isFalse,
        reason: 'peer operation waits behind the write',
      );
      expect(timings.toJson().containsKey('ratchetWrite'), isFalse);
      store.gate!.complete();
      await send;
      expect(await status, isTrue);
      final json = timings.toJson();
      expect(
        json,
        contains('ratchetWrite'),
        reason: 'the actual durable write is observed',
      );
      expect((json['ratchetWrite']! as Map)['count'], 1);
      expect((json['ratchetPeerQueue']! as Map)['count'], 2);
      expect((json['ratchetEngine']! as Map)['count'], 1);
      expect(json.toString(), isNot(contains('bob')));
      expect(json.toString(), isNot(contains('one')));
    },
  );
}

class _GatedStore extends MemoryRatchetStore {
  Completer<void>? gate;
  Completer<void>? entered;

  @override
  Future<void> writePeer(String deviceId, RatchetPeerState state) async {
    entered?.complete();
    await gate?.future;
    await super.writePeer(deviceId, state);
  }
}
