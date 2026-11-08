part of 'messenger_controller.dart';

/// "Verified" between the account's devices (M33 P1): a device says it
/// compared a contact's keys with the contact. A contact shows as verified
/// only while some mark for its **current keys** was made by this device or
/// by a device that is in the account's current list and not removed. That
/// is worked out when asked, never stored as a flag, so removing a device
/// drops its marks on every device at once and a change of the contact's
/// keys drops all of them, with nothing to reset. A mark is accepted only
/// from the device it is about, and is never passed on.
extension OwnDeviceVerifyController on MessengerController {
  static const int _marksPerEvent = 64;

  /// The keys' fingerprint a mark is for.
  String _verifyKeysOf(ContactRecord contact) =>
      MessengerController._keyFingerprint(contact);

  /// Whether [mark] counts now: made by this device or one of the account's
  /// devices that is still in its list.
  bool _markCounts(ContactVerification mark) {
    final me = identity;
    if (me == null) return false;
    if (mark.byDeviceId == me.deviceId) return true;
    final list = accountDevices;
    return list != null &&
        list.deviceFor(mark.byDeviceId) != null &&
        !list.revoked.containsKey(mark.byDeviceId);
  }

  /// The marks that count for [contact]'s current keys.
  List<ContactVerification> _countingMarks(ContactRecord contact) {
    final keys = _verifyKeysOf(contact);
    return [
      for (final mark in contact.verifications)
        if (mark.keyHash == keys && _markCounts(mark)) mark,
    ];
  }

  /// Whether the contact counts as verified: some device of this account
  /// compared the keys the contact has now.
  bool isContactVerified(String contactDeviceId) {
    final contact = _contactByDeviceId(contactDeviceId);
    return contact != null && _countingMarks(contact).isNotEmpty;
  }

  /// Names of the devices that compared the contact's keys (this device
  /// as "This device").
  List<String> contactVerifiedOn(String contactDeviceId) {
    final contact = _contactByDeviceId(contactDeviceId);
    if (contact == null) return const [];
    final me = identity;
    return [
      for (final mark in _countingMarks(contact))
        if (mark.byDeviceId == me?.deviceId)
          'This device'
        else
          accountDevices?.deviceFor(mark.byDeviceId)?.name ?? mark.byDeviceId,
    ];
  }

  ContactRecord _withMark(
    ContactRecord contact,
    String deviceId,
    ContactVerification? mark,
  ) {
    final marks = [
      for (final held in contact.verifications)
        if (held.byDeviceId != deviceId) held,
      ?mark,
    ];
    // Past the bound the oldest go.
    while (marks.length > ContactVerification.maxPerContact) {
      marks.removeAt(0);
    }
    return contact.copyWith(verifications: marks);
  }

  /// The user compared the safety numbers with the contact: this device
  /// vouches for the keys it has now, and tells the others.
  Future<void> markContactVerified(String contactDeviceId) async {
    final me = _requireIdentity();
    final contact = _contactByDeviceId(contactDeviceId);
    if (contact == null || contact.isHiddenDevice || contact.isArchived) {
      throw ArgumentError('No such contact.');
    }
    final keys = _verifyKeysOf(contact);
    _replaceContactRecord(
      _withMark(
        contact,
        me.deviceId,
        ContactVerification(
          byDeviceId: me.deviceId,
          keyHash: keys,
          at: _now().toUtc(),
        ),
      ),
    );
    await _saveSnapshotSilently(notify: true);
    _syncToOwnDevices({
      'type': 'verify',
      'items': [
        {'c': contact.deviceId, 'k': keys, 'on': true},
      ],
    }, to: _speaksSyncV2);
  }

  /// The user takes this device's mark back: the other devices' marks stay.
  Future<void> clearContactVerification(String contactDeviceId) async {
    final me = _requireIdentity();
    final contact = _contactByDeviceId(contactDeviceId);
    if (contact == null) return;
    _replaceContactRecord(_withMark(contact, me.deviceId, null));
    await _saveSnapshotSilently(notify: true);
    _syncToOwnDevices({
      'type': 'verify',
      'items': [
        {'c': contact.deviceId, 'k': _verifyKeysOf(contact), 'on': false},
      ],
    }, to: _speaksSyncV2);
  }

  /// [sender], one of this account's confirmed devices, says which contacts
  /// it compared (and which it no longer vouches for). Only its own marks:
  /// nobody says it for another device.
  bool _takeVerify(ContactRecord sender, Map<String, dynamic> event) {
    final items = event['items'];
    if (items is! List ||
        items.length > _marksPerEvent ||
        !_underOwnEventCap(sender.deviceId, 'verify')) {
      return false;
    }
    var changed = false;
    for (final item in items) {
      if (item is! Map) continue;
      final id = item['c'];
      final keys = item['k'];
      final on = item['on'];
      if (id is! String ||
          id.length > 160 ||
          keys is! String ||
          keys.isEmpty ||
          keys.length > 64 ||
          on is! bool) {
        continue;
      }
      final contact = _contactByDeviceId(id);
      if (contact == null || contact.isHiddenDevice || contact.isArchived) {
        continue;
      }
      if (on) {
        // For keys the contact does not have now: stale, not kept.
        if (keys != _verifyKeysOf(contact)) continue;
        final held = contact.verifications
            .where((mark) => mark.byDeviceId == sender.deviceId)
            .firstOrNull;
        if (held != null && held.keyHash == keys) continue;
        _replaceContactRecord(
          _withMark(
            contact,
            sender.deviceId,
            ContactVerification(
              byDeviceId: sender.deviceId,
              keyHash: keys,
              at: _now().toUtc(),
            ),
          ),
        );
        changed = true;
      } else if (contact.verifications.any(
        (mark) => mark.byDeviceId == sender.deviceId,
      )) {
        _replaceContactRecord(_withMark(contact, sender.deviceId, null));
        changed = true;
      }
    }
    return changed;
  }

  @visibleForTesting
  String contactKeyHashForTesting(String contactDeviceId) =>
      _verifyKeysOf(_contactByDeviceId(contactDeviceId)!);

  /// This device's own marks, said to [device] (not the marks of others).
  void _sendOwnVerificationsTo(ContactRecord device) {
    final me = identity;
    if (me == null || !_speaksSyncV2(device)) return;
    final items = <Map<String, Object?>>[];
    for (final contact in _snapshot.contacts) {
      if (contact.isHiddenDevice || contact.isArchived) continue;
      final keys = _verifyKeysOf(contact);
      final mine = contact.verifications.any(
        (mark) => mark.byDeviceId == me.deviceId && mark.keyHash == keys,
      );
      if (mine) items.add({'c': contact.deviceId, 'k': keys, 'on': true});
      if (items.length >= _marksPerEvent) break;
    }
    if (items.isEmpty) return;
    _syncToOwnDevices({
      'type': 'verify',
      'items': items,
    }, only: device.deviceId);
  }
}
