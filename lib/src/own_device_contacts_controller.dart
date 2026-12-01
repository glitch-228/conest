part of 'messenger_controller.dart';

/// Contacts shared between the account's devices (M33 P1): one added,
/// renamed or removed on a device shows on the others, and what a device
/// lacks comes with the status. A contact removed on another device is
/// archived here (out of the lists, its chat and history kept), never
/// erased. What travels is public: ids, name, keys, the Iroh address; no
/// routes, no sessions, no private keys. Keys that differ from the ones
/// known here are never taken over, only flagged. State lives in the
/// controller's fields; [_clearOwnDeviceSyncState] clears it.
extension OwnDeviceContactsController on MessengerController {
  static const int _contactsPerEvent = 32;
  static const int _removalsPerEvent = 64;
  static const int _maxContactsSent = 256;
  static const Duration _contactRepairEvery = Duration(minutes: 5);
  static const Duration _removalsRepaired = Duration(days: 30);

  /// Whether [contact] is one the other devices are told of: an accepted
  /// contact of this account, not a device record and not archived.
  bool _syncableContact(ContactRecord contact) =>
      !contact.isHiddenDevice &&
      !contact.isArchived &&
      !contact.pendingVerification &&
      contact.pairingState == ContactPairingState.accepted;

  /// What of a contact the others take note of changing.
  String _contactStateOf(ContactRecord contact) =>
      '${contact.alias}|${contact.displayName}|'
      '${MessengerController._keyFingerprint(contact)}';

  /// Run when the saved contacts may have changed (a list that is not the
  /// one last looked at): what was added, renamed or removed since is told
  /// to the other devices. The first look only remembers.
  void _noteContactsMaybeChanged() {
    final contacts = _snapshot.contacts;
    if (identical(contacts, _contactsSeen)) return;
    _contactsSeen = contacts;
    final current = {
      for (final contact in contacts)
        if (_syncableContact(contact)) contact.deviceId: contact,
    };
    final previous = _contactSyncState;
    final next = {
      for (final entry in current.entries)
        entry.key: _contactStateOf(entry.value),
    };
    _contactSyncState = next;
    if (previous == null) return;
    final me = identity;
    if (me == null || ownDevices.isEmpty) return;
    // What changed here gets a new clock, kept on the contact and told.
    final changed = <(ContactRecord, HybridClock)>[];
    for (final entry in current.entries) {
      if (previous[entry.key] == next[entry.key]) continue;
      final clock = _nextContactClock(entry.value);
      final stamped = entry.value.copyWith(syncClock: clock.encode());
      final index = _snapshot.contacts.indexWhere(
        (contact) => contact.deviceId == entry.key,
      );
      if (index >= 0) {
        _snapshot = _snapshot.copyWith(
          contacts: [..._snapshot.contacts]..[index] = stamped,
        );
      }
      changed.add((stamped, clock));
    }
    _contactsSeen = _snapshot.contacts;
    final removed = [
      for (final id in previous.keys)
        if (!current.containsKey(id) &&
            _snapshot.contactRemovalTombstones.containsKey(id))
          _snapshot.contactRemovalTombstones[id]!,
    ];
    if (changed.isNotEmpty) _sendContacts(changed);
    if (removed.isNotEmpty) _sendContactRemovals(removed);
  }

  /// A fresh clock for a change made here to [contact].
  HybridClock _nextContactClock(ContactRecord contact) => HybridClock.next(
    nowMilliseconds: _now().millisecondsSinceEpoch,
    deviceId: _requireIdentity().deviceId,
    lastSeen: HybridClock.parse(contact.syncClock),
  );

  Map<String, Object?> _contactWire(ContactRecord contact, HybridClock clock) =>
      {
        'clock': clock.encode(),
        'c': {
          'deviceId': contact.deviceId,
          'accountId': contact.accountId,
          'alias': contact.alias,
          'displayName': contact.displayName,
          'publicKey': contact.publicKeyBase64,
          'signingKey': ?contact.signingPublicKeyBase64,
          'irohEndpointId': ?contact.irohEndpointId,
          'accountKey': ?contact.accountKeyBase64,
        },
      };

  void _sendContacts(
    List<(ContactRecord, HybridClock)> contacts, {
    String? only,
  }) {
    for (var start = 0; start < contacts.length; start += _contactsPerEvent) {
      final items = [
        for (final (contact, clock)
            in contacts.skip(start).take(_contactsPerEvent))
          _contactWire(contact, clock),
      ];
      _syncToOwnDevices(
        {'type': 'contact', 'items': items},
        only: only,
        to: _speaksSyncV2,
      );
    }
  }

