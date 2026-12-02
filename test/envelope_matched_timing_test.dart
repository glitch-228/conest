import 'dart:async';

import 'package:conest/src/envelope_stage_timing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'disabled timing performs actions without allocating stage clocks',
    () async {
      final timings = EnvelopeStageTimings(
        enabled: false,
        stopwatch: () => throw StateError('clock allocated'),
      );
      expect(
        await timings.envelope(
          EnvelopeSampleKind.ack,
          () => timings.measure(EnvelopeStage.ackDecrypt, () async => 42),
        ),
        42,
      );
      expect(timings.measureSync(EnvelopeStage.ratchetEngine, () => 7), 7);
      expect(timings.toJson(), isEmpty);
      expect(timings.matchedJson()['completedCount'], 0);
    },
  );

  test(
    'overlapping envelopes match their own stages, unrelated work excluded',
    () async {
      final timings = EnvelopeStageTimings();
      final a = Completer<void>();
      final b = Completer<void>();
      final left = timings.envelope(
        EnvelopeSampleKind.ack,
        () => timings.measure(EnvelopeStage.ackDecrypt, () => a.future),
      );
      final right = timings.envelope(
        EnvelopeSampleKind.attachment,
        () => timings.measure(EnvelopeStage.attachmentPrepare, () => b.future),
      );
      final unrelated = timings.measure(EnvelopeStage.ratchetEngine, () async {
        await Future<void>.delayed(const Duration(milliseconds: 125));
      });
      await unrelated;
      a.complete();
      b.complete();
      await Future.wait([left, right]);
      final samples = timings.matchedJson()['samples']! as List;
      expect(samples, hasLength(2));
      for (final sample in samples) {
        final spans = sample['spans'] as List;
        expect(spans, hasLength(1));
        expect(
          spans.single['stage'],
          sample['kind'] == 'ack' ? 'ackDecrypt' : 'attachmentPrepare',
        );
        expect(spans.single['durationMs'], greaterThanOrEqualTo(100));
        expect(
          sample['durationMs'],
          greaterThanOrEqualTo(spans.single['durationMs']),
        );
        expect(
          sample['coveredMs'] + sample['residualMs'],
          closeTo(sample['durationMs'], 0.001),
        );
        expect(spans.single['incomplete'], isFalse);
      }
    },
  );

  test(
    'nested spans use union coverage, failure preserved without error text',
    () async {
      final timings = EnvelopeStageTimings();
      final error = StateError('private error text');
      await expectLater(
        timings.envelope(
          EnvelopeSampleKind.ack,
          () => timings.measure(
            EnvelopeStage.ackDecrypt,
            () => timings.measure(EnvelopeStage.ratchetWrite, () async {
              await Future<void>.delayed(const Duration(milliseconds: 125));
              throw error;
            }),
          ),
        ),
        throwsA(same(error)),
      );
      final sample = (timings.matchedJson()['samples']! as List).single as Map;
      final spans = sample['spans'] as List;
      expect(sample['failed'], isTrue);
      expect(spans, hasLength(2));
      expect(sample['coveredMs'], lessThanOrEqualTo(sample['durationMs']));
      expect(
        sample['coveredMs'] + sample['residualMs'],
        closeTo(sample['durationMs'], 0.001),
      );
      expect(
        timings.matchedJson().toString(),
        isNot(contains('private error text')),
      );
    },
  );

  test(
    'reset fences unfinished envelope and close disables new collection',
    () async {
      final timings = EnvelopeStageTimings();
      final gate = Completer<void>();
      final pending = timings.envelope(
        EnvelopeSampleKind.ack,
        () => gate.future,
      );
      timings.clear();
      gate.complete();
      await pending;
      expect(timings.matchedJson()['samples'], isEmpty);
      expect(timings.matchedJson()['completedCount'], 0);
      timings.close();
      expect(
        await timings.envelope(EnvelopeSampleKind.ack, () async => 42),
        42,
      );
      expect(timings.matchedJson()['completedCount'], 0);
    },
  );

  test(
    'fast handlers are excluded and active scopes/spans are bounded',
    () async {
      final fast = EnvelopeStageTimings(stopwatch: () => _ZeroWatch());
      await fast.envelope(EnvelopeSampleKind.ack, () async {});
      expect(fast.matchedJson()['samples'], isEmpty);
      final timings = EnvelopeStageTimings();
      final gate = Completer<void>();
      final jobs = [
        for (var i = 0; i < EnvelopeStageTimings.maxActiveScopes + 2; i++)
          timings.envelope(EnvelopeSampleKind.ack, () async {
            for (var j = 0; j < EnvelopeStageTimings.maxSpans + 1; j++) {
              timings.start(EnvelopeStage.ackDecrypt)();
            }
            await gate.future;
          }),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 125));
      gate.complete();
      await Future.wait(jobs);
      expect(timings.matchedJson()['droppedScopes'], 2);
      final samples = timings.matchedJson()['samples']! as List;
      expect(samples, hasLength(EnvelopeStageTimings.maxSlowSamples));
      for (final sample in samples) {
        expect(sample['spans'], hasLength(EnvelopeStageTimings.maxSpans));
        expect(sample['droppedSpans'], 1);
      }
    },
  );

  test('detached stage completion cannot mutate a finished sample', () async {
    final timings = EnvelopeStageTimings();
    final gate = Completer<void>();
    late Future<void> detached;
    await timings.envelope(EnvelopeSampleKind.groupCall, () async {
      detached = timings.measure(
        EnvelopeStage.groupCallReceive,
        () => gate.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 125));
    });
    final before = timings.matchedJson()['samples'].toString();
    final sample = (timings.matchedJson()['samples']! as List).single;
    expect((sample['spans'] as List).single['incomplete'], isTrue);
    gate.complete();
    await detached;
    expect(timings.matchedJson()['samples'].toString(), before);
  });
}

class _ZeroWatch extends Stopwatch {
  @override
  int get elapsedMicroseconds => 0;
}
