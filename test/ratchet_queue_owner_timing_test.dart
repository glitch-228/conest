import 'dart:async';

import 'package:conest/src/envelope_stage_timing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unloaded control has no preceding owner or active residue', () async {
    final timings = EnvelopeStageTimings();
    final ticket = timings.queueOperation(Object(), RatchetOperation.status)!;
    await timings.envelope(EnvelopeSampleKind.ack, () async {
      await timings.runOperation(ticket, () async {
        await timings.measure(EnvelopeStage.ratchetWrite, () async {});
      });
    });
    expect(timings.matchedJson()['activeOperations'], 0);
    expect(timings.matchedJson()['samples'], isEmpty);
    expect(ticket.stages.keys, contains(EnvelopeStage.ratchetWrite));
    expect(ticket.failed, isFalse);
  });

  test('owner tickets are bounded and overflow is explicit', () async {
    final timings = EnvelopeStageTimings();
    final tail = Object();
    for (var i = 0; i < EnvelopeStageTimings.maxActiveOperations; i++) {
      final ticket = timings.queueOperation(tail, RatchetOperation.status)!;
      ticket.tail = tail;
    }
    expect(timings.queueOperation(tail, RatchetOperation.encrypt), isNull);
    await timings.envelope(EnvelopeSampleKind.ack, () async {
      expect(timings.queueOperation(tail, RatchetOperation.decrypt), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 110));
    });
    final sample = (timings.matchedJson()['samples'] as List).single as Map;
    expect(sample['queueOwnersOverflow'], isTrue);
    expect(sample['operationHistoryIncomplete'], isTrue);
    expect(sample['queueOwners'] as List, hasLength(16));
    expect(timings.matchedJson()['activeOperations'], 64);
    expect(timings.matchedJson()['droppedOperations'], 2);
    timings.clear();
    expect(timings.matchedJson()['activeOperations'], 0);
  });

  test(
    'owner failure propagates and late reset completion stays cleared',
    () async {
      final timings = EnvelopeStageTimings();
      final ticket = timings.queueOperation(
        Object(),
        RatchetOperation.encrypt,
      )!;
      final gate = Completer<void>();
      final error = StateError('controlled');
      final run = timings.runOperation(ticket, () async {
        await gate.future;
        throw error;
      });
      final assertion = expectLater(run, throwsA(same(error)));
      timings.clear();
      gate.complete();
      await assertion;
      expect(timings.matchedJson()['activeOperations'], 0);
      expect(timings.matchedJson()['samples'], isEmpty);
      expect(ticket.failed, isTrue);
      timings.close();
      expect(timings.queueOperation(Object(), RatchetOperation.status), isNull);
    },
  );

  test(
    'disabled operation collection has no tickets and preserves errors',
    () async {
      final timings = EnvelopeStageTimings(enabled: false);
      final ticket = timings.queueOperation(Object(), RatchetOperation.encrypt);
      expect(ticket, isNull);
      final error = StateError('controlled');
      await expectLater(
        timings.runOperation(ticket, () async => throw error),
        throwsA(same(error)),
      );
      expect(timings.matchedJson()['activeOperations'], 0);
      expect(timings.matchedJson()['droppedOperations'], 0);
      expect(timings.matchedJson()['samples'], isEmpty);
    },
  );
}
