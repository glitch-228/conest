import "dart:async";
import "dart:typed_data";

import "package:flutter_test/flutter_test.dart";
import "package:conest/src/beam_note_picker.dart";
import "package:conest/src/beam_note_windows.dart";

void main() {
  test("a destination is single use and freezes bytes", () async {
    Uint8List? received;
    final picker = WindowsBeamNotePicker.testing(
      selectDestination: () async => "chosen",
      selectSource: () async => null,
      read: (_) async => Uint8List(0),
      write: (_, bytes) async {
        received = bytes;
      },
    );
    final target = (await picker.chooseDestination())!;
    final bytes = Uint8List.fromList([1, 2]);
    await target.write(bytes, () => true);
    bytes[0] = 9;
    expect(received, [1, 2]);
    await expectLater(target.write(bytes, () => true), throwsStateError);
  });

  test(
    "revocation while preparing never hands ciphertext to the writer",
    () async {
      final preparing = Completer<void>();
      var current = true;
      var writes = 0;
      final picker = WindowsBeamNotePicker.testing(
        selectDestination: () async => "chosen",
        selectSource: () async => null,
        read: (_) async => Uint8List(0),
        prepare: () => preparing.future,
        write: (_, _) async {
          writes++;
        },
      );
      final target = (await picker.chooseDestination())!;
      final operation = target.write(Uint8List.fromList([1]), () => current);
      current = false;
      preparing.complete();
      await expectLater(operation, throwsStateError);
      expect(writes, 0);
      await expectLater(
        target.write(Uint8List.fromList([1]), () => true),
        throwsStateError,
      );
    },
  );

  test("source checks owner after selection and bounds bytes", () async {
    final picked = Completer<String?>();
    var reads = 0;
    var current = true;
    final picker = WindowsBeamNotePicker.testing(
      selectDestination: () async => null,
      selectSource: () => picked.future,
      read: (_) async {
        reads++;
        return Uint8List(beamNoteMaxPackageBytes + 1);
      },
      write: (_, _) async {},
    );
    final future = picker.chooseSource(() => current);
    current = false;
    picked.complete("chosen");
    await expectLater(future, throwsStateError);
    expect(reads, 0);
    current = true;
    await expectLater(picker.chooseSource(() => current), throwsStateError);
  });

  test("discard, cancellation, and invalid bytes do not write", () async {
    var writes = 0;
    final picker = WindowsBeamNotePicker.testing(
      selectDestination: () async => "chosen",
      selectSource: () async => null,
      read: (_) async => Uint8List(0),
      write: (_, _) async {
        writes++;
      },
    );
    expect(await picker.chooseSource(() => true), isNull);
    final target = (await picker.chooseDestination())!;
    await target.discard();
    await expectLater(
      target.write(Uint8List.fromList([1]), () => true),
      throwsStateError,
    );
    final other = (await picker.chooseDestination())!;
    await expectLater(other.write(Uint8List(0), () => true), throwsStateError);
    expect(writes, 0);
  });
  test(
    'write failure retires grant and source returns an owned copy',
    () async {
      final input = Uint8List.fromList([4, 5]);
      final picker = WindowsBeamNotePicker.testing(
        selectDestination: () async => 'chosen',
        selectSource: () async => 'source',
        read: (_) async => input,
        write: (_, _) async => throw StateError('sensitive path'),
      );
      final result = (await picker.chooseSource(() => true))!;
      input[0] = 9;
      expect(result, [4, 5]);
      final target = (await picker.chooseDestination())!;
      await expectLater(
        target.write(Uint8List.fromList([1]), () => true),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            isNot(contains('sensitive')),
          ),
        ),
      );
      await expectLater(
        target.write(Uint8List.fromList([1]), () => true),
        throwsStateError,
      );
    },
  );
  test('Windows paths reject ambiguous and remote spellings before IO', () {
    for (final name in [
      r'\\server\share\a.beam',
      r'C:\dir\..\x.beam',
      r'C:\dir\NUL .beam',
      r'C:\dir\COM¹.beam',
      r'C:\dir\a.beam:stream',
      r'C:\dir\bad. ',
      r'\\?\C:\dir\x.beam',
    ]) {
      expect(
        () => validateWindowsBeamPath(name),
        throwsStateError,
        reason: name,
      );
    }
    expect(() => validateWindowsBeamPath(r'C:\x.beam'), returnsNormally);
    expect(
      () => validateWindowsBeamPath(r'C:\dir\my note.beam'),
      returnsNormally,
    );
  });
}
