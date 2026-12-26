import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:conest/src/crypto_service.dart';
import 'package:conest/src/isolated_lab_pairing.dart';
import 'package:conest/src/models.dart';
import 'package:conest/src/relay_client.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

final _roles = IsolatedLabOrder.normal.roles;

Future<IdentityRecord> _identity(String role) async {
  final signing = await (await Ed25519().newKeyPair()).extract();
  final encryption = await (await X25519().newKeyPair()).extract();
  final hex = signing.publicKey.bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  final id = hex.substring(0, 20);
  return IdentityRecord.fromJson({
    'accountId': 'acc-$id',
    'deviceId': 'dev-$id',
    'displayName': role,
    'pairingNonce': 'pairnonce-$id',
    'createdAt': DateTime.now().toUtc().toIso8601String(),
    'relayModeEnabled': false,
    'autoUseContactRelays': false,
    'safetyNumber': '',
    'publicKeyBase64': base64Encode(encryption.publicKey.bytes),
    'privateKeyBase64': base64Encode(encryption.bytes),
    'signingPublicKeyBase64': base64Encode(signing.publicKey.bytes),
    'signingPrivateKeyBase64': base64Encode(signing.bytes),
    'irohEndpointId': hex,
  });
}

Future<String> _code(IdentityRecord me, List<PeerEndpoint> routes) async {
  final invite = ContactInvite(
    version: 6,
    accountId: me.accountId,
    deviceId: me.deviceId,
    displayName: me.displayName,
    bio: '',
    relayCapable: false,
    routeHints: routes,
    capabilities: const [
      TransportKind.lan,
      TransportKind.iroh,
      TransportKind.conestRelay,
      TransportKind.optical,
    ],
    pairingNonce: me.pairingNonce,
    pairingEpochMs: me.pairingEpochMs,
    publicKeyBase64: me.publicKeyBase64,
    signingPublicKeyBase64: me.signingPublicKeyBase64,
    irohEndpointId: me.irohEndpointId,
  );
  final crypto = CryptoService(identityProvider: () => me);
  return invite
      .copyWithSignature(await crypto.signContactInvite(invite))
      .encodePayload();
}

