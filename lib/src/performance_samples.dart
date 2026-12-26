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
  int _buildRunMaxMicros = 0;
  int _rasterRunMaxMicros = 0;

  void addAll(List<FrameTiming> timings) {
    final budgetMicros = budget.inMicroseconds;
    for (final timing in timings) {
      frames++;
      final buildMicros = timing.buildDuration.inMicroseconds;
      final rasterMicros = timing.rasterDuration.inMicroseconds;
      build.add(buildMicros);
      raster.add(rasterMicros);
      if (buildMicros > _buildRunMaxMicros) {
        _buildRunMaxMicros = buildMicros;
      }
      if (rasterMicros > _rasterRunMaxMicros) {
        _rasterRunMaxMicros = rasterMicros;
      }
      if (buildMicros > budgetMicros || rasterMicros > budgetMicros) slow++;
    }
  }

  /// Percentiles describe the latest `sampledFrames` in the report. The
  /// counts, slow share, and run maxima describe every frame observed.
  Map<String, Object> toJson() {
    final buildSummary = build.distributionMs();
    final rasterSummary = raster.distributionMs();
    return {
      'frames': frames,
      'sampledFrames': build.retainedCount,
      'slow': slow,
      'slowShare': frames == 0 ? 0.0 : slow / frames,
      'buildP50Ms': buildSummary.p50Ms,
      'buildP95Ms': buildSummary.p95Ms,
      'buildRunMaxMs': _buildRunMaxMicros / 1000,
      'rasterP50Ms': rasterSummary.p50Ms,
      'rasterP95Ms': rasterSummary.p95Ms,
      'rasterRunMaxMs': _rasterRunMaxMicros / 1000,
    };
  }
}
