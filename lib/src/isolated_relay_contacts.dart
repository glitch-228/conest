part of 'relay_client.dart';

/// One synthetic contact update in each direction between two independently
/// authorized roster entries. No controller registration, pairing approval,
/// or delivery credit. Only an explicit loopback test can acknowledge a lease.
final class IsolatedRelayContacts {
  IsolatedRelayContacts._(
    this._host,
    this._port,
    this._pin,
    this._current,
    this._me,
    this._own,
    this._peer,
  );

  static const _enabled =
      !kReleaseMode &&
      bool.fromEnvironment('CONEST_ISOLATED_LAB') &&
      bool.fromEnvironment('CONEST_ISOLATED_RELAY_CONTACTS');
  static const _client = RelayClient();
  final String _host;
  final int _port;
  final String _pin;
  final IdentityRecord? Function() _current;
  final IdentityRecord _me;
  final ContactInvite _own;
  final ContactInvite _peer;
  final _elapsed = Stopwatch()..start();
  bool _sent = false;
  bool _fetched = false;
  bool _busy = false;
  bool _closed = false;
  String? _stored;
  ({String id, String update, Duration started, DateTime wall})? _lease;

  bool get _allowConsume =>
      _enabled &&
      const bool.fromEnvironment('CONEST_ISOLATED_RELAY_CONSUME') &&
      _host == InternetAddress.loopbackIPv4.address;

  static void _require(bool ok) {
    if (!ok) throw StateError('Isolated contact exchange refused.');
  }

