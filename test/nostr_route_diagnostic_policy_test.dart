import 'package:conest/src/nostr/route_diagnostics.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const allowedOptIns = {'debug/debug', 'profile/debug'};
  for (final mode in ['debug', 'profile', 'release']) {
    for (final channel in ['debug', 'stable', 'nightly', 'canary']) {
      for (final requested in [false, true]) {
        test('$mode/$channel requested=$requested', () {
          expect(
            nostrRouteDiagnosticsAllowed(
              requested: requested,
              debugChannel: channel == 'debug',
              releaseMode: mode == 'release',
            ),
            requested && allowedOptIns.contains('$mode/$channel'),
          );
        });
      }
    }
  }
}
