part of 'messenger_controller.dart';

/// The current date limits, bound to the profile and device list that opened
/// the editor. No mode or disabled category can be enabled here.
final class LinkedHistoryEditor {
  LinkedHistoryEditor._(this._controller, IdentityRecord me)
    : _profile = _controller._contactApprovalOwner,
      _owner = _controller._directInboxOwner,
      _devices = me.accountDeviceList,
      _before = me.connectivity.ownDeviceSync;

  final MessengerController _controller;
  final Object? _profile;
  final Object _owner;
  final Object? _devices;
  final OwnDeviceSyncPrefs _before;

  int get days => _before.windowDays;
  bool get savedAll => _before.amount(SyncCategory.saved) == SyncAmount.all;

  bool get _sameOwner =>
      !_controller._disposed &&
      identical(_owner, _controller._directInboxOwner);
  bool get _sameView =>
      _sameOwner &&
      identical(_profile, _controller._contactApprovalOwner) &&
      identical(_devices, _controller.identity?.accountDeviceList);
  bool get current =>
      _sameView &&
      _controller._pendingHistoryLimits == null &&
      identical(_before, _controller.identity?.connectivity.ownDeviceSync);

  bool expands(int period, bool unlimitedSaved) =>
      period > days || (unlimitedSaved && !savedAll);

  /// Returns false for a retired or unsupported edit. A write failure throws.
  Future<bool> save(
    int period,
    bool unlimitedSaved, {
    bool confirmed = false,
  }) async {
    if (!current ||
        (period != 7 && period != 30) ||
        (expands(period, unlimitedSaved) && !confirmed)) {
      return false;
    }
    if (period == days && unlimitedSaved == savedAll) return true;
    final next = _before
        .withWindowDays(period)
        .withCategory(
          SyncCategory.saved,
          unlimitedSaved ? SyncAmount.all : SyncAmount.recent,
        );
    final pending = _PendingHistoryLimits(
      next,
      _before
          .withWindowDays(min(days, period))
          .withCategory(
            SyncCategory.saved,
            savedAll && unlimitedSaved ? SyncAmount.all : SyncAmount.recent,
          ),
    );
    final c = _controller;
    c._pendingHistoryLimits = pending;
    c._setHistoryLimits(next);
    bool ownsWrite() =>
        _sameOwner &&
        identical(c._pendingHistoryLimits, pending) &&
        identical(c.identity?.connectivity.ownDeviceSync, next);
    try {
      await c._saveSnapshotSilently(notify: false);
      return ownsWrite() && _sameView;
    } catch (_) {
      if (ownsWrite()) c._setHistoryLimits(_before);
      rethrow;
    } finally {
      if (identical(c._pendingHistoryLimits, pending)) {
        c._pendingHistoryLimits = null;
        if (!c._disposed) c.notifyListeners();
      }
    }
  }
}

final class _PendingHistoryLimits {
  _PendingHistoryLimits(this.choice, this.conservative);
  final OwnDeviceSyncPrefs choice;
  final OwnDeviceSyncPrefs conservative;
}

extension LinkedHistoryPreferences on MessengerController {
  LinkedHistoryEditor? get linkedHistoryEditor {
    final me = identity;
    if (me == null ||
        _disposed ||
        _contactApprovalOwner == null ||
        _pendingHistoryLimits != null) {
      return null;
    }
    final prefs = me.connectivity.ownDeviceSync;
    if (prefs.mode != OwnDeviceSyncMode.custom ||
        prefs.amount(SyncCategory.messages) != SyncAmount.recent ||
        !prefs.allows(SyncCategory.saved) ||
        (prefs.windowDays != 7 && prefs.windowDays != 30) ||
        prefs.categories.entries.any(
          (e) =>
              e.key != SyncCategory.messages &&
              e.key != SyncCategory.saved &&
              e.value == SyncAmount.recent,
        )) {
      return null;
    }
    final list = accountDevices;
    if (list == null ||
        list.revoked.containsKey(me.deviceId) ||
        !list.devices.any((d) => d.deviceId == me.deviceId) ||
        !list.devices.any(
          (d) =>
              d.deviceId != me.deviceId &&
              !list.revoked.containsKey(d.deviceId),
        )) {
      return null;
    }
    return LinkedHistoryEditor._(this, me);
  }

  void _setHistoryLimits(OwnDeviceSyncPrefs prefs) {
    final me = _requireIdentity();
    _snapshot = _snapshot.copyWith(
      identity: me.copyWith(
        connectivity: me.connectivity.copyWith(ownDeviceSync: prefs),
      ),
    );
  }

  // Serial vault writes snapshot the candidate immediately. Apply any tighter
  // limit now but don't admit older pages before a successful write.
  OwnDeviceSyncPrefs _effectiveHistoryLimits(IdentityRecord me) {
    final choice = me.connectivity.ownDeviceSync;
    final pending = _pendingHistoryLimits;
    return pending != null && identical(choice, pending.choice)
        ? pending.conservative
        : choice;
  }
}
