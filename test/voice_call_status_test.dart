import 'package:conest/src/feature_models.dart';
import 'package:conest/src/ui/voice_call_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'only visible connected time ticks, and only the label rebuilds',
    (tester) async {
      final start = tester.binding.clock.now();
      int reads = 0, builds = 0;
      Widget screen(VoiceCallState state, {bool visible = true}) => MaterialApp(
        home: TickerMode(
          enabled: visible,
          child: Builder(
            builder: (_) {
              builds++;
              return VoiceCallStatus(
                call: VoiceCallSession(
                  callId: 'call',
                  peerDeviceId: 'peer',
                  outgoing: true,
                  startedAt: start,
                  state: state,
                ),
                now: () {
                  reads++;
                  return tester.binding.clock.now();
                },
              );
            },
          ),
        ),
      );
      Future<void> idle() async {
        final before = reads;
        await tester.pump(const Duration(seconds: 2));
        expect(reads, before);
      }

      await tester.pumpWidget(screen(VoiceCallState.ringing));
      await tester.pump();
      await idle();
      await tester.pumpWidget(screen(VoiceCallState.connected));
      final prior = builds;
      expect(find.text('Connected · 00:02'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Connected · 00:03'), findsOneWidget);
      expect(builds, prior);
      await tester.pumpWidget(screen(VoiceCallState.connected, visible: false));
      await idle();
      await tester.pumpWidget(screen(VoiceCallState.connected));
      expect(find.text('Connected · 00:05'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await idle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Connected · 00:07'), findsOneWidget);
      final context = tester.element(find.byType(VoiceCallStatus));
      final dialog = showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('Output')),
      );
      await tester.pumpAndSettle();
      await idle();
      Navigator.of(context).pop();
      await dialog;
      await tester.pumpAndSettle();
      final resumed = reads;
      await tester.pump(const Duration(seconds: 1));
      expect(reads, greaterThan(resumed));
      await tester.pumpWidget(screen(VoiceCallState.reconnecting));
      expect(find.text('Reconnecting…'), findsOneWidget);
      await idle();
      await tester.pumpWidget(screen(VoiceCallState.ended));
      expect(find.text('Call ended'), findsOneWidget);
      await idle();
      await tester.pumpWidget(const SizedBox());
    },
  );
}
