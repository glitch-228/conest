import 'dart:ui' show FrameTiming;

import 'duration_samples.dart';

export 'duration_samples.dart';

/// Frame timings from the engine: how many frames, how many took longer
/// than a frame's time to build or to draw, and the slow end of each.
class FrameStats {
  FrameStats({this.budget = const Duration(microseconds: 16667)});

  /// A frame slower than this to build or to draw is slow.
  final Duration budget;
  final DurationSamples build = DurationSamples(capacity: 4096);
  final DurationSamples raster = DurationSamples(capacity: 4096);
  int frames = 0;
  int slow = 0;

  void addAll(List<FrameTiming> timings) {
    for (final timing in timings) {
      frames++;
      final b = timing.buildDuration;
      final r = timing.rasterDuration;
      build.add(b.inMicroseconds);
      raster.add(r.inMicroseconds);
      if (b > budget || r > budget) slow++;
    }
  }

  Map<String, Object> toJson() => {
    'frames': frames,
    'slow': slow,
    'slowShare': frames == 0 ? 0.0 : slow / frames,
    'buildP95Ms': build.percentileMs(0.95),
    'rasterP95Ms': raster.percentileMs(0.95),
  };
}
