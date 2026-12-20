import 'dart:async';

import 'package:conest/src/ui/voice_call_output.dart';
import 'package:conest/src/voice_call_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final change in [
    'ready',
    'changed call',
    'new service',
    'covered',
    'inactive',
    'disposed',
    'late failure',
    'failure',
    'retired dialog',
  ]) {
    testWidgets('call output selection with $change', (tester) async {
      final media = _Media();
      final service = VoiceCallService(
        localDeviceId: 'alice',
        transport: _Transport(),
        media: media,
        now: tester.binding.clock.now,
      );
      Future<void> connect() async {
        final call = await service.startOutgoing('bob');
        await service.onAccepted(callId: call.callId);
      }

      await connect();
      VoiceCallService? live = service;
      final reports = <String>[];
      Widget screen() => MaterialApp(
        home: Scaffold(
          body: VoiceCallOutputButton(
            call: service.active!,
            service: service,
            currentService: () => live,
            report: reports.add,
          ),
        ),
      );
      await tester.pumpWidget(screen());
      final button = find.byType(VoiceCallOutputButton);
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump();
      expect(media.enumerations, 1);
      if (change == 'covered') {
        Navigator.of(tester.element(button)).push(
          MaterialPageRoute<void>(builder: (_) => const Text('Other screen')),
        );
      } else if (change == 'inactive') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      } else if (change == 'disposed') {
        await tester.pumpWidget(const SizedBox());
      } else if (change == 'changed call') {
        await service.end();
        await connect();
      }
      media.devices.complete(['Headphones']);
      await tester.pumpAndSettle();
      if ([
        'covered',
        'inactive',
        'disposed',
        'changed call',
      ].contains(change)) {
        expect(find.byType(AlertDialog), findsNothing);
        if (change == 'inactive') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
      } else if (change == 'retired dialog') {
        expect(find.byType(AlertDialog), findsOneWidget);
        await service.end();
        await connect();
        await tester.pumpWidget(screen());
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
      } else {
        expect(find.text('Headphones'), findsOneWidget);
        if (change == 'new service') live = null;
        await tester.tap(find.text('Headphones'));
        await tester.pumpAndSettle();
        if (change != 'new service') {
          expect(media.selected, ['Headphones']);
          if (change == 'ready') {
            media.result.complete();
          } else {
            if (change == 'late failure') await service.end();
            media.result.completeError(StateError('Gone'));
          }
          await tester.pump();
        }
      }
      if (change == 'ready') {
        expect(reports.single, contains('Headphones'));
      } else if (change == 'failure') {
        expect(reports.single, contains('Gone'));
      } else {
        expect(reports, isEmpty);
        if (change != 'late failure') expect(media.selected, isEmpty);
      }
      await tester.pumpWidget(const SizedBox());
      await service.dispose();
    });
  }
}

class _Transport implements VoiceCallSignalTransport {
  @override
  Future<void> send(VoiceCallSignal signal) async {}
}

class _Media extends UnavailableVoiceCallMediaEngine {
  final devices = Completer<List<String>>();
  final result = Completer<void>();
  final selected = <String>[];
  int enumerations = 0;
  @override
  bool get available => true;
  @override
  Future<void> prepare() async {}
  @override
  Future<void> open({
    required String peerDeviceId,
    required bool outgoing,
  }) async {}
  @override
  Future<List<String>> availableOutputDevices() {
    enumerations++;
    return devices.future;
  }

  @override
  Future<void> selectOutputDevice(String name) {
    selected.add(name);
    return result.future;
  }
}