  void _sendContactRemovals(
    List<ContactRemovalTombstone> removals, {
    String? only,
  }) {
    final me = _requireIdentity();
    for (var start = 0; start < removals.length; start += _removalsPerEvent) {
      _syncToOwnDevices(
        {
          'type': 'contact_rm',
          'items': [
            for (final removal in removals.skip(start).take(_removalsPerEvent))
              {
                'd': removal.deviceId,
                'clock': HybridClock(
                  removal.removedAt.toUtc().millisecondsSinceEpoch,
                  me.deviceId,
                ).encode(),
              },
          ],
        },
        only: only,
        to: _speaksSyncV2,
      );
    }
  }

  /// Everything this device has to say about contacts, for a device whose
  /// hash of them differs: the contacts, and the removals still recent.
  void _sendAllContactsTo(ContactRecord device) {
    final me = _requireIdentity();
    // A contact never changed through the devices has the clock of when it
    // was added here, the same every time it is said.
    final contacts = [
      for (final contact in _snapshot.contacts)
        if (_syncableContact(contact))
          (
            contact,
            HybridClock.parse(contact.syncClock) ??
                HybridClock(
                  contact.trustedAt.toUtc().millisecondsSinceEpoch,
                  me.deviceId,
                ),
          ),
    ];
    // Rotate bounded pages as well as ignoring unchanged incoming records:
    // a large address book must not permanently hide its tail from repair.
    final offset = contacts.isEmpty
        ? 0
        : (_contactRepairOffsets[device.deviceId] ?? 0) % contacts.length;
    final page = [
      ...contacts.skip(offset).take(_maxContactsSent),
      if (contacts.length - offset < _maxContactsSent)
        ...contacts.take(
          min(offset, _maxContactsSent - (contacts.length - offset)),
        ),
    ];
    if (_contactRepairOffsets.containsKey(device.deviceId) ||
        _contactRepairOffsets.length <
            OwnDeviceSettingsController._maxStatusTracked) {
      _contactRepairOffsets[device.deviceId] = contacts.isEmpty
          ? 0
          : (offset + page.length) % contacts.length;
    }
    _sendContacts(page, only: device.deviceId);
    final removals = [
      for (final removal in _snapshot.contactRemovalTombstones.values)
        if (isFresh(removal.removedAt, _now(), _removalsRepaired)) removal,
    ];
    if (removals.isNotEmpty) {
      _sendContactRemovals(removals, only: device.deviceId);
    }
  }

  /// A short hash of the contacts the devices share, for devices to tell
  /// whether they agree.
  String _contactsHash() {
    final lines = [
      for (final contact in _snapshot.contacts)
        if (_syncableContact(contact))
          '${contact.deviceId}=${_contactStateOf(contact)}',
    ]..sort();
    return dart_crypto.sha256
        .convert(utf8.encode(lines.join('\n')))
        .toString()
        .substring(0, 16);
  }

