import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'crypto_service.dart';
import 'models.dart';

/// The three-device orders used by tool/device_lab/lab.sh, in startup order.
/// Each participant asks the preceding participants, in order.
enum IsolatedLabOrder {
  normal(['lab-android', 'lab-linux', 'lab-windows']),
  reverse(['lab-windows', 'lab-linux', 'lab-android']);

  const IsolatedLabOrder(this.roles);
  final List<String> roles;

  bool accepts(String? name, String? group, String? expectGroup) =>
      const bool.fromEnvironment('CONEST_ISOLATED_LAB') &&
      roles.contains(name) &&
      (name == roles.last
          ? group == 'lab-all' && expectGroup == null
          : group == null && expectGroup == 'lab-all');
}

/// One run's signed identities. No addresses, invite codes or key material
/// go into the pairing report. Both ends can compare the same request digest.
final class IsolatedLabPairing {
  IsolatedLabPairing._(this.order, this._me, this._byRole);

  final IsolatedLabOrder order;
  final IdentityRecord _me;
  final Map<String, ContactInvite> _byRole;
  final _requests = <String, ({String id, String initiator})>{};
  String? _owner;
  String? _groupId;

  // Match the directional coordinator's LAN-only roster on both the initial
  // invite and a later pairing request. Iroh IDs and transport capabilities
  // are signed compatibility fields, not routes.
  static ContactInvite? _lanInvite(String code) {
    if (code.length > 8196 ||
        !(code.startsWith('ci6|') || code.startsWith('ci7|'))) {
      return null;
    }
    final peer = ContactInvite.tryDecodePayload(code);
    if (peer == null ||
        peer.version != 6 ||
        peer.relayCapable ||
        peer.routeHints.isEmpty ||
        !peer.routeHints.every(_privateLanRoute)) {
      return null;
    }
    // The general decoder can skip unknown routes and carrier kinds. Only
    // the canonical signed invite or its empty signed extension is eligible.
    final base = peer.encodeCompatiblePayload();
    final signature = peer.carrierHintsSignatureBase64;
    final expected = signature == null
        ? base
        : 'ci7|${base.substring(4)}||$signature';
    return code == expected ? peer : null;
  }

