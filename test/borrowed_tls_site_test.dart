import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/borrowed_tls_site.dart';

void main() {
  test(
    'the borrowed site accepts TLS after a TCP reachability check',
    () async {
      final site = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChain('test/fixtures/relay_v2/tls/cert.pem')
          ..usePrivateKey('test/fixtures/relay_v2/tls/key.pem'),
      );
      addTearDown(site.close);
      final aborted = Completer<void>();
      final received = Completer<List<int>>();
      site.listen(
        (socket) {
          addTearDown(socket.destroy);
          socket.listen((bytes) {
            received.complete(bytes);
            socket.add(bytes);
          });
        },
        onError: (Object error, StackTrace stack) {
          handleBorrowedSiteAcceptError(error, stack);
          aborted.complete();
        },
      );

      // Match the relay's site_note TCP-only reachability check.
      final probe = await Socket.connect('127.0.0.1', site.port);
      probe.destroy();
      await aborted.future.timeout(const Duration(seconds: 5));

      final client = await SecureSocket.connect(
        '127.0.0.1',
        site.port,
        context: SecurityContext(withTrustedRoots: false)
          ..setTrustedCertificates('test/fixtures/relay_v2/tls/ca.pem'),
      );
      addTearDown(client.destroy);
      final echoed = client.first;
      client.add([1, 2, 3, 4]);
      expect(await received.future.timeout(const Duration(seconds: 5)), [
        1,
        2,
        3,
        4,
      ]);
      expect(await echoed.timeout(const Duration(seconds: 5)), [1, 2, 3, 4]);
    },
  );

  test('the borrowed site exposes other accept errors', () {
    final errors = <Object>[
      HandshakeException('certificate failure'),
      const SocketException('listener failure'),
      StateError('fixture failure'),
    ];
    for (final error in errors) {
      expect(
        () => handleBorrowedSiteAcceptError(error, StackTrace.current),
        throwsA(same(error)),
      );
    }
  });
}
