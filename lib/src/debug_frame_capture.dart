import 'dart:ui' show FrameTiming, TimingsCallback;

import 'package:flutter/foundation.dart' show kDebugMode, kProfileMode;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'performance_samples.dart';

/// Observes existing engine reports during one automatic run. Read scheduler
/// state only at the boundaries. A frame number can advance without a timing
/// report and must never count as a rasterized frame or a latency sample.
final class DebugFrameCapture {
  DebugFrameCapture() {
    final SchedulerBinding scheduler;
    try {
      scheduler = SchedulerBinding.instance;
    } catch (_) {
      // Some controller tests have no Flutter binding.
      return;
    }
    _scheduler = scheduler;
    try {
      scheduler.addTimingsCallback(_receive);
      _registered = true;
    } catch (_) {
      // Flutter appends the listener before checking dispatcher ownership.
      // An interrupted registration must not retain this run.
      scheduler.removeTimingsCallback(_receive);
      return;
    }
    _listener = scheduler.platformDispatcher.onReportTimings;
    _start = _snapshot(scheduler);
  }

  final frames = FrameStats();
  SchedulerBinding? _scheduler;
  TimingsCallback? _listener;
  Map<String, Object?>? _start;
  bool _registered = false;
  int _batches = 0;

  void _receive(List<FrameTiming> timings) {
    if (!_registered) return;
    _batches++;
    frames.addAll(timings);
  }

  Map<String, Object?> _snapshot(SchedulerBinding binding) => {
    'lifecycle': binding.lifecycleState?.name,
    'framesEnabled': binding.framesEnabled,
    'engineFrameNumber': binding.platformDispatcher.frameData.frameNumber,
    'dispatcherListener': binding.platformDispatcher.onReportTimings != null,
    if (binding is WidgetsBinding) ...{
      'sendFramesToEngine': binding.sendFramesToEngine,
      'hasRenderView': binding.renderViews.isNotEmpty,
      'firstFrameRasterized': binding.firstFrameRasterized,
    },
  };

  Map<String, Object?> diagnostics() => {
    'mode': kProfileMode
        ? 'profile'
        : kDebugMode
        ? 'debug'
        : 'release',
    'bindingAvailable': _scheduler != null,
    'registered': _registered,
    'timingBatches': _batches,
    'start': ?_start,
    if (_scheduler case final binding?) ...{
      'current': _snapshot(binding),
      if (_registered)
        'dispatcherListenerChanged':
            _listener != binding.platformDispatcher.onReportTimings,
    },
  };

  void dispose() {
    if (!_registered) return;
    _registered = false;
    _scheduler!.removeTimingsCallback(_receive);
    _listener = null;
  }
}
