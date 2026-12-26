import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:conest/src/crypto_service.dart';
import 'package:conest/src/debug_auto_run.dart';
import 'package:conest/src/isolated_contact_markers.dart';
import 'package:conest/src/isolated_lab_pairing.dart';
import 'package:conest/src/isolated_lab_timing.dart';
import 'package:conest/src/models.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

const _android = 'lab-android';
const _linux = 'lab-linux';
const _windows = 'lab-windows';
const _roles = [_android, _linux, _windows];
const _routes = [
  PeerEndpoint(kind: PeerRouteKind.lan, host: '10.0.0.8', port: 4000),
  PeerEndpoint(
    kind: PeerRouteKind.lan,
    host: 'fd00::8',
    protocol: PeerRouteProtocol.udp,
    port: 4000,
  ),
];

List<String> _args(String name, String order, bool owner) => [
  '--debug-name=$name',
  '--debug-run=files',
  '--debug-isolated-order=$order',
  '--debug-approve',
  '--debug-only-transport=lan',
  '--debug-power=balanced',
  '--debug-receipt-diagnostics',
  '--debug-serve=300',
  '--debug-wait=15',
  '--debug-linger=120',
  '--debug-deadline=960',
  '--debug-expect-contacts=2',
  if (owner) '--debug-group=lab-all' else '--debug-expect-group=lab-all',
  if (name != _android) '--debug-exit',
];

Future<IdentityRecord> _identity(String name) async {
  final signing = await (await Ed25519().newKeyPair()).extract();
  final encryption = await (await X25519().newKeyPair()).extract();
  final id = (_roles.indexOf(name) + 1).toString().padLeft(20, '0');
  return IdentityRecord.fromJson({
    'accountId': 'acc-$id',
    'deviceId': 'dev-$id',
    'displayName': name,
    'pairingNonce': 'pairnonce-$id',
    'createdAt': DateTime.utc(2026).toIso8601String(),
    'safetyNumber': '',
    'publicKeyBase64': base64Encode(encryption.publicKey.bytes),
    'privateKeyBase64': base64Encode(encryption.bytes),
    'signingPublicKeyBase64': base64Encode(signing.publicKey.bytes),
    'signingPrivateKeyBase64': base64Encode(signing.bytes),
    'irohEndpointId': signing.publicKey.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join(),
  });
}

Future<ContactInvite> _invite(
  IdentityRecord me, [
  Map<String, String> changes = const {},
  List<PeerEndpoint> routes = _routes,
]) async {
  final invite = ContactInvite(
    version: 6,
    accountId: me.accountId,
    deviceId: changes['deviceId'] ?? me.deviceId,
    displayName: changes['displayName'] ?? me.displayName,
    bio: '',
    relayCapable: changes['relayCapable'] == '1',
    routeHints: routes,
    capabilities: const [
      TransportKind.lan,
      TransportKind.iroh,
      TransportKind.conestRelay,
      TransportKind.optical,
    ],
    pairingNonce: changes['pairingNonce'] ?? me.pairingNonce,
    pairingEpochMs: me.pairingEpochMs,
    publicKeyBase64: changes['publicKeyBase64'] ?? me.publicKeyBase64,
    signingPublicKeyBase64: me.signingPublicKeyBase64,
    irohEndpointId: me.irohEndpointId,
  );
  final signer = CryptoService(identityProvider: () => me);
  return invite.copyWithSignature(await signer.signContactInvite(invite));
}

// Exercise the signed wire form even for an empty or unknown extension,
// which the ordinary invite encoder omits when no known hints are present.
Future<String> _extended(
  IdentityRecord me,
  ContactInvite invite, [
  String hints = '',
]) async {
  final signer = CryptoService(identityProvider: () => me);
  final code = 'ci7|${invite.encodeCompatiblePayload().substring(4)}|$hints|';
  return '$code${await signer.signCarrierHints(ContactInvite.decodePayload(code))}';
}

