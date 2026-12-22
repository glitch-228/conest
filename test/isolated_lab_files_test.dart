import 'package:conest/src/isolated_lab_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const keys = {'a': 'first', 'b': 'second'};
  const mib = 1024 * 1024;

  test('only an isolated file phase with two distinct peers gets a grant', () {
    for (final phase in ['messages', 'calls', 'contacts', 'routes', 'all']) {
      expect(IsolatedLabFiles.afterPairing(phase, keys), isNull);
    }
    for (final peers in [
      {'a': 'first'},
      {'a': 'first', 'b': 'first'},
      {'a': '', 'b': 'second'},
      {...keys, 'c': 'third'},
    ]) {
      expect(IsolatedLabFiles.afterPairing('files', peers), isNull);
    }
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) {
      expect(IsolatedLabFiles.afterPairing('files', keys), isNull);
      expect(IsolatedLabFiles.afterPairing('burst', keys), isNull);
    }
  });

  if (const bool.fromEnvironment('CONEST_ISOLATED_LAB')) {
    test('only exact fixtures from approved peers, once per size and peer', () {
      for (final phase in ['files', 'burst']) {
        final grant = IsolatedLabFiles.afterPairing(phase, keys)!;
        final size = phase == 'files' ? 8 * mib : 50 * mib;
        bool take({
          String id = 'a',
          String? key = 'first',
          String? name,
          String mime = 'application/octet-stream',
          int? bytes,
        }) => grant.take(
          deviceId: id,
          signingKey: key,
          fileName: name ?? 'lab-${bytes ?? size}.bin',
          mimeType: mime,
          bytes: bytes ?? size,
        );
        expect(take(id: 'c'), isFalse);
        expect(take(key: null), isFalse);
        expect(take(key: 'second'), isFalse);
        expect(take(name: 'ordinary.bin'), isFalse);
        expect(take(mime: 'image/png'), isFalse);
        expect(take(bytes: phase == 'files' ? 50 * mib : 8 * mib), isFalse);
        expect(take(), isTrue);
        expect(take(), isFalse);
        expect(take(id: 'b', key: 'second'), isTrue);
        expect(take(bytes: mib), isTrue);
      }
    });
  }
}
