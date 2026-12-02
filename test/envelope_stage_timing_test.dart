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
      var micros = 0;
      final timings = EnvelopeStageTimings(
        stopwatch: () => _Watch(() => micros),
      );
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
      final status = timings.envelope(EnvelopeSampleKind.ack, () => alice.hasSession('bob')).then((value) {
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
      expect(await timings.envelope(EnvelopeSampleKind.ack, () => alice.hasSession('unrelated')), isFalse);
      micros += 7000000;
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
      expect((json['ratchetPeerQueue']! as Map)['count'], 3);
      expect((json['ratchetEngine']! as Map)['count'], 1);
      expect((json['ratchetWrite']! as Map)['maxMs'], 7000);
      expect((json['ratchetPeerQueue']! as Map)['maxMs'], 7000);
      expect((json['ratchetEngine']! as Map)['maxMs'], 0);
      final matched = timings.matchedJson();
      final sample = (matched['samples'] as List).single as Map;
      final owner = (sample['queueOwners'] as List).single as Map;
      expect(owner['operation'], 'encrypt');
      expect(owner['incomplete'], isFalse);
      expect(owner['failed'], isFalse);
      expect(owner['enqueueMs'] as num, lessThanOrEqualTo(owner['startMs'] as num));
      expect(owner['startMs'] as num, lessThanOrEqualTo(owner['endMs'] as num));
      expect((owner['overlappingStageTotalsMs'] as Map)['ratchetWrite'], 7000);
      expect(sample['queueOwnersOverflow'], isFalse);
      expect(matched['activeOperations'], 0);
      expect(matched.toString(), isNot(contains('unrelated')));
      expect(matched.toString(), isNot(contains('bob')));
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

class _Watch extends Stopwatch {
  _Watch(this.now);
  final int Function() now;
  int _started = 0;
  int _elapsed = 0;
  bool _running = false;

  @override
  void start() { _started = now(); _running = true; }
  @override
  void stop() { _elapsed = now() - _started; _running = false; }
  @override
  int get elapsedMicroseconds => _running ? now() - _started : _elapsed;
}
