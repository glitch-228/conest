import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/beam_note_android.dart';
import 'package:conest/src/beam_note_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('beam-test');
  const picker = AndroidBeamNotePicker(channel: channel);
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  void fake(Future<Object?> Function(MethodCall) answer) {
    messenger.setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return answer(call);
    });
  }

  testWidgets('cancel and stale chooser never read or write', (tester) async {
    fake((_) async => null);
    expect(await picker.chooseDestination(), isNull);
    expect(await picker.chooseSource(() => true), isNull);
    fake((c) async => c.method == 'pickBeamNote' ? 'ticket' : null);
    expect(await picker.chooseSource(() => false), isNull);
    final dest = (await picker.chooseDestination())!;
    await expectLater(dest.write(Uint8List(1), () => false), throwsStateError);
    await expectLater(dest.write(Uint8List(1), () => true), throwsStateError);
    await dest.discard();
    expect(calls.map((c) => c.method), [
      'pickBeamNote',
      'pickBeamNote',
      'pickBeamNote',
      'discardBeamNote',
      'pickBeamNote',
      'discardBeamNote',
    ]);
  });
  testWidgets('activity does not resume so the ticket is discarded', (
    tester,
  ) async {
    fake((c) async => c.method == 'pickBeamNote' ? 'pending' : null);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final result = picker.chooseDestination();
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    expect(await result, isNull);
    expect(calls.last.method, 'discardBeamNote');
    expect((calls.last.arguments as Map)['ticket'], 'pending');
  });
  testWidgets('bounded source rechecks owner after held provider read', (
    tester,
  ) async {
    for (final n in [
      0,
      1,
      beamNoteMaxPackageBytes,
      beamNoteMaxPackageBytes + 1,
    ]) {
      fake(
        (c) async => switch (c.method) {
          'pickBeamNote' => 'x',
          'readBeamNote' => Uint8List(n),
          _ => null,
        },
      );
      final bytes = picker.chooseSource(() => true);
      if (n == 0 || n > beamNoteMaxPackageBytes) {
        await expectLater(bytes, throwsFormatException);
      } else {
        expect((await bytes)!.length, n);
      }
      expect(calls.last.method, 'discardBeamNote');
    }
    final read = Completer<Uint8List>();
    fake(
      (c) async => switch (c.method) {
        'pickBeamNote' => 'x',
        'readBeamNote' => read.future,
        _ => null,
      },
    );
    var current = true;
    final result = picker.chooseSource(() => current);
    await tester.pump();
    expect(calls.last.method, 'readBeamNote');
    current = false;
    read.complete(Uint8List(1));
    expect(await result, isNull);
    expect(calls.last.method, 'discardBeamNote');
  });
  testWidgets('issued write is one-shot including failure', (tester) async {
    for (final ok in [true, false]) {
      final issued = Completer<bool>();
      fake(
        (c) async => switch (c.method) {
          'pickBeamNote' => 'x',
          'writeBeamNote' => issued.future,
          _ => null,
        },
      );
      final dest = (await picker.chooseDestination())!;
      final write = dest.write(Uint8List(4), () => true);
      await tester.pump();
      expect(calls.last.method, 'writeBeamNote');
      await expectLater(dest.write(Uint8List(1), () => true), throwsStateError);
      await dest.discard();
      issued.complete(ok);
      if (ok) {
        await write;
      } else {
        await expectLater(write, throwsStateError);
      }
      expect(calls.last.method, 'discardBeamNote');
    }
    expect(calls.where((c) => c.method == 'writeBeamNote'), hasLength(2));
  });
}