  /// Contacts from [sender], one of this account's confirmed devices.
  /// True when something changed.
  Future<bool> _takeContacts(
    ContactRecord sender,
    Map<String, dynamic> event,
  ) async {
    final me = identity;
    final items = event['items'];
    if (me == null || items is! List || items.length > _contactsPerEvent) {
      return false;
    }
    final nowMs = _now().millisecondsSinceEpoch;
    var changed = false;
    for (final item in items) {
      if (item is! Map || item['c'] is! Map) {
        continue;
      }
      final clock = HybridClock.parse(item['clock']);
      if (clock == null ||
          clock.milliseconds > nowMs + HybridClock.maxAhead.inMilliseconds) {
        continue;
      }
      final c = item['c'] as Map;
      final deviceId = c['deviceId'];
      final accountId = c['accountId'];
      final alias = c['alias'];
      final displayName = c['displayName'];
      final publicKey = c['publicKey'];
      final signingKey = c['signingKey'];
      final iroh = c['irohEndpointId'];
      final accountKey = c['accountKey'];
      if (!_plainText(deviceId, 160) ||
          !_plainText(accountId, 160) ||
          !_plainText(alias, 128) ||
          !_plainText(displayName, 128) ||
          !_key32(publicKey) ||
          (signingKey != null && !_key32(signingKey)) ||
          (iroh != null && !_plainText(iroh, 128)) ||
          (accountKey != null && !_plainText(accountKey, 128))) {
        continue;
      }
      final id = deviceId as String;
      // This account's own devices are not contacts, whoever says so.
      if (id == me.deviceId ||
          ownDevices.any((device) => device.deviceId == id) ||
          accountDevices?.deviceFor(id) != null) {
        continue;
      }
      // Removed here, later than this change: it stays removed.
      final removal = _snapshot.contactRemovalTombstones[id];
      if (removal != null &&
          removal.removedAt.toUtc().millisecondsSinceEpoch >=
              clock.milliseconds) {
        continue;
      }
      final existing = _contactByDeviceId(id);
      if (existing == null) {
        if (!_underOwnEventCap(sender.deviceId, 'contact')) continue;
        if (await _addSyncedContact(
          sender,
          id: id,
          accountId: accountId as String,
          alias: (alias as String).trim(),
          displayName: displayName as String,
          publicKey: publicKey as String,
          signingKey: signingKey as String?,
          irohEndpointId: iroh as String?,
          accountKey: accountKey as String?,
          clock: clock,
        )) {
          changed = true;
        }
        continue;
      }
      if (existing.ownDevice || existing.isLinkedDevice) continue;
      // Other keys than the ones known here: never taken over; flagged.
      if (existing.publicKeyBase64 != publicKey ||
          (signingKey != null &&
              existing.signingPublicKeyBase64 != null &&
              existing.signingPublicKeyBase64 != signingKey)) {
        if (!existing.accountKeysDiffer &&
            _underOwnEventCap(sender.deviceId, 'contact')) {
          _replaceContactRecord(existing.copyWith(accountKeysDiffer: true));
          setStatus(
            'Your other device ${sender.deviceName ?? sender.alias} has other '
            'keys for ${existing.alias} than this one: verify them.',
          );
          changed = true;
        }
        continue;
      }
      final held = HybridClock.parse(existing.syncClock);
      if (held != null && !clock.isAfter(held)) continue;
      final archived = existing.archivedByOwnDeviceAt;
      final archivedAt = archived?.toUtc().millisecondsSinceEpoch;
      // Added again on the other device after it was archived here.
      final unarchive = archivedAt != null && clock.milliseconds > archivedAt;
      if (archivedAt != null && !unarchive) continue;
      final renamed =
          (alias as String).trim() != existing.alias ||
          displayName != existing.displayName;
      if (!renamed && !unarchive) {
        _replaceContactRecord(existing.copyWith(syncClock: clock.encode()));
        changed = true;
        continue;
      }
      if (!_underOwnEventCap(sender.deviceId, 'contact')) continue;
      var updated = existing.copyWith(
        alias: alias.trim(),
        displayName: displayName as String,
        syncClock: clock.encode(),
        clearArchivedByOwnDevice: unarchive,
      );
      // Not told back: the other devices have it.
      _contactSyncState?[id] = _contactStateOf(updated);
      _replaceContactRecord(updated);
      changed = true;
    }
    if (changed) _contactsSeen = _snapshot.contacts;
    return changed;
  }

