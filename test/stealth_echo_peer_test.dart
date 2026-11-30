import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:conest/src/relay_v2/borrowed_tls.dart';
import 'package:conest/src/relay_v2/session.dart';
import 'package:conest/src/relay_v2/websocket_channel.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

import 'support/stealth_echo_peer.dart';

void main() {
  for (final layer in ['plain', 'wss', 'borrowed']) {
    test('the isolated $layer peer preserves echo bytes', () async {
      final peer = await StealthEchoPeer.start(layer);
      addTearDown(peer.close);
      final pem = File(
        'test/fixtures/relay_v2/tls/cert.pem',
      ).readAsStringSync();
      final der = base64Decode(
        pem
            .split('\n')
            .where((line) => !line.startsWith('-----'))
            .join()
            .trim(),
      );
      Future<RelayByteChannel> connect() => switch (layer) {
        'plain' => SocketRelayChannel.connect('127.0.0.1', peer.port),
        'wss' => WebSocketRelayChannel.connect(
          host: '127.0.0.1',
          port: peer.port,
          path: '/bench',
          pinnedCertSha256: crypto.sha256.convert(der).bytes,
        ),
        _ => BorrowedTlsChannel.connect(
          host: '127.0.0.1',
          port: peer.port,
          sni: 'localhost',
          relayIdentity: peer.identityPublic!,
          onBadCertificate: (_) => true,
        ),
      };
      // The benchmark opens then destroys ready channels before its transfer.
      final warmup = await connect();
      warmup.destroy();
      final channel = await connect();
      addTearDown(channel.destroy);
      final data = Uint8List.fromList(
        List<int>.generate(16384, (i) => i % 251),
      );
      final echoed = BytesBuilder();
      final done = Completer<void>();
      final subscription = channel.input.listen((chunk) {
        echoed.add(chunk);
        if (echoed.length >= data.length && !done.isCompleted) done.complete();
      }, onError: done.completeError);
      addTearDown(subscription.cancel);
      channel.add(data);
      await channel.flush();
      await done.future.timeout(const Duration(seconds: 10));
      final expected = layer == 'borrowed'
          ? [...data.sublist(0, 8192).reversed, ...data.sublist(8192).reversed]
          : data;
      expect(echoed.takeBytes(), expected);
    });
  }
}
