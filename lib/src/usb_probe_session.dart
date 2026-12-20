import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'crypto_service.dart';
import 'lan_direct.dart';
import 'models.dart';

enum ProbeSide { android, windows }

/// Only private, runner-supplied IPv4 endpoints. No hostname resolution.
final class UsbProbeConfig {
  UsbProbeConfig._(this.run, this.side, this.local, this.remote, this.index);

  final String run;
  final ProbeSide side;
  final InternetAddress local;
  final InternetAddress remote;
  final int index;

  factory UsbProbeConfig.parse(Map<String, dynamic> map, ProbeSide side) {
    final run = map['run'];
    final index = map['index'];
    InternetAddress address(String key) {
      final text = map[key];
      if (text is! String ||
          text.trim() != text ||
          !isValidLanDirectHost(text)) {
        throw const FormatException('Private address required');
      }
      final ip = InternetAddress(text);
      if (ip.type != InternetAddressType.IPv4 || ip.address != text) {
        throw const FormatException('IPv4 required');
      }
      return ip;
    }

    final local = address('local');
    final remote = address('remote');
    if (map.length != 4 ||
        run is! String ||
        !RegExp(r'^[0-9a-f]{32}$').hasMatch(run) ||
        index is! int ||
        index <= 0 ||
        local == remote) {
      throw const FormatException('Invalid probe configuration');
    }
    return UsbProbeConfig._(run, side, local, remote, index);
  }

  bool matches(Iterable<NetworkInterface> devices) {
    var matched = false;
    for (final device in devices) {
      for (final address in device.addresses) {
        if (address == remote) return false;
        if (address == local) {
          if (matched || device.index != index) return false;
          matched = true;
        }
      }
    }
    return matched;
  }
}

/// One ephemeral direct-message identity. No vault, account clients or
/// controller. The peer public key comes only from the private control file.
final class UsbProbeSession {
  UsbProbeSession._(this.config, this._me);
  final UsbProbeConfig config;
  final IdentityRecord _me;
  late final _crypto = CryptoService(identityProvider: () => _me);
  ContactRecord? _peer;
  bool _sent = false;
  bool _received = false;
  bool _verified = false;

  static Future<UsbProbeSession> create(UsbProbeConfig config) async {
    final pair = await (await X25519().newKeyPair()).extract();
    final device = '${config.side.name}-${config.run}';
    return UsbProbeSession._(
      config,
      IdentityRecord(
        accountId: device,
        deviceId: device,
        displayName: config.side.name,
        bio: '',
        pairingNonce: '',
        pairingEpochMs: 0,
        publicKeyBase64: base64Encode(pair.publicKey.bytes),
        privateKeyBase64: base64Encode(pair.bytes),
        configuredRelays: const [],
        localRelayPort: 0,
        relayModeEnabled: false,
        autoUseContactRelays: false,
        notificationsEnabled: false,
        androidBackgroundRuntimeEnabled: false,
        suppressReadReceipts: true,
        lanAddresses: const [],
        safetyNumber: '',
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }

  Map<String, Object> descriptor(int port) => {
    'run': config.run,
    'side': config.side.name,
    'port': port,
    'key': _me.publicKeyBase64,
  };

  int acceptPeer(Map<String, dynamic> record) {
    final key = record['key'];
    final port = record['port'];
    final other = config.side == ProbeSide.android ? 'windows' : 'android';
    if (_peer != null ||
        record.length != 4 ||
        record['run'] != config.run ||
        record['side'] != other ||
        key is! String ||
        key.length != 44 ||
        key == _me.publicKeyBase64 ||
        base64Decode(key).length != 32 ||
        base64Encode(base64Decode(key)) != key ||
        port is! int ||
        port < 1024 ||
        !isValidPeerEndpointPort(port)) {
      throw const FormatException('Invalid peer record');
    }
    final id = '$other-${config.run}';
    _peer = ContactRecord(
      accountId: id,
      deviceId: id,
      alias: other,
      displayName: other,
      bio: '',
      relayCapable: false,
      publicKeyBase64: key,
      routeHints: const [],
      safetyNumber: '',
      trustedAt: _me.createdAt,
      pairingState: ContactPairingState.accepted,
    );
    return port;
  }

  String _text(String sender) => 'Conest USB smoke $sender';

  Future<RelayEnvelope> outgoing() {
    final peer = _peer;
    if (peer == null ||
        _sent ||
        (config.side == ProbeSide.android && !_verified)) {
      throw StateError('Unexpected outgoing probe');
    }
    _sent = true;
    return _crypto.encryptDirectMessage(
      contact: peer,
      message: ChatMessage(
        id: _me.deviceId,
        conversationId: _crypto.conversationIdFor(peer.deviceId),
        senderDeviceId: _me.deviceId,
        recipientDeviceId: peer.deviceId,
        body: _text(_me.deviceId),
        outbound: true,
        state: DeliveryState.pending,
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }

  Future<void> verify(RelayEnvelope envelope) async {
    final peer = _peer;
    if (peer == null ||
        _received ||
        (config.side == ProbeSide.windows && !_sent) ||
        envelope.protocolVersion != 2 ||
        envelope.kind != 'direct_message' ||
        envelope.messageId != peer.deviceId ||
        envelope.senderAccountId != peer.accountId ||
        envelope.senderDeviceId != peer.deviceId ||
        envelope.recipientDeviceId != _me.deviceId ||
        envelope.conversationId != _crypto.conversationIdFor(peer.deviceId) ||
        envelope.payloadBase64 != null ||
        envelope.ratchetType != null ||
        envelope.acknowledgedMessageId != null) {
      throw const FormatException('Unexpected incoming probe');
    }
    _received = true;
    final text = await _crypto.decryptMessage(
      contact: peer,
      envelope: envelope,
    );
    if (text != _text(peer.deviceId)) {
      throw const FormatException('Wrong probe');
    }
    _verified = true;
  }
}