void main() {
  const enabled =
      bool.fromEnvironment('CONEST_ISOLATED_LAB') &&
      bool.fromEnvironment('CONEST_ISOLATED_RELAY_CONTACTS');
  if (!enabled) {
    test(
      'requires both explicit build switches before touching a profile',
      () async {
        var reads = 0;
        await expectLater(
          IsolatedRelayContacts.open(
            host: InternetAddress.loopbackIPv4.address,
            port: defaultRelayPort,
            pin: base64Encode(
              (await (await Ed25519().newKeyPair()).extractPublicKey()).bytes,
            ),
            pinnedRoster: {for (final role in _roles) role: ''},
            peerRole: _roles.first,
            current: () {
              reads++;
              return null;
            },
          ),
          throwsStateError,
        );
        expect(reads, 0);
      },
    );
    return;
  }

  final first = _roles.first;
  final other = _roles.last;
  late ServerSocket server;
  late String pin;
  late PeerEndpoint target;
  late Map<String, IdentityRecord> profiles;
  late Map<String, String> codes;
  late List<String> actions;
  late Map<String, dynamic> mail;
  final leases = <String, String>{};
  const consume = bool.fromEnvironment('CONEST_ISOLATED_RELAY_CONSUME');
  late SimpleKeyPair key;
  late SimpleKeyPair replacement;
  String? fault;

  setUp(() async {
    fault = null;
    key = await Ed25519().newKeyPair();
    replacement = await Ed25519().newKeyPair();
    pin = base64Encode((await key.extractPublicKey()).bytes);
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    target = PeerEndpoint(
      kind: PeerRouteKind.relay,
      host: server.address.address,
      port: server.port,
    );
    profiles = {for (final role in _roles) role: await _identity(role)};
    codes = {
      for (final role in _roles) role: await _code(profiles[role]!, [target]),
    };
    actions = [];
    mail = {};
    leases.clear();
    server.listen((socket) async {
      final lines = utf8.decoder.bind(socket).transform(const LineSplitter());
      final line = await lines.cast<String?>().firstWhere(
        (_) => true,
        orElse: () => null,
      );
      if (line == null) {
        socket.destroy();
        return;
      }
      final request = jsonDecode(line) as Map<String, dynamic>;
      final action = request['action'] as String;
      actions.add(action);
      expect(
        request.containsKey('token') || request.containsKey('auth'),
        isFalse,
      );
      final recipient = request['recipient_device_id'] as String?;
      final body = <String, dynamic>{
        'ok': true,
        'stored': false,
        'messages': [],
      };
      if (action == 'health') {
        body['stats'] = {
          'identity_public_key': fault == 'changed announcement'
              ? base64Encode((await replacement.extractPublicKey()).bytes)
              : pin,
        };
      } else if (action == 'store') {
        mail[recipient!] = request['envelope'];
        body['stored'] = true;
      } else if (action == 'fetch_leased') {
        expect(request['limit'], 1);
        expect(request['lease_ms'], 60000);
        body['messages'] = [mail[recipient]];
        if (fault == 'multiple') {
          body['messages'] = [mail[recipient], mail[recipient]];
        }
        if (fault == 'unbound') {
          body['messages'] = [
            {...mail[recipient] as Map, 'unknown': true},
          ];
        }
        if (fault != 'missing lease') {
          final random = Random.secure();
          final id = fault == 'invalid lease'
              ? '!' * 24
              : base64Encode(List.generate(18, (_) => random.nextInt(256)));
          leases[recipient!] = id;
          body['lease_id'] = id;
        }
        if (fault == 'unsupported') {
          body['ok'] = false;
          body['error'] = 'unknown action';
        }
      } else if (action == 'ack_lease' && consume) {
        expect(request.keys.toSet(), {
          'action',
          'recipient_device_id',
          'lease_id',
          'nonce',
          'sig_mode',
        });
        if (leases[recipient] == request['lease_id']) {
          leases.remove(recipient);
          mail.remove(recipient);
        }
      } else {
        fail('Unexpected relay action.');
      }
      final raw = jsonEncode(body);
      final sig = await Ed25519().sign([
        ...utf8.encode(action),
        ...base64Decode(request['nonce'] as String),
        ...utf8.encode(raw),
      ], keyPair: fault == 'wrong signer' ? replacement : key);
      socket.writeln(
        jsonEncode({
          'sig_v': 2,
          'body': raw,
          'nonce_echo': fault == 'wrong nonce' ? 'other' : request['nonce'],
          if (fault != 'unsigned') 'signature': base64Encode(sig.bytes),
        }),
      );
      await socket.flush();
      await socket.close();
    });
  });
  Future<IsolatedRelayContacts> open(
    String me,
    String peer, {
    String? host,
    String? expectedPin,
    Map<String, String>? roster,
  }) => IsolatedRelayContacts.open(
    host: host ?? target.host,
    port: target.port,
    pin: expectedPin ?? pin,
    pinnedRoster: roster ?? codes,
    peerRole: peer,
    current: () => profiles[me],
  );

  test('two authenticated updates use only the pinned TCP relay', () async {
    final a = await open(first, other);
    final b = await open(other, first);
    await a.send();
    expect(mail.values.single['payloadBase64'], isNull);
    expect(jsonEncode(mail).contains(codes[first]!), isFalse);
    await b.verifyLeasedUpdate();
    await b.send();
    await a.verifyLeasedUpdate();
    await expectLater(a.send(), throwsStateError);
    await expectLater(b.verifyLeasedUpdate(), throwsStateError);
    expect(actions, [
      'health',
      'health',
      'store',
      'fetch_leased',
      'store',
      'fetch_leased',
    ]);
    expect(RelayClient.sessionInfoFor(target.host, target.port), isNull);
  });

  Future<(IsolatedRelayContacts, IsolatedRelayContacts)> roundTrip() async {
    final sender = await open(first, other);
    final receiver = await open(other, first);
    await sender.send();
    await receiver.verifyLeasedUpdate();
    expect(actions, ['health', 'health', 'store', 'fetch_leased']);
    expect(mail, hasLength(1));
    return (sender, receiver);
  }

  if (!consume) {
    test('verified even on loopback does not opt in to consumption', () async {
      final (sender, receiver) = await roundTrip();
      await expectLater(
        receiver.consumeLoopbackUpdate(sender),
        throwsStateError,
      );
      expect(actions, isNot(contains('ack_lease')));
      expect(mail, hasLength(1));
    });
  } else {
    test(
      'only explicit consume deletes the exact verified synthetic row once',
      () async {
        final (sender, receiver) = await roundTrip();
        final unrelated = profiles[_roles[1]]!.deviceId;
        mail[unrelated] = {};
        leases[unrelated] = leases.values.single;
        final consumed = receiver.consumeLoopbackUpdate(sender);
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        await consumed;
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        expect(actions.where((entry) => entry == 'ack_lease'), hasLength(1));
        expect(mail.keys.single == unrelated, isTrue);
        expect(leases.keys.single == unrelated, isTrue);
      },
    );

    test(
      'a replaced lease cannot be removed by the old acknowledgement',
      () async {
        final (sender, receiver) = await roundTrip();
        leases[profiles[other]!.deviceId] = base64Encode(List.filled(18, 0));
        await receiver.consumeLoopbackUpdate(sender);
        expect(actions.last, 'ack_lease');
        expect(mail, hasLength(1));
        expect(leases, hasLength(1));
      },
    );

    test(
      'an unsigned acknowledgement is ambiguous and never retried',
      () async {
        final (sender, receiver) = await roundTrip();
        fault = 'unsigned';
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        expect(actions.where((entry) => entry == 'ack_lease'), hasLength(1));
      },
    );

    test(
      'rejects another authenticated send of the same signed invite',
      () async {
        final (_, receiver) = await roundTrip();
        final otherSender = await open(first, other);
        await otherSender.send();
        await expectLater(
          receiver.consumeLoopbackUpdate(otherSender),
          throwsStateError,
        );
        expect(actions, isNot(contains('ack_lease')));
      },
    );

    for (final role in [first, other]) {
      test('profile switch during connect stops the write for $role', () async {
        final (sender, receiver) = await roundTrip();
        final pending = receiver.consumeLoopbackUpdate(sender);
        profiles.remove(role);
        await expectLater(pending, throwsStateError);
        expect(actions, isNot(contains('ack_lease')));
        expect(mail, hasLength(1));
      });
    }

    test('an older synthetic profile is ineligible for consumption', () async {
      final old = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
      final profile = IdentityRecord.fromJson({
        ...profiles[first]!.toJson(),
        'createdAt': old.toIso8601String(),
        'pairingEpochMs': old.millisecondsSinceEpoch,
      });
      profiles[first] = profile;
      codes[first] = await _code(profile, [target]);
      final (sender, receiver) = await roundTrip();
      await expectLater(
        receiver.consumeLoopbackUpdate(sender),
        throwsStateError,
      );
      expect(actions, isNot(contains('ack_lease')));
      expect(mail, hasLength(1));
    });

    test('a stale observation never attempts an acknowledgement', () async {
      final (sender, receiver) = await roundTrip();
      await Future<void>.delayed(const Duration(seconds: 5));
      await expectLater(
        receiver.consumeLoopbackUpdate(sender),
        throwsStateError,
      );
      expect(actions, isNot(contains('ack_lease')));
      expect(mail, hasLength(1));
    });

    test('ambiguous and malformed leases cannot be acknowledged', () async {
      for (final bad in [
        'invalid lease',
        'missing lease',
        'unbound',
        'multiple',
        'wrong signer',
      ]) {
        final sender = await open(first, other);
        final receiver = await open(other, first);
        await sender.send();
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        fault = bad;
        await expectLater(receiver.verifyLeasedUpdate(), throwsStateError);
        await expectLater(
          receiver.consumeLoopbackUpdate(sender),
          throwsStateError,
        );
        fault = null;
      }
      expect(actions, isNot(contains('ack_lease')));
    });
  }

  test(
    'rejects alternate addresses, protocols and rosters before connecting',
    () async {
      for (final route in [
        PeerEndpoint(
          kind: PeerRouteKind.relay,
          host: target.host,
          port: target.port - 1,
        ),
        PeerEndpoint(
          kind: PeerRouteKind.relay,
          host: 'other.invalid',
          port: target.port,
        ),
        PeerEndpoint(
          kind: PeerRouteKind.relay,
          host: target.host,
          port: target.port,
          protocol: PeerRouteProtocol.udp,
        ),
        PeerEndpoint(
          kind: PeerRouteKind.lan,
          host: target.host,
          port: target.port,
        ),
      ]) {
        for (final routes in [
          [route],
          [target, route],
        ]) {
          final code = await _code(profiles[other]!, routes);
          await expectLater(
            open(first, other, roster: {...codes, other: code}),
            throwsStateError,
          );
        }
      }
      await expectLater(
        open(first, other, host: 'localhost'),
        throwsStateError,
      );
      await expectLater(open(first, other, expectedPin: ''), throwsStateError);
      await expectLater(
        open(first, other, roster: {...codes, other: codes[first]!}),
        throwsStateError,
      );
      await expectLater(open(first, first), throwsStateError);
      profiles[first] = await _identity(first);
      await expectLater(open(first, other), throwsStateError);
      expect(actions, isEmpty);
    },
  );

  test('pinned health rejects identity and nonce changes', () async {
    for (final value in [
      'changed announcement',
      'wrong nonce',
      'wrong signer',
      'unsigned',
    ]) {
      fault = value;
      await expectLater(open(first, other), throwsStateError);
    }
    expect(actions, List.filled(4, 'health'));
  });

  test(
    'each subsequent reply is pinned and a failed channel stays closed',
    () async {
      final a = await open(first, other);
      final b = await open(other, first);
      fault = 'wrong signer';
      await expectLater(a.send(), throwsStateError);
      await expectLater(a.verifyLeasedUpdate(), throwsStateError);
      fault = 'unsigned';
      await expectLater(b.verifyLeasedUpdate(), throwsStateError);
      expect(actions, ['health', 'health', 'store', 'fetch_leased']);
    },
  );

  test('a locked profile prevents further requests', () async {
    final a = await open(first, other);
    profiles.remove(first);
    await expectLater(a.send(), throwsStateError);
    expect(actions, ['health']);
  });

  test(
    'no fallback or acknowledgement for unsupported or incomplete leases',
    () async {
      await (await open(first, other)).send();
      for (final value in ['unsupported', 'missing lease']) {
        final b = await open(other, first);
        fault = value;
        await expectLater(b.verifyLeasedUpdate(), throwsStateError);
      }
      expect(actions, [
        'health',
        'store',
        'health',
        'fetch_leased',
        'health',
        'fetch_leased',
      ]);
    },
  );

  test(
    'the original roster remains pinned after a signed profile change',
    () async {
      final receiver = await open(other, first);
      final changed = profiles[first]!.copyWith(
        pairingNonce: 'pairnonce-${'b' * 20}',
      );
      profiles[first] = changed;
      codes[first] = await _code(changed, [target]);
      await (await open(first, other)).send();
      await expectLater(receiver.verifyLeasedUpdate(), throwsStateError);
      expect(actions, ['health', 'health', 'store', 'fetch_leased']);
    },
  );

  test(
    'a relay signature alone cannot authorize a different peer or payload',
    () async {
      await (await open(first, other)).send();
      final message = mail.values.single as Map<String, dynamic>;
      final recipient = profiles[other]!.deviceId;
      for (final fields in [
        {'senderDeviceId': profiles[_roles[1]]!.deviceId},
        {'recipientDeviceId': profiles[first]!.deviceId},
        {'kind': 'attachment_offer'},
        {'messageId': 'xchg-${'a' * 20}'},
        {'protocolVersion': 1},
      ]) {
        mail[recipient] = {...message, ...fields};
        await expectLater(
          (await open(other, first)).verifyLeasedUpdate(),
          throwsStateError,
        );
      }
      mail[recipient] = message;
      final changedPeer = await _identity(first);
      final channel = await open(
        other,
        first,
        roster: {
          ...codes,
          first: await _code(changedPeer, [target]),
        },
      );
      await expectLater(channel.verifyLeasedUpdate(), throwsStateError);
      expect(actions.where((s) => s == 'fetch_leased'), hasLength(6));
    },
  );
}
