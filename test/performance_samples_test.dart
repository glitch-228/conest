import 'dart:ui' show FrameTiming;

import 'package:conest/src/debug_frame_capture.dart';
import 'package:conest/src/performance_samples.dart';
import 'package:flutter_test/flutter_test.dart';

FrameTiming frame({required int buildMicros, required int rasterMicros}) =>
    FrameTiming(
      vsyncStart: 0,
      buildStart: 1000,
      buildFinish: 1000 + buildMicros,
      rasterStart: 1000 + buildMicros,
      rasterFinish: 1000 + buildMicros + rasterMicros,
      rasterFinishWallTime: 1000 + buildMicros + rasterMicros,
    );

void main() {
  testWidgets('a replaced dispatcher listener stays visible and untouched', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    final capture = DebugFrameCapture();
    final original = dispatcher.onReportTimings;
    void replacement(List<FrameTiming> timings) {}
    try {
      dispatcher.onReportTimings = replacement;
      final diagnostics = capture.diagnostics();
      expect(diagnostics['dispatcherListenerChanged'], isTrue);
      expect(capture.frames.toJson()['frames'], 0);
      capture.dispose();
      expect(dispatcher.onReportTimings, replacement);
    } finally {
      dispatcher.onReportTimings = original;
      capture.dispose();
    }
  });

  testWidgets(
    'capture observes only engine reports and releases its listener',
    (tester) async {
      final binding = tester.binding;
      final scheduled = binding.hasScheduledFrame;
      final capture = DebugFrameCapture();
      addTearDown(capture.dispose);
      final diagnostics = capture.diagnostics();
      expect(diagnostics['bindingAvailable'], isTrue);
      expect(diagnostics['registered'], isTrue);
      expect(diagnostics['dispatcherListenerChanged'], isFalse);
      expect(diagnostics['timingBatches'], 0);
      expect(binding.hasScheduledFrame, scheduled);
      // Framework state alone must never fill missing engine evidence.
      expect(capture.frames.toJson()['frames'], 0);
      final deliver = binding.platformDispatcher.onReportTimings!;
      deliver([
        frame(buildMicros: 24000, rasterMicros: 4000),
        frame(buildMicros: 1000, rasterMicros: 2000),
      ]);
      expect(capture.frames.toJson()['frames'], 2);
      expect(capture.frames.toJson()['slow'], 1);
      expect(capture.diagnostics()['timingBatches'], 1);
      capture.dispose();
      deliver([frame(buildMicros: 3000, rasterMicros: 2000)]);
      expect(capture.frames.toJson()['frames'], 2);
      expect(capture.diagnostics()['registered'], isFalse);
      expect(binding.hasScheduledFrame, scheduled);
    },
  );

  test('a frame slower than its time to build or to draw counts as slow', () {
    final stats = FrameStats()
      ..addAll([
        for (var i = 0; i < 97; i++)
          frame(buildMicros: 4000, rasterMicros: 5000),
        frame(buildMicros: 20000, rasterMicros: 5000),
        frame(buildMicros: 4000, rasterMicros: 30000),
        frame(buildMicros: 16000, rasterMicros: 16000),
      ]);
    final json = stats.toJson();
    expect(json['frames'], 100);
    expect(json['slow'], 2);
    expect(json['slowShare'], 0.02);
    expect(json['buildP95Ms'], 4.0);
  });

  test('samples keep the latest ones, and percentiles come from them', () {
    final samples = DurationSamples(capacity: 4);
    for (final micros in [100000, 1000, 2000, 3000, 4000]) {
      samples.add(micros);
    }
    // The first (100 ms) fell out: the slowest kept is 4 ms.
    expect(samples.count, 5);
    expect(samples.percentileMs(1), 4.0);
    expect(samples.percentileMs(0.5), 3.0);
    expect(DurationSamples().percentileMs(0.95), 0);
  });
}
