import 'dart:ui' show AppLifecycleState;

import 'package:conest/src/desktop_tray.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a visible native redraw can precede the first lifecycle event', (
    tester,
  ) async {
    const channel = MethodChannel('dev.conest.conest/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'enableWakeTrace') return null;
      expect(call.method, 'listenForRedraw');
      return 1;
    });
    Future<void> redraw(int generation) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('redraw', generation)),
        null,
      );
    }

    var frames = 0;
    final tray = DesktopTray(window: channel);
    final binding = tester.binding;
    expect(binding.lifecycleState, isNull);
    try {
      await tray.attachWindow(scheduleFrame: () => frames++);
      await redraw(2);
      expect(frames, 0);
      await redraw(1);
      expect(frames, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(frames, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await redraw(1);
      expect(frames, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await redraw(1);
      expect(frames, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await redraw(1);
      expect(frames, 1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(frames, 2);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(frames, 2);
    } finally {
      tray.detachWindow();
    }
  });
}