  bool _plainText(Object? value, int max) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= max &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);

  bool _key32(Object? value) {
    if (value is! String || value.isEmpty || value.length > 64) return false;
    try {
      return base64Decode(value).length == 32;
    } catch (_) {
      return false;
    }
  }

  /// A contact another device of this account added: kept here with its
  /// chat, accepted, with no routes (they come when the contact is heard).
  Future<bool> _addSyncedContact(
    ContactRecord sender, {
    required String id,
    required String accountId,
    required String alias,
    required String displayName,
    required String publicKey,
    required String? signingKey,
    required String? irohEndpointId,
    required String? accountKey,
    required HybridClock clock,
  }) async {
    final me = _requireIdentity();
    final contact = ContactRecord(
      accountId: accountId,
      deviceId: id,
      alias: alias.isEmpty ? displayName : alias,
      displayName: displayName,
      bio: '',
      relayCapable: false,
      publicKeyBase64: publicKey,
      routeHints: const [],
      safetyNumber: await _crypto.deriveSafetyNumber([
        base64Decode(me.publicKeyBase64),
        base64Decode(publicKey),
      ]),
      trustedAt: _now().toUtc(),
      signingPublicKeyBase64: signingKey,
      irohEndpointId: irohEndpointId,
      accountKeyBase64: accountKey,
      pairingState: ContactPairingState.accepted,
      syncClock: clock.encode(),
    );
    // It may have been added meanwhile.
    if (_contactByDeviceId(id) != null) return false;
    _contactSyncState?[id] = _contactStateOf(contact);
    _snapshot = _snapshot.copyWith(
      contacts: [..._snapshot.contacts, contact],
      conversations: [
        ..._snapshot.conversations,
        ConversationRecord(
          id: _crypto.conversationIdFor(id),
          kind: ConversationKind.direct,
          peerDeviceId: id,
          messages: const [],
          lastReadAt: _now(),
        ),
      ],
      reachabilityRecords: [
        ..._snapshot.reachabilityRecords,
        ContactReachabilityRecord(deviceId: id),
      ],
    );
    setStatus(
      '${contact.alias} was added from your other device '
      '${sender.deviceName ?? sender.alias}.',
    );
    return true;
  }

  /// Removals from [sender]: each contact is archived here, not erased.
  bool _takeContactRemovals(ContactRecord sender, Map<String, dynamic> event) {
    final items = event['items'];
    if (items is! List || items.length > _removalsPerEvent) return false;
    final nowMs = _now().millisecondsSinceEpoch;
    var changed = false;
    for (final item in items) {
      if (item is! Map || !_underOwnEventCap(sender.deviceId, 'contact')) {
        continue;
      }
      final id = item['d'];
      final clock = HybridClock.parse(item['clock']);
      if (id is! String ||
          id.isEmpty ||
          id.length > 160 ||
          clock == null ||
          clock.milliseconds > nowMs + HybridClock.maxAhead.inMilliseconds) {
        continue;
      }
      final contact = _contactByDeviceId(id);
      if (contact == null ||
          contact.isHiddenDevice ||
          contact.archivedByOwnDeviceAt != null) {
        continue;
      }
      // Changed here later than it was removed there: it stays.
      final held = HybridClock.parse(contact.syncClock);
      final heldMs =
          held?.milliseconds ??
          contact.trustedAt.toUtc().millisecondsSinceEpoch;
      if (clock.milliseconds <= heldMs) continue;
      _contactSyncState?.remove(id);
      _replaceContactRecord(
        contact.copyWith(
          archivedByOwnDeviceAt: _now().toUtc(),
          syncClock: clock.encode(),
        ),
      );
      setStatus(
        '${contact.alias} was removed on your other device '
        '${sender.deviceName ?? sender.alias}: kept here as archived.',
      );
      changed = true;
    }
    if (changed) _contactsSeen = _snapshot.contacts;
    return changed;
  }

  // ---- For tests --------------------------------------------------------

  @visibleForTesting
  String contactsHashForTesting() => _contactsHash();

  /// Forgets what was told about contacts, as a restart does.
  @visibleForTesting
  void forgetContactSyncStateForTesting() {
    _contactsSeen = null;
    _contactSyncState = null;
  }

  /// Drops a contact here without a removal and without telling anyone.
  @visibleForTesting
  void dropContactForTesting(String deviceId) {
    _contactSyncState?.remove(deviceId);
    _snapshot = _snapshot.copyWith(
      contacts: [
        for (final contact in _snapshot.contacts)
          if (contact.deviceId != deviceId) contact,
      ],
    );
    _contactsSeen = _snapshot.contacts;
  }

  /// Gives a contact other keys, as a new install of theirs would.
  @visibleForTesting
  void changeContactKeysForTesting(String deviceId) {
    final contact = _contactByDeviceId(deviceId)!;
    _replaceContactRecord(
      contact.copyWith(publicKeyBase64: base64Encode(List<int>.filled(32, 9))),
    );
    _contactsSeen = _snapshot.contacts;
    _contactSyncState?[deviceId] = _contactStateOf(
      _contactByDeviceId(deviceId)!,
    );
  }

  @visibleForTesting
  List<ConversationRecord> get conversationsForTesting =>
      _snapshot.conversations;

  /// Adds [contact] here without telling anyone: the state of a device
  /// whose event for it was lost on the way.
  @visibleForTesting
  Future<void> addContactWithoutTellingForTesting(ContactRecord contact) async {
    _contactSyncState?[contact.deviceId] = _contactStateOf(contact);
    _snapshot = _snapshot.copyWith(contacts: [..._snapshot.contacts, contact]);
    _contactsSeen = _snapshot.contacts;
    await _saveSnapshotSilently(notify: true);
  }
}