  /// The pin and exact signed roster must come from the caller's independent
  /// review. Never learn them from the relay or from an incoming message.
  static Future<IsolatedRelayContacts> open({
    required String host,
    required int port,
    required String pin,
    required Map<String, String> pinnedRoster,
    required String peerRole,
    required IdentityRecord? Function() current,
  }) async {
    _require(_enabled);
    try {
      final address = InternetAddress.tryParse(host);
      _require(
        address != null &&
            address.type == InternetAddressType.IPv4 &&
            address.address == host &&
            address.rawAddress.first > 0 &&
            address.rawAddress.first < 224 &&
            isValidPeerEndpointPort(port) &&
            pin.length == 44 &&
            base64Decode(pin).length == 32 &&
            base64Encode(base64Decode(pin)) == pin &&
            pinnedRoster.length == 3,
      );
      final me = current()!;
      _require(
        !me.relayModeEnabled &&
            !me.autoUseContactRelays &&
            me.configuredRelays.isEmpty &&
            me.bio.isEmpty &&
            me.pairingEpochMs == me.createdAt.millisecondsSinceEpoch,
      );
      final codes = Map<String, String>.of(pinnedRoster);
      final roster = <String, ContactInvite>{};
      final crypto = CryptoService(identityProvider: () => me);
      final accounts = <String>{};
      final devices = <String>{};
      final keys = {pin};
      final nonces = <String>{};
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final role in IsolatedLabOrder.normal.roles) {
        final code = codes[role]!;
        _require(code.length <= 8196 && code.startsWith('ci6|'));
        final invite = ContactInvite.decodePayload(code);
        final route = invite.routeHints.single;
        final age = now - invite.pairingEpochMs;
        _require(
          invite.version == 6 &&
              invite.encodePayload() == code &&
              invite.displayName == role &&
              invite.bio.isEmpty &&
              !invite.relayCapable &&
              age >= -3000 &&
              age <= 300000 &&
              RegExp(r'^acc-[a-f0-9]{20}$').hasMatch(invite.accountId) &&
              RegExp(r'^dev-[a-f0-9]{20}$').hasMatch(invite.deviceId) &&
              RegExp(
                r'^pairnonce-[a-f0-9]{20}$',
              ).hasMatch(invite.pairingNonce) &&
              invite.capabilities.map((kind) => kind.name).join(',') ==
                  'lan,iroh,conestRelay,optical' &&
              invite.irohEndpointId ==
                  crypto.irohEndpointIdForSigningKey(
                    invite.signingPublicKeyBase64!,
                  ) &&
              base64Encode(base64Decode(invite.publicKeyBase64)) ==
                  invite.publicKeyBase64 &&
              base64Encode(base64Decode(invite.signingPublicKeyBase64!)) ==
                  invite.signingPublicKeyBase64 &&
              accounts.add(invite.accountId) &&
              devices.add(invite.deviceId) &&
              nonces.add(invite.pairingNonce) &&
              keys.add(invite.signingPublicKeyBase64!) &&
              keys.add(invite.publicKeyBase64) &&
              route.kind == PeerRouteKind.relay &&
              route.protocol == PeerRouteProtocol.tcp &&
              route.host == host &&
              route.port == port &&
              await crypto.verifyContactInvite(invite),
        );
        roster[role] = invite;
      }
      final own = roster[me.displayName]!;
      final peer = roster[peerRole]!;
      _require(
        own != peer &&
            own.accountId == me.accountId &&
            own.deviceId == me.deviceId &&
            own.publicKeyBase64 == me.publicKeyBase64 &&
            own.signingPublicKeyBase64 == me.signingPublicKeyBase64 &&
            own.irohEndpointId == me.irohEndpointId &&
            own.pairingNonce == me.pairingNonce &&
            own.pairingEpochMs == me.pairingEpochMs,
      );
      final channel = IsolatedRelayContacts._(
        host,
        port,
        pin,
        current,
        me,
        own,
        peer,
      );
      final health = await channel._request(const {'action': 'health'});
      _require(health['stats']?['identity_public_key'] == pin);
      return channel;
    } catch (_) {
      throw StateError('Isolated contact preflight refused.');
    }
  }

  void _check() => _require(
    _enabled &&
        !_closed &&
        _elapsed.elapsed < const Duration(minutes: 2) &&
        identical(_current(), _me) &&
        !Circumvention.instance.anyActive,
  );

  // The ordinary request path can learn other addresses or sessions and
  // retry unsupported leases as destructive fetches. Use its bounded TCP
  // framing and pin verification directly, with no shared session state.
  Future<Map<String, dynamic>> _request(Map<String, dynamic> request) async {
    _check();
    final nonce = base64Encode(_client._secureRandomBytes(16));
    final body = await _client._sendTcpRequest(
      host: _host,
      port: _port,
      timeout: const Duration(seconds: 4),
      maxResponseBytes: 64 * 1024,
      request: {...request, 'nonce': nonce, 'sig_mode': 'detached'},
    );
    return _verifiedResponse(body, request['action'] as String, nonce);
  }

  Future<Map<String, dynamic>> _verifiedResponse(
    Map<String, dynamic> body,
    String action,
    String nonce,
  ) async {
    final result = await _client._verifyResponseSignature(
      body: body,
      action: action,
      nonceBase64: nonce,
      expectedIdentityPublicKeyBase64: _pin,
    );
    _check();
    _require(
      result.signatureVerified &&
          result.announcedIdentityPublicKeyBase64 == _pin &&
          result.body['ok'] == true,
    );
    return result.body;
  }

  // A transient key input only. Never import or mark a contact approved.
  ContactRecord get _contact => ContactRecord(
    accountId: _peer.accountId,
    deviceId: _peer.deviceId,
    displayName: _peer.displayName,
    alias: _peer.displayName,
    bio: '',
    publicKeyBase64: _peer.publicKeyBase64,
    relayCapable: false,
    safetyNumber: '',
    routeHints: const [],
    trustedAt: _me.createdAt,
    pendingVerification: true,
    pairingState: ContactPairingState.queued,
  );

  Future<void> _once(Future<void> Function(CryptoService) action) async {
    _require(!_busy);
    _busy = true;
    try {
      _check();
      await action(CryptoService(identityProvider: () => _me));
      _check();
    } catch (_) {
      _closed = true;
      throw StateError('Isolated contact exchange refused.');
    } finally {
      _busy = false;
    }
  }

  /// Store only this run's signed invite, in a normal authenticated update.
  Future<void> send() => _once((crypto) async {
    _require(!_sent);
    _sent = true;
    final id = _client
        ._secureRandomBytes(10)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final envelope = await crypto.encryptPayloadEnvelope(
      kind: 'contact_exchange',
      messageId: 'xchg-$id',
      conversationId: 'contact-exchange-${_peer.deviceId}',
      senderAccountId: _me.accountId,
      senderDeviceId: _me.deviceId,
      recipientDeviceId: _peer.deviceId,
      contact: _contact,
      plaintext: _own.encodePayload(),
      createdAt: DateTime.now().toUtc(),
    );
    final response = await _request({
      'action': 'store',
      'recipient_device_id': _peer.deviceId,
      'envelope': envelope.toJson(),
    });
    _require(response['stored'] == true);
    if (_allowConsume) {
      _require(
        response['error'] == null &&
            response['stats'] == null &&
            response['lease_id'] == null &&
            (response['messages'] as List).isEmpty,
      );
      _stored = jsonEncode(envelope.toJson());
    }
  });

  /// Succeeds only for the selected peer's exact preverified update.
  Future<void> verifyLeasedUpdate() => _once((crypto) async {
    _require(!_fetched);
    _fetched = true;
    final started = _elapsed.elapsed;
    final wall = DateTime.now().toUtc();
    final body = await _request({
      'action': 'fetch_leased',
      'recipient_device_id': _me.deviceId,
      'limit': 1,
      'lease_ms': 60000,
    });
    final lease = body['lease_id'];
    _require(lease is String && lease.length >= 16 && lease.length <= 128);
    final raw = (body['messages'] as List).single as Map<String, dynamic>;
    _require(raw['protocolVersion'] == 2);
    final envelope = RelayEnvelope.fromJson(raw);
    _require(
      envelope.kind == 'contact_exchange' &&
          envelope.senderAccountId == _peer.accountId &&
          envelope.senderDeviceId == _peer.deviceId &&
          envelope.recipientDeviceId == _me.deviceId &&
          envelope.conversationId == 'contact-exchange-${_me.deviceId}' &&
          envelope.createdAt.millisecondsSinceEpoch >= _peer.pairingEpochMs &&
          !envelope.createdAt.isAfter(
            DateTime.now().add(const Duration(seconds: 3)),
          ) &&
          RegExp(r'^xchg-[a-f0-9]{20}$').hasMatch(envelope.messageId) &&
          envelope.payloadBase64 == null &&
          envelope.acknowledgedMessageId == null &&
          envelope.ratchetType == null,
    );
    final code = await crypto.decryptMessage(
      contact: _contact,
      envelope: envelope,
    );
    _require(
      code == _peer.encodePayload() && await crypto.verifyContactInvite(_peer),
    );
    if (_allowConsume) {
      // The local and native relays both create 18 random bytes per lease.
      final id = lease as String;
      final fields = envelope.toJson();
      _require(
        id.length == 24 &&
            base64Decode(id).length == 18 &&
            base64Encode(base64Decode(id)) == id &&
            body['stored'] == false &&
            body['error'] == null &&
            body['stats'] == null &&
            raw.length == fields.length &&
            raw.keys.every(
              (key) => fields.containsKey(key) && fields[key] == raw[key],
            ),
      );
      _lease = (
        id: id,
        update: jsonEncode(fields),
        started: started,
        wall: wall,
      );
    }
  });

  /// Consume only the single loopback update just stored by [sender]. The
  /// relay signs an OK response even when no lease matched, so success here
  /// confirms the response only. The test checks the actual queue separately.
  Future<void> consumeLoopbackUpdate(IsolatedRelayContacts sender) async {
    _require(
      _allowConsume &&
          sender._allowConsume &&
          !_busy &&
          !sender._busy &&
          !identical(sender, this) &&
          !_sent &&
          !sender._fetched,
    );
    final lease = _lease;
    _require(
      lease != null &&
          lease.update == sender._stored &&
          _pin == sender._pin &&
          _port == sender._port &&
          _own.encodePayload() == sender._peer.encodePayload() &&
          _peer.encodePayload() == sender._own.encodePayload(),
    );
    _lease = null;
    sender._stored = null;
    _busy = sender._busy = true;
    Socket? socket;
    try {
      // The server does not check expiry during ACK. Start the budget before
      // fetching and allow only the first five seconds of the 60 s lease.
      void check() {
        _check();
        sender._check();
        const window = Duration(seconds: 5);
        final now = DateTime.now().toUtc();
        final age = now.difference(lease!.wall);
        _require(
          !age.isNegative &&
              age < window &&
              now.difference(_me.createdAt).abs() <
                  const Duration(minutes: 1) &&
              now.difference(sender._me.createdAt).abs() <
                  const Duration(minutes: 1) &&
              _elapsed.elapsed - lease.started < window,
        );
      }

      check();
      const timeout = Duration(seconds: 1);
      final nonce = base64Encode(_client._secureRandomBytes(16));
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _port,
        timeout: timeout,
      );
      // Recheck both profiles after connecting, before the only write.
      check();
      socket.writeln(
        jsonEncode({
          'action': 'ack_lease',
          'recipient_device_id': _me.deviceId,
          'lease_id': lease!.id,
          'nonce': nonce,
          'sig_mode': 'detached',
        }),
      );
      await socket.flush().timeout(timeout);
      final line = await _client
          ._readLineBounded(socket, 4096)
          .timeout(timeout);
      final result = await _verifiedResponse(
        _client._decodeResponse(line),
        'ack_lease',
        nonce,
      );
      check();
      _require(
        result['stored'] == false &&
            result['error'] == null &&
            result['stats'] == null &&
            result['lease_id'] == null &&
            (result['messages'] as List).isEmpty,
      );
    } catch (_) {
      throw StateError('Loopback acknowledgement unconfirmed.');
    } finally {
      _closed = sender._closed = true;
      _busy = sender._busy = false;
      socket?.destroy();
    }
  }
}
