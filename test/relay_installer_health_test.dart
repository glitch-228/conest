import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:conest/src/relay_client.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

/// In-memory line protocol only. No listener, DNS or real connection.
class _HealthSocket extends Fake implements Socket {
  _HealthSocket(this.keyPair, this.identity);

  final SimpleKeyPair keyPair;
  final String identity;
  late final Map<String, dynamic> request;
  late final Uint8List response;
  bool closed = false;

  @override
  void writeln([Object? object = '']) {
    request = jsonDecode(object as String) as Map<String, dynamic>;
    expect(request['action'], 'health');
    expect(request['sig_mode'], 'detached');
  }

  @override
  Future<void> flush() async {
    final expires = DateTime.now()
        .add(const Duration(hours: 1))
        .millisecondsSinceEpoch;
    final hash = List<int>.filled(32, 7);
    final host = utf8.encode('hidden.invalid');
    final certSignature = await Ed25519().sign([
      ...utf8.encode('conest-relay-tls-cert-v2'),
      0,
      host.length,
      ...host,
      ...(ByteData(8)..setUint64(0, expires)).buffer.asUint8List(),
      ...hash,
    ], keyPair: keyPair);
    final body = jsonEncode({
      'ok': true,
      'stats': {
        'relay_id': 'test-id',
        'identity_public_key': identity,
        'v2': {
          'policy': {'registration': 'invite'},
          'tls_cert': {
            'host': 'hidden.invalid',
            'expires': expires,
            'sha256': base64Encode(hash),
            'sig': base64Encode(certSignature.bytes),
          },
        },
      },
    });
    final signature = await Ed25519().sign([
      ...utf8.encode('health'),
      ...base64Decode(request['nonce'] as String),
      ...utf8.encode(body),
    ], keyPair: keyPair);
    response = utf8.encode(
      '${jsonEncode({'sig_v': 2, 'body': body, 'nonce_echo': request['nonce'], 'signature': base64Encode(signature.bytes)})}\n',
    );
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream.value(response).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  const host = 'installer.invalid';
  const port = 7667;
  late SimpleKeyPair keyPair;
  late String identity;
  setUp(() async {
    keyPair = await Ed25519().newKeyPair();
    identity = base64Encode((await keyPair.extractPublicKey()).bytes);
  });
  tearDown(RelayClient.resetSessionsForTesting);

  Future<void> inspect({void Function(void Function())? stage}) async {
    final socket = _HealthSocket(keyPair, identity);
    final info = await IOOverrides.runZoned(
      () => const RelayClient().inspectHealth(
        host: host,
        port: port,
        expectedIdentityPublicKeyBase64: identity,
        stageHealth: stage,
      ),
      socketConnect:
          (
            remote,
            requestedPort, {
            sourceAddress,
            sourcePort = 0,
            timeout,
          }) async {
            expect(remote, host);
            expect(requestedPort, port);
            return socket;
          },
    );
    expect(socket.closed, isTrue);
    expect(info.signatureVerified, isTrue);
    expect(info.identityPublicKeyBase64, identity);
    expect(info.relayInstanceId, 'test-id');
  }

  test('signed health is staged until installer admission', () async {
    final staged = <void Function()>[];
    await inspect(stage: staged.add);
    expect(RelayClient.sessionInfoFor(host, port), isNull);
    expect(staged, hasLength(2));
    expect(RelayClient.debugHasTlsCert(identity, 'hidden.invalid'), isFalse);
    for (final publish in staged) {
      publish();
    }
    expect(RelayClient.debugHasTlsCert(identity, 'hidden.invalid'), isTrue);
    expect(
      RelayClient.sessionInfoFor(host, port)?.identityPublicKeyBase64,
      identity,
    );
    expect(RelayClient.sessionInfoFor(host, port)?.registration, 'invite');
  });

  test(
    'ordinary health learns immediately and stale hints cannot replace it',
    () async {
      final staged = <void Function()>[];
      await inspect(stage: staged.add);
      await inspect();
      final live = RelayClient.sessionInfoFor(host, port);
      expect(live?.identityPublicKeyBase64, identity);
      expect(RelayClient.debugHasTlsCert(identity, 'hidden.invalid'), isTrue);
      for (final publish in staged) {
        publish();
      }
      expect(RelayClient.sessionInfoFor(host, port), same(live));
    },
  );
}