void main() {
  const isolated = bool.fromEnvironment('CONEST_ISOLATED_LAB');
  final standard = _args(_windows, 'normal', true);

  test('existing runs retain the implicit device ordering', () {
    final args = standard
        .where((arg) => !arg.contains('isolated-order'))
        .toList();
    final request = DebugRunRequest.fromArgs(args)!;
    expect(request.isolatedOrder, isNull);
    expect(request.group, 'lab-all');
    expect(request.expectContacts, 2);
    expect(request.serve, const Duration(seconds: 300));
  });

  test('ambiguous orders, mixed roles and invalid options fail closed', () {
    for (final args in [
      _args(_windows, 'reverse', true),
      _args(_android, 'normal', true),
      _args(_linux, 'reverse', true),
      _args('other', 'reverse', false),
      _args(_windows, '', true),
      _args(_windows, 'other', true),
      [...standard, '--debug-isolated-order=normal'],
      [...standard, '--debug-expect-group=lab-all'],
      [...standard, '--debug-carriers=nostr'],
      [...standard, '--debug-no-reserve'],
      [...standard, '--debug-accept-invite=code'],
      [...standard, '--debug-report=/tmp/report'],
      [...standard, '--debug-only-transport=iroh'],
      [...standard, '--debug-run=burst'],
      for (final (old, next) in [
        ('isolated-order=normal', 'isolated-order'),
        ('run=files', 'run=serve'),
        ('run=files', 'run=all'),
        ('wait=15', 'wait=-1'),
        ('deadline=960', 'deadline=0'),
        ('expect-contacts=2', 'expect-contacts=1'),
        ('transport=lan', 'transport=iroh'),
        ('approve', 'other'),
      ])
        [for (final arg in standard) arg.replaceFirst(old, next)],
    ]) {
      expect(DebugRunRequest.fromArgs(args), isNull, reason: '$args');
    }
  });

  final identities = <String, IdentityRecord>{};
  final invites = <String, ContactInvite>{};
  final extended = <String, String>{};
  setUpAll(() async {
    for (final role in _roles) {
      final identity = identities[role] = await _identity(role);
      invites[role] = await _invite(identity);
      extended[role] = await _extended(identity, invites[role]!);
    }
  });

  String code(String role) => invites[role]!.encodePayload();
  if (!isolated) {
    test('an ordinary build refuses the switch and signed fixture', () async {
      expect(IsolatedContactMarkers.start(null, [], {}), isNull);
      expect(DebugRunRequest.fromArgs(standard), isNull);
      await expectLater(
        IsolatedLabPairing.verify(
          IsolatedLabOrder.normal,
          identities[_windows]!,
          [code(_android), code(_linux)],
        ),
        throwsStateError,
      );
    });
    return;
  }

  ContactRecord contact(String name, IdentityRecord me) {
    final invite = invites[name]!;
    return ContactRecord(
      accountId: invite.accountId,
      deviceId: invite.deviceId,
      displayName: name,
      alias: name == _android ? 'lab-1' : name,
      bio: '',
      relayCapable: false,
      routeHints: const [],
      publicKeyBase64: invite.publicKeyBase64,
      signingPublicKeyBase64: invite.signingPublicKeyBase64,
      irohEndpointId: invite.irohEndpointId,
      pairingRequestId: 'original-$name',
      trustedAt: me.createdAt,
      transportIdentityVerifiedAt: me.createdAt,
      safetyNumber: '',
      pairingState: ContactPairingState.accepted,
    );
  }

  group('directional reporting', () {
    late File report;
    late IsolatedRunOutput output;
    late IsolatedLabTiming progress;
    setUp(() async {
      final dir = await Directory.systemTemp.createTemp('isolated-run-');
      addTearDown(() => dir.delete(recursive: true));
      report = File('${dir.path}/report.json');
      final request = DebugRunRequest.fromArgs([
        for (final arg in standard)
          arg.replaceFirst('run=files', 'run=contacts'),
      ])!;
      output = IsolatedRunOutput(request, 'test-build');
      progress = IsolatedLabTiming.start()!;
    });

    test('a rejected grant leaves the existing files untouched', () async {
      await report.writeAsString('existing');
      await expectLater(
        output.run(() async => throw StateError('unexpected grant')),
        throwsStateError,
      );
      expect(await report.readAsString(), 'existing');
    });

    test('a rejected group after go leaves a redacted failure', () async {
      final plan = await IsolatedLabPairing.verify(
        IsolatedLabOrder.normal,
        identities[_windows]!,
        [code(_android), code(_linux)],
      );
      final me = identities[_windows]!;
      final peers = [contact(_android, me), contact(_linux, me)];
      for (final peer in peers) {
        plan.record(
          ContactAdditionResult(
            contact: peer.copyWith(pairingState: ContactPairingState.queued),
            exchangeStatus: ContactExchangeStatus.pendingApproval,
          ),
        );
      }
      expect(plan.matchesPeers(me, peers), isTrue);
      progress.mark(IsolatedMilestone.granted);
      await expectLater(
        output.run(() async {
          output.granted(report.path, progress);
          expect(plan.matchesPeers(me, [peers.last]), isFalse);
          plan.recordGroup([]);
          return report.path;
        }),
        throwsStateError,
      );
      expect(jsonDecode(await report.readAsString()), {
        'name': _windows,
        'kind': 'contacts',
        'onlyTransport': 'lan',
        'build': 'test-build',
        'isolatedOffsetsMs': progress.offsetsMs,
        'steps': [
          {'step': 'isolated phase', 'ok': false, 'status': 'not-completed'},
        ],
      });
      expect(await File('${report.path}.tmp').exists(), isFalse);
    });

    test(
      'unwinding waits for the deadline publication and never replaces it',
      () async {
        final flush = Completer<void>();
        final original = StateError('peer withdrawn');
        var returned = false;
        final result = output
            .run(() async {
              output.granted(report.path, progress);
              unawaited(
                output.publish(() async {
                  await flush.future;
                  await report.writeAsString('deadline');
                }, deadline: true),
              );
              throw original;
            })
            .whenComplete(() => returned = true);
        final checked = expectLater(result, throwsA(same(original)));
        await Future<void>.delayed(Duration.zero);
        expect(returned, isFalse);
        expect(await report.exists(), isFalse);
        flush.complete();
        await checked;
        await output.publish(() async => fail('late publication'));
        expect(await report.readAsString(), 'deadline');
      },
    );

    test(
      'a failed deadline encoder still reports timeout without its error',
      () async {
        output.granted(report.path, progress);
        await expectLater(
          output.run(() async {
            await output.publish(
              () => throw StateError('private'),
              deadline: true,
            );
            return report.path;
          }),
          throwsStateError,
        );
        final text = await report.readAsString();
        expect(text, isNot(contains('private')));
        expect(jsonDecode(text)['deadlineReached'], isTrue);
      },
    );
  });

  test('contact done follows the re-added peer exactly once', () {
    final me = identities[_linux]!;
    final first = contact(_android, me);
    final second = contact(_windows, me);
    final original = [first, second];
    final approved = {
      for (final peer in original) peer.signingPublicKeyBase64!,
    };
    final markers = IsolatedContactMarkers.start(me, original, approved)!;
    const time = Duration(seconds: 1);
    ContactRecord? take(List<ContactRecord> peers) =>
        markers.take(me, peers, remaining: time);
    expect(take(original), isNull);
    final android = first.copyWith(pairingRequestId: 'renewed-a');
    final windows = second.copyWith(pairingRequestId: 'renewed-w');
    // At Linux's done step Windows has temporarily removed it.
    expect(take([android]), same(android));
    expect(take([android]), isNull);
    expect(markers.pending, isTrue);
    expect(markers.missingSteps, [
      {'step': 'done lab-windows', 'ok': false, 'status': 'not-completed'},
    ]);
    expect(take([android, second]), isNull);
    for (final other in [
      windows.copyWith(pendingVerification: true),
      windows.copyWith(pairingState: ContactPairingState.awaitingAcceptance),
      windows.copyWith(remoteRemovedAt: me.createdAt),
      windows.copyWith(clearPairingRequestId: true),
      windows.copyWith(publicKeyBase64: 'changed'),
      windows.copyWith(signingPublicKeyBase64: 'changed'),
      windows.copyWith(irohEndpointId: 'changed'),
      windows.copyWith(alias: 'changed'),
    ]) {
      expect(take([other, android]), isNull);
      expect(markers.restored(me, [android, other]), isFalse);
    }
    expect(take([contact(_linux, me), windows]), isNull);
    expect(take([windows, windows]), isNull);
    final returned = [windows, android];
    for (final owner in [
      null,
      me.copyWith(accountId: 'other'),
      identities[_android],
    ]) {
      expect(markers.take(owner, returned, remaining: time), isNull);
      expect(markers.restored(owner, returned), isFalse);
    }
    expect(markers.take(me, returned, remaining: Duration.zero), isNull);
    expect(markers.pending, isTrue);
    expect(take(returned), same(windows));
    expect(markers.pending, isFalse);
    expect(markers.restored(me, returned), isTrue);
    expect(markers.missingSteps, isEmpty);
    expect(take(returned.reversed.toList()), isNull);
    expect(take([windows.copyWith(pairingRequestId: 'newer')]), isNull);
  });

  test(
    'approver verifies both signed invites before approving anyone',
    () async {
      final me = identities[_android]!;
      final linux = identities[_linux]!;
      final win = code(_windows);
      for (final codes in [
        [win],
        [win, win],
        [win, code(_android)],
        [
          win,
          (await _invite(linux, {'displayName': _windows})).encodePayload(),
        ],
        [
          win,
          (await _invite(linux, {'deviceId': me.deviceId})).encodePayload(),
        ],
        [
          win,
          (await _invite(linux, {
            'publicKeyBase64': me.publicKeyBase64,
          })).encodePayload(),
        ],
        [
          win,
          invites[_linux]!
              .copyWithSignature(invites[_windows]!.signatureBase64!)
              .encodePayload(),
        ],
        [win, code(_linux), code(_android)],
      ]) {
        await expectLater(
          IsolatedLabPairing.verify(IsolatedLabOrder.normal, me, codes),
          throwsStateError,
        );
      }
    },
  );

  test('signed routes stay private LAN at roster and approval', () async {
    final me = identities[_android]!;
    final linux = identities[_linux]!;
    final verifier = CryptoService(identityProvider: () => me);
    final plan = await IsolatedLabPairing.verify(IsolatedLabOrder.normal, me, [
      code(_windows),
      code(_linux),
    ]);
    PendingContactRequest incoming(String payload) => PendingContactRequest(
      id: 'request',
      senderAccountId: linux.accountId,
      senderDeviceId: linux.deviceId,
      invitePayload: payload,
      receivedAt: me.createdAt,
    );
    expect(plan.mayApprove(incoming(code(_linux))), isTrue);
    for (final payload in [
      (await _invite(linux, {'relayCapable': '1'})).encodePayload(),
      (await _invite(linux, {}, [])).encodePayload(),
      for (final route in [
        for (final kind in [PeerRouteKind.relay, PeerRouteKind.directInternet])
          PeerEndpoint(kind: kind, host: '10.0.0.9', port: 4000),
        const PeerEndpoint(
          kind: PeerRouteKind.lan,
          host: '10.0.0.9',
          protocol: PeerRouteProtocol.https,
          port: 4000,
        ),
        for (final host in [
          'peer.invalid',
          '192.0.2.1',
          '127.0.0.1',
          '169.254.0.8',
          'fe80::8',
          'fd00::8%1',
          '172.32.0.8',
          '::1',
          '::',
          '2001:db8::8',
          '224.0.0.8',
        ])
          PeerEndpoint(kind: PeerRouteKind.lan, host: host, port: 4000),
      ])
        (await _invite(linux, {}, [..._routes, route])).encodePayload(),
      await _extended(linux, invites[_linux]!, 'nostr=fixture'),
      await _extended(linux, invites[_linux]!, 'future=fixture'),
    ]) {
      expect(
        await verifier.verifyContactInvite(
          ContactInvite.decodePayload(payload),
        ),
        isTrue,
      );
      await expectLater(
        IsolatedLabPairing.verify(IsolatedLabOrder.normal, me, [
          code(_windows),
          payload,
        ]),
        throwsStateError,
      );
      expect(plan.mayApprove(incoming(payload)), isFalse);
    }
  });

  for (final (order, roles) in [
    (IsolatedLabOrder.normal, [_android, _linux, _windows]),
    (IsolatedLabOrder.reverse, [_windows, _linux, _android]),
  ]) {
    for (final (index, name) in roles.indexed) {
      test(
        '${order.name} $name uses the correct initiators and owner in either roster order',
        () async {
          final args = _args(name, order.name, index == 2);
          final request = DebugRunRequest.fromExtra('args:${args.join(' ')}')!;
          expect(request.isolatedOrder, order);
          final me = identities[name]!;
          final peers = roles.where((n) => n != name).toList();
          final codes = peers.map(code).toList();
          final extendedCodes = [for (final peer in peers) extended[peer]!];
          Map<String, Object?>? expected;
          for (final input in [
            codes,
            codes.reversed.toList(),
            extendedCodes,
            extendedCodes.reversed.toList(),
          ]) {
            final plan = await IsolatedLabPairing.verify(order, me, input);
            expect(plan.invites, roles.take(index).map(code));
            expect(plan.signingKeys, hasLength(2));
            expect(plan.complete, isFalse);
            expect(plan.report['actualOwner'], isNull);
            final contacts = <ContactRecord>[];
            for (final peer in peers) {
              final invite = invites[peer]!;
              final initiated = roles.indexOf(peer) < index;
              final id = 'pair-${([peer, name]..sort()).join('-')}';
              PendingContactRequest pending(ContactInvite other) =>
                  PendingContactRequest(
                    id: id,
                    senderAccountId: invite.accountId,
                    senderDeviceId: invite.deviceId,
                    invitePayload: other.encodePayload(),
                    receivedAt: me.createdAt,
                  );
              final incoming = pending(invite);
              expect(plan.mayApprove(incoming), !initiated);
              expect(
                plan.mayApprove(
                  PendingContactRequest(
                    id: id,
                    senderAccountId: invite.accountId,
                    senderDeviceId: invite.deviceId,
                    invitePayload: extended[peer]!,
                    receivedAt: me.createdAt,
                  ),
                ),
                !initiated,
              );
              expect(
                plan.mayApprove(
                  pending(
                    await _invite(identities[peer]!, {
                      'pairingNonce': 'changed',
                    }),
                  ),
                ),
                isFalse,
              );
              final accepted = ContactRecord(
                accountId: invite.accountId,
                deviceId: invite.deviceId,
                displayName: peer,
                alias: peer,
                bio: '',
                relayCapable: false,
                routeHints: const [],
                publicKeyBase64: invite.publicKeyBase64,
                signingPublicKeyBase64: invite.signingPublicKeyBase64,
                irohEndpointId: invite.irohEndpointId,
                pairingRequestId: id,
                trustedAt: me.createdAt,
                transportIdentityVerifiedAt: me.createdAt,
                safetyNumber: '',
                pairingState: ContactPairingState.accepted,
              );
              contacts.add(accepted);
              void record(bool outgoing) => plan.record(
                ContactAdditionResult(
                  contact: outgoing
                      ? accepted.copyWith(
                          pairingState: ContactPairingState.queued,
                        )
                      : accepted,
                  exchangeStatus: outgoing
                      ? ContactExchangeStatus.pendingApproval
                      : ContactExchangeStatus.automatic,
                ),
                approved: outgoing ? null : incoming,
              );
              expect(() => record(!initiated), throwsStateError);
              record(initiated);
            }
            expect(plan.matchesPeers(me, contacts), isTrue);
            expect(plan.matchesPeers(me, [contacts.first]), isFalse);
            expect(
              plan.matchesPeers(me, [contacts.first, contacts.first]),
              isFalse,
            );
            expect(
              plan.matchesPeers(me, [
                contacts.first,
                contacts.last.copyWith(pairingRequestId: 'wrong'),
              ]),
              isFalse,
            );
            final renewed = [
              contacts.first,
              contacts.last.copyWith(pairingRequestId: 'renewed'),
            ];
            expect(plan.matchesPeers(me, renewed, renewed: true), isTrue);
            expect(
              plan.matchesPeers(me, [contacts.first], renewed: true),
              isFalse,
            );
            expect(
              plan.matchesPeers(me, [
                contacts.first,
                contacts.last.copyWith(
                  signingPublicKeyBase64: me.signingPublicKeyBase64,
                ),
              ]),
              isFalse,
            );
            final owner = identities[roles.last]!.deviceId;
            final group = GroupRecord(
              groupId: 'group',
              title: 'lab-all',
              ownerDeviceId: owner,
              adminDeviceIds: const [],
              memberDeviceIds: identities.values
                  .map((m) => m.deviceId)
                  .toList(),
              removedDeviceIds: const [],
              membershipVersion: 1,
              createdAt: me.createdAt,
              updatedAt: me.createdAt,
              memberProfiles: invites.values
                  .map((invite) => GroupMemberProfile.fromJson(invite.toJson()))
                  .toList(),
            );
            expect(
              () => plan.recordGroup([
                group.copyWith(ownerDeviceId: identities[_linux]!.deviceId),
              ]),
              throwsStateError,
            );
            expect(plan.matchesGroup([group, group]), isFalse);
            expect(
              plan.matchesGroup([
                group.copyWith(
                  removedDeviceIds: [identities[_linux]!.deviceId],
                ),
              ]),
              isFalse,
            );
            expect(
              plan.matchesGroup([group.copyWith(memberProfiles: const [])]),
              isFalse,
            );
            expect(
              plan.matchesGroup([
                group.copyWith(
                  memberProfiles: [
                    ...group.memberProfiles.skip(1),
                    group.memberProfiles.first.copyWith(
                      signingPublicKeyBase64: 'changed',
                    ),
                  ],
                ),
              ]),
              isFalse,
            );
            plan.recordGroup([group]);
            expected ??= plan.report;
            expect(plan.report, expected);
            expect(plan.report['expectedOwner'], owner);
            expect(plan.report['actualOwner'], owner);
            final evidence = plan.report['peers'] as List;
            expect(evidence, hasLength(2));
            for (final row in evidence) {
              final other = row['name'] as String;
              final initiator = roles.indexOf(other) < index
                  ? me.deviceId
                  : identities[other]!.deviceId;
              expect(row['expectedInitiator'], initiator);
              expect(row['actualInitiator'], initiator);
              expect(row['requestSha256'], hasLength(64));
            }
            expect(jsonEncode(plan.report), isNot(contains('pair-')));
          }
        },
      );
    }
  }
}