  static bool _privateLanRoute(PeerEndpoint route) {
    if (route.kind != PeerRouteKind.lan ||
        route.host.contains('%') ||
        (route.protocol != PeerRouteProtocol.tcp &&
            route.protocol != PeerRouteProtocol.udp)) {
      return false;
    }
    final address = InternetAddress.tryParse(route.host);
    if (address == null) return false;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      return (bytes[0] & 0xfe) == 0xfc;
    }
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }

  static Future<IsolatedLabPairing> verify(
    IsolatedLabOrder order,
    IdentityRecord me,
    List<String> codes,
  ) async {
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB') ||
        !order.roles.contains(me.displayName) ||
        me.signingPublicKeyBase64?.isNotEmpty != true ||
        me.irohEndpointId?.isNotEmpty != true ||
        codes.length != 2) {
      throw StateError('Expected three isolated participants.');
    }
    final verifier = CryptoService(identityProvider: () => me);
    final byRole = <String, ContactInvite>{};
    final devices = {me.deviceId};
    final accounts = {me.accountId};
    final keys = {me.signingPublicKeyBase64};
    final encryption = {me.publicKeyBase64};
    final endpoints = {me.irohEndpointId};
    for (final code in codes) {
      final peer = _lanInvite(code);
      if (peer == null ||
          !order.roles.contains(peer.displayName) ||
          peer.displayName == me.displayName ||
          byRole.containsKey(peer.displayName) ||
          !devices.add(peer.deviceId) ||
          !accounts.add(peer.accountId) ||
          !keys.add(peer.signingPublicKeyBase64) ||
          !encryption.add(peer.publicKeyBase64) ||
          !endpoints.add(peer.irohEndpointId) ||
          !await verifier.verifyContactInvite(peer)) {
        throw StateError('Invalid isolated peer roster.');
      }
      byRole[peer.displayName] = peer;
    }
    return IsolatedLabPairing._(order, me, byRole);
  }

  bool _asks(String name) =>
      order.roles.indexOf(name) < order.roles.indexOf(_me.displayName);

  List<String> get invites => [
    for (final name in order.roles.takeWhile(_asks))
      _byRole[name]!.encodePayload(),
  ];

  Iterable<String> get signingKeys =>
      _byRole.values.map((peer) => peer.signingPublicKeyBase64!);

  // The controller verifies the signature again when committing approval.
  bool mayApprove(PendingContactRequest request) {
    final invite = _lanInvite(request.invitePayload);
    if (invite == null || _asks(invite.displayName)) {
      return false;
    }
    final peer = _byRole[invite.displayName];
    return peer != null &&
        request.senderDeviceId == peer.deviceId &&
        request.senderAccountId == peer.accountId &&
        invite.deviceId == peer.deviceId &&
        invite.accountId == peer.accountId &&
        invite.publicKeyBase64 == peer.publicKeyBase64 &&
        invite.signingPublicKeyBase64 == peer.signingPublicKeyBase64 &&
        invite.irohEndpointId == peer.irohEndpointId &&
        invite.pairingNonce == peer.pairingNonce &&
        invite.pairingEpochMs == peer.pairingEpochMs;
  }

  bool _matches(ContactRecord contact) {
    final peer = _byRole[contact.displayName];
    return peer != null &&
        contact.transportIdentityVerifiedAt != null &&
        !contact.pendingVerification &&
        contact.deviceId == peer.deviceId &&
        contact.accountId == peer.accountId &&
        contact.publicKeyBase64 == peer.publicKeyBase64 &&
        contact.signingPublicKeyBase64 == peer.signingPublicKeyBase64 &&
        contact.irohEndpointId == peer.irohEndpointId;
  }

  void record(ContactAdditionResult result, {PendingContactRequest? approved}) {
    final contact = result.contact;
    final id = contact.pairingRequestId;
    final initiated = approved == null;
    if (!_matches(contact) ||
        id == null ||
        id.isEmpty ||
        _asks(contact.displayName) != initiated ||
        (initiated
            ? result.exchangeStatus != ContactExchangeStatus.pendingApproval
            : result.exchangeStatus != ContactExchangeStatus.automatic ||
                  approved.id != id ||
                  approved.senderDeviceId != contact.deviceId)) {
      throw StateError('Unexpected isolated pairing result.');
    }
    _requests.putIfAbsent(
      contact.deviceId,
      () => (id: id, initiator: initiated ? _me.deviceId : contact.deviceId),
    );
  }

  bool get complete => _requests.length == 2;

  // Only the contacts phase deliberately renews both pairings. Their keys
  // must still match the original roster at the end of that phase.
  bool matchesPeers(
    IdentityRecord? me,
    List<ContactRecord> contacts, {
    bool renewed = false,
  }) =>
      complete &&
      me != null &&
      me.deviceId == _me.deviceId &&
      me.displayName == _me.displayName &&
      me.irohEndpointId == _me.irohEndpointId &&
      me.accountId == _me.accountId &&
      me.signingPublicKeyBase64 == _me.signingPublicKeyBase64 &&
      me.publicKeyBase64 == _me.publicKeyBase64 &&
      contacts.length == 2 &&
      contacts.first.deviceId != contacts.last.deviceId &&
      contacts.every(
        (peer) =>
            peer.canSendOutbound &&
            _matches(peer) &&
            peer.pairingRequestId?.isNotEmpty == true &&
            (renewed || _requests[peer.deviceId]?.id == peer.pairingRequestId),
      );

  String _device(String name) =>
      name == _me.displayName ? _me.deviceId : _byRole[name]!.deviceId;

  bool matchesGroup(List<GroupRecord> groups) {
    final group = groups.singleOrNull;
    if (group == null ||
        group.groupId.isEmpty ||
        (_groupId != null && _groupId != group.groupId) ||
        group.ownerDeviceId != _device(order.roles.last) ||
        group.title != 'lab-all' ||
        group.memberDeviceIds.length != 3 ||
        group.memberProfiles.length != 3 ||
        group.removedDeviceIds.isNotEmpty ||
        group.siblingProfiles.isNotEmpty ||
        group.suppressedDeviceIds.isNotEmpty ||
        group.isDissolved ||
        group.localRemovedAt != null) {
      return false;
    }
    for (final name in order.roles) {
      final id = _device(name);
      final profile = group.memberProfileFor(id);
      final peer = _byRole[name];
      if (!group.memberDeviceIds.contains(id) ||
          profile == null ||
          profile.accountId != (peer?.accountId ?? _me.accountId) ||
          profile.publicKeyBase64 !=
              (peer?.publicKeyBase64 ?? _me.publicKeyBase64) ||
          profile.signingPublicKeyBase64 !=
              (peer?.signingPublicKeyBase64 ?? _me.signingPublicKeyBase64) ||
          profile.irohEndpointId !=
              (peer?.irohEndpointId ?? _me.irohEndpointId)) {
        return false;
      }
    }
    return true;
  }

  void recordGroup(List<GroupRecord> groups) {
    if (!complete || !matchesGroup(groups)) {
      throw StateError('Unexpected isolated group or owner.');
    }
    _owner = groups.single.ownerDeviceId;
    _groupId = groups.single.groupId;
  }

  Map<String, Object?> get report => {
    'order': order.name,
    'expectedOwner': _device(order.roles.last),
    'actualOwner': _owner,
    'groupId': _groupId,
    'peers': [
      for (final name in order.roles.where((name) => name != _me.displayName))
        {
          'name': name,
          'deviceId': _device(name),
          'expectedInitiator': _asks(name) ? _me.deviceId : _device(name),
          'actualInitiator': _requests[_device(name)]?.initiator,
          if (_requests[_device(name)] case final request?)
            'requestSha256': sha256.convert(utf8.encode(request.id)).toString(),
        },
    ],
  };
}
