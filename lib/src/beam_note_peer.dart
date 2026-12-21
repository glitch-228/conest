part of 'messenger_controller.dart';

/// Explicit exchange outside chats. Never treats file creation as delivery.
final class BeamNotePeer {
  BeamNotePeer._(this._controller, this._owner, this._identity, this.contact);

  final MessengerController _controller;
  final Object _owner;
  final IdentityRecord _identity;
  final ContactRecord contact;
  late final Listenable changes = _controller._profileChanges;

  static const maxBytes = 4096;
  static const _fileName = 'note.txt';
  static const _mimeType = 'text/plain';

  static bool eligible(ContactRecord peer) =>
      !peer.isHiddenDevice &&
      peer.canSendOutbound &&
      peer.hasPinnedIrohIdentity &&
      (peer.signingPublicKeyBase64?.isNotEmpty ?? false) &&
      peer.transportIdentityVerifiedAt != null;

  static BeamNotePeer? bind(
    MessengerController controller,
    ContactRecord peer,
  ) {
    final owner = controller._contactApprovalOwner;
    final identity = controller.identity;
    if (owner == null || identity == null) return null;
    final binding = BeamNotePeer._(controller, owner, identity, peer);
    return binding.current ? binding : null;
  }

  /// Never resolve a duplicate ID or signing key by list order, including
  /// records hidden from the normal contact picker.
  bool get current {
    final c = _controller;
    if (!c.allowBeamNotes ||
        !c.isReady ||
        c._disposed ||
        c._historyClosing ||
        c._contactApprovalResets != 0 ||
        !c.conestActive ||
        !identical(c._contactApprovalOwner, _owner) ||
        !identical(c.identity, _identity) ||
        !eligible(contact) ||
        contact.deviceId == _identity.deviceId ||
        contact.signingPublicKeyBase64 == _identity.signingPublicKeyBase64) {
      return false;
    }
    var found = false;
    for (final row in c._snapshot.contacts) {
      if (row.deviceId != contact.deviceId &&
          row.signingPublicKeyBase64 != contact.signingPublicKeyBase64) {
        continue;
      }
      if (found || !identical(contact, row)) return false;
      found = true;
    }
    return found;
  }

  static bool validText(String text) {
    if (text.isEmpty || text.length > maxBytes || text.trim().isEmpty) {
      return false;
    }
    final bytes = utf8.encode(text);
    return bytes.length <= maxBytes && utf8.decode(bytes) == text;
  }

  void _requireCurrent(bool Function() wanted) {
    if (!wanted() || !current) throw StateError('Beam note selection changed');
  }

  Future<void> save(
    String text,
    BeamNoteDestination destination,
    bool Function() wanted,
  ) async {
    _requireCurrent(wanted);
    if (!validText(text)) throw const FormatException('Invalid note');
    final prepared = await _controller.prepareContactBeam(
      contact: contact,
      bytes: utf8.encode(text),
      fileName: _fileName,
      mimeType: _mimeType,
    );
    _requireCurrent(wanted);
    final bytes = prepared.package.encode();
    if (prepared.recipientDeviceId != contact.deviceId ||
        prepared.package.manifest.senderSigningPublicKeyBase64 !=
            _identity.signingPublicKeyBase64 ||
        bytes.length > beamNoteMaxPackageBytes) {
      throw const FormatException('Invalid Beam note');
    }
    await destination.write(
      bytes.asUnmodifiableView(),
      () => wanted() && current,
    );
    _requireCurrent(wanted);
  }

  Future<String> open(Uint8List input, bool Function() wanted) async {
    _requireCurrent(wanted);
    if (input.length > beamNoteMaxPackageBytes) {
      throw const FormatException('Oversized Beam note');
    }
    final bytes = Uint8List.fromList(input);
    final package = BeamPackage.decode(bytes);
    final manifest = package.manifest;
    if (manifest.mode != BeamMode.contactEncrypted ||
        manifest.senderSigningPublicKeyBase64 !=
            contact.signingPublicKeyBase64 ||
        manifest.fileName != _fileName ||
        manifest.mimeType != _mimeType ||
        manifest.sizeBytes < 1 ||
        manifest.sizeBytes > maxBytes ||
        !listEquals(bytes, package.encode())) {
      throw const FormatException('Invalid Beam note');
    }
    final result = await _controller.inspectBeamPackage(package);
    _requireCurrent(wanted);
    if (!result.senderVerified ||
        !result.contactTrusted ||
        result.senderDeviceId != contact.deviceId ||
        result.bytes.length > maxBytes) {
      throw const FormatException('Unverified Beam note');
    }
    final text = utf8.decode(result.bytes);
    if (!validText(text)) throw const FormatException('Invalid note');
    return text;
  }
}

/// A single contact-picker snapshot. Validate the whole list once per change,
/// then require the selected peer to pass its own checks again on use.
final class BeamNoteChoices {
  BeamNoteChoices._(
    this._controller,
    this._owner,
    this._identity,
    this._rows,
    this.peers,
  );
  final MessengerController _controller;
  final Object _owner;
  final IdentityRecord _identity;
  final List<ContactRecord> _rows;
  final List<BeamNotePeer> peers;
  late final Listenable changes = _controller._profileChanges;
  bool _retired = false;

  static BeamNoteChoices? capture(MessengerController controller) {
    final owner = controller._contactApprovalOwner;
    final identity = controller.identity;
    if (owner == null || identity == null) return null;
    final rows = List<ContactRecord>.unmodifiable(
      controller._snapshot.contacts,
    );
    final ids = <String, int>{};
    final keys = <String?, int>{};
    for (final row in rows) {
      ids[row.deviceId] = (ids[row.deviceId] ?? 0) + 1;
      keys[row.signingPublicKeyBase64] =
          (keys[row.signingPublicKeyBase64] ?? 0) + 1;
    }
    final result = BeamNoteChoices._(
      controller,
      owner,
      identity,
      rows,
      List.unmodifiable([
        for (final row in rows)
          if (BeamNotePeer.eligible(row) &&
              row.deviceId != identity.deviceId &&
              row.signingPublicKeyBase64 != identity.signingPublicKeyBase64 &&
              ids[row.deviceId] == 1 &&
              keys[row.signingPublicKeyBase64] == 1)
            BeamNotePeer._(controller, owner, identity, row),
      ]),
    );
    return result.current ? result : null;
  }

  bool get current {
    if (_retired) return false;
    final c = _controller;
    final rows = c._snapshot.contacts;
    if (!c.allowBeamNotes ||
        !c.isReady ||
        c._disposed ||
        c._historyClosing ||
        c._contactApprovalResets != 0 ||
        !c.conestActive ||
        !identical(c._contactApprovalOwner, _owner) ||
        !identical(c.identity, _identity) ||
        rows.length != _rows.length) {
      _retired = true;
      return false;
    }
    for (var i = 0; i < rows.length; i++) {
      if (!identical(rows[i], _rows[i])) {
        _retired = true;
        return false;
      }
    }
    return true;
  }
}
