part of '../email_carrier.dart';

extension _BoundedEmailReceive on EmailCarrierChannel {
  Future<bool> _readNewBatch(ImapClient client, int generation) async {
    bool current() => _started && generation == _generation;
    final manual = _requestedDownloads.keys.toSet();
    final known = {for (final m in _config.deferred) m.uid: m};
    final reconsider = _revisitDeferred;
    _revisitDeferred = false;
    if (reconsider) {
      // Apply the event to the latest committed cursor, not the config from
      // when a capacity event interrupted an in-flight batch's vault save.
      // Poison-mail parking is independent and must not be released here.
      _parkedOtherMail.removeAll(
        known.values
            .where((mail) => mail.reason == 'storage')
            .map((mail) => mail.uid),
      );
    }
    _moreReceive = false;
    final candidates = <int>{...manual, if (reconsider) ...known.keys};
    final initialLast = _config.lastUid;
    var floor = _config.deferredFloorUid;
    final initialFloor = floor;
    final free = DeferredDeltaMail.maxCount - known.length;
    // Overflow discovery stops as soon as available slots have been filled.
    // A single freed slot costs one bounded page, never the whole backlog.
    final revisiting = floor != null && free > 0;
    final backlog = revisiting ? await client.uidPageAfter(floor - 1) : const <int>[];
    candidates.addAll(backlog.where((uid) => uid <= initialLast && !known.containsKey(uid)));
    final forward = await client.uidPageAfter(initialLast);
    candidates.addAll(forward);
    _moreReceive = forward.length == 128;
    var cursor = _config;
    var entries = {...known};
    var slotsUsed = 0;
    var revisitFinished = !revisiting;
    var discoveredThrough = floor == null ? 0 : floor - 1;
    final uids = candidates.toList()..sort((a, b) {
      final aManual = manual.contains(a), bManual = manual.contains(b);
      if (aManual != bManual) return aManual ? -1 : 1;
      return a.compareTo(b);
    });
    for (var offset = 0; offset < uids.length;) {
      final external = <FetchedDeltaMail>[];
      final handled = <int>[];
      final attemptedManual = <int>{};
      var bytes = 0, decoded = 0, count = 0;
      while (offset < uids.length && count < 20) {
        if (!current()) return false;
        final uid = uids[offset];
        final requested = manual.contains(uid);
        final isBacklog = uid <= initialLast && !known.containsKey(uid) && !requested;
        if (isBacklog && slotsUsed >= free) {
          offset++;
          continue;
        }
        // Reserve enough decoded headroom for a worst-case parser result.
        if (external.isNotEmpty && decoded > 16 * 1024 * 1024) break;
        final size = await client.size(uid);
        final maxBytes = (otherMailMaxBytes?.call() ?? maxCarrierMailBytes)
            .clamp(maxCarrierMailBytes, 42 * 1024 * 1024);
        if (size != null && bytes > 0 && bytes + size > 48 * 1024 * 1024) break;
        offset++; count++;
        if (requested) attemptedManual.add(uid);
        var reason = 'unsupported';
        var keep = false;
        DeferredDeltaMail entry = entries[uid] ?? DeferredDeltaMail(uid: uid, size: (size ?? 0).clamp(0, 42 * 1024 * 1024));
        if (size != null && size >= 0 && size <= maxBytes) {
          final prefix = await client.prefix(uid);
          final carrier = prefix != null && hasCarrierPacketPrefix(prefix);
          if (!carrier && !(otherMailEnabled?.call() ?? true)) {
            // Carrier-only mode does no MIME or OpenPGP work for other mail.
          } else {
            if (!carrier && entry.from.isEmpty) {
              try {
                final header = await client.headers(uid);
                if (header != null) entry = DeferredDeltaMail.fromHeaders(uid, size, header);
              } on FormatException { /* Untrusted hint; never identity. */ }
            }
            var allowed = requested || carrier;
            if (!allowed && !_parkedOtherMail.contains(uid)) {
              final ceiling = classificationMaxBytes?.call(entry.from) ?? maxBytes;
              allowed = size <= ceiling && !(deferOtherMail?.call(size) ?? false);
              if (allowed && allowClassification != null) {
                allowed = await allowClassification!(size, entry.from);
                if (!allowed) reason = 'budget';
              } else {
                reason = 'policy';
              }
            }
            if (allowed) {
              final raw = await client.fetch(uid,
                  maxBytes: min(maxBytes, 48 * 1024 * 1024 - bytes));
              if (!current()) return false;
              if (raw != null) {
                bytes += raw.length;
                // This synchronous decoder is only entered after the small
                // packet probe, never for ordinary Delta PGP/MIME bodies.
                final mail = carrier ? CarrierMail.read(raw, _config.mailboxKey) : null;
                if (mail != null) {
                  onFrame(mail.from, mail.frame);
                  handled.add(uid);
                  entries.remove(uid);
                } else if (!carrier || (otherMailEnabled?.call() ?? true)) {
                  final fetched = FetchedDeltaMail(uid, raw, userRequested: requested);
                  if (prepareOtherMail != null) {
                    try {
                      decoded += await prepareOtherMail!(fetched);
                    } catch (_) {
                      // Parse failure is isolated below; retain the raw input.
                    }
                  }
                  external.add(fetched);
                }
              } else { keep = true; reason = 'failed'; }
            } else {
              keep = true;
              if (_parkedOtherMail.contains(uid)) reason = 'failed';
            }
          }
        } else if (requested || entries.containsKey(uid)) {
          keep = true;
          reason = 'failed';
        }
        if (keep) {
          final updated = entry.withState(_now().toUtc(), reason);
          if (entries.containsKey(uid) || entries.length < DeferredDeltaMail.maxCount) {
            entries[uid] = updated;
            if (isBacklog) slotsUsed++;
          } else {
            floor = floor == null ? uid : min(floor, uid);
          }
        }
        if (isBacklog) discoveredThrough = max(discoveredThrough, uid);
        if (uid > cursor.lastUid && forward.contains(uid)) cursor = cursor.copyWith(lastUid: uid);
      }
      if (revisiting && !revisitFinished) {
        final reachedEnd = backlog.length < 128 ||
            (backlog.isNotEmpty && backlog.last >= initialLast);
        if (slotsUsed >= free || offset >= uids.length) {
          // Filling the final slot does not imply undiscovered mail remains.
          // Clear only when this bounded page was exhausted through its last UID.
          floor = reachedEnd &&
                  (backlog.isEmpty || discoveredThrough >= backlog.last)
              ? null
              : discoveredThrough + 1;
          revisitFinished = true;
          if (floor != null && floor > initialLast) floor = null;
        }
      }
      EmailCarrierConfig position() => cursor.copyWith(
        deferred: entries.values.toList()..sort((a, b) => a.uid.compareTo(b.uid)),
        deferredFloorUid: floor, clearDeferredFloor: floor == null);
      final removed = <int, DeferredDeltaMail>{
        for (final mail in external)
          ?entries[mail.uid]?.uid: entries[mail.uid]!,
      };
      for (final mail in external) { entries.remove(mail.uid); }
      var localAttempts = 0;
      final attempts = <int, int>{};
      while (current()) {
        try {
          final consumed = await onOtherMailBatch!(external, position());
          if (consumed.length != external.length) throw const OtherMailRetryException();
          var needsCursorSave = false;
          for (var i = 0; i < external.length; i++) {
            final mail = external[i];
            if (consumed[i]) {
              handled.add(mail.uid);
              needsCursorSave = entries.remove(mail.uid) != null || needsCursorSave;
            } else if (mail.userRequested || removed.containsKey(mail.uid)) {
              // Explicit failures keep their UID and Download action.
              entries[mail.uid] = (removed[mail.uid] ?? DeferredDeltaMail(uid: mail.uid, size: mail.raw.length))
                  .withState(_now().toUtc(), 'unsupported');
              needsCursorSave = true;
            }
          }
          if (needsCursorSave) await onOtherMailBatch!(const [], position());
          break;
        } on OtherMailRetryException catch (error) {
          if (error.deferredUids.isNotEmpty || error.uid != null) {
            final affected = error.deferredUids.isNotEmpty ? error.deferredUids : [error.uid!];
            for (final uid in affected) {
              final item = external.where((m) => m.uid == uid).firstOrNull;
              if (item == null) continue;
              final tries = (attempts[uid] ?? 0) + 1;
              attempts[uid] = tries;
              if (error.deferredUids.isEmpty && tries < EmailCarrierChannel.maxOtherMailAttempts) continue;
              if (_parkedOtherMail.length >= DeferredDeltaMail.maxCount) _parkedOtherMail.remove(_parkedOtherMail.first);
              _parkedOtherMail.add(uid);
              final reason = error.deferredUids.isEmpty ? 'failed' : 'storage';
              if (entries.containsKey(uid) || entries.length < DeferredDeltaMail.maxCount) {
                entries[uid] = (removed[uid] ?? DeferredDeltaMail(uid: uid, size: item.raw.length))
                    .withState(_now().toUtc(), reason);
              } else { floor = floor == null ? uid : min(floor, uid); }
              external.remove(item);
              onOtherMailGaveUp?.call(uid);
            }
            continue; // Verified input survives; the other UIDs still commit.
          }
          if (++localAttempts >= EmailCarrierChannel.maxOtherMailAttempts) {
            for (final uid in attemptedManual) { _finishDownload(uid, false); }
            return true;
          }
          final wake = Completer<void>(); _wake = wake;
          await Future.any([wake.future, Future<void>.delayed(Duration(seconds: 1 << localAttempts))]);
        }
      }
      if (!current()) return false;
      _config = position();
      for (final uid in handled) {
        _parkedOtherMail.remove(uid);
        try { await client.delete(uid); } on ImapException { /* read-only */ }
      }
      for (final uid in attemptedManual) { _finishDownload(uid, handled.contains(uid)); }
    }
    if (uids.isEmpty && revisiting) {
      final next = cursor.copyWith(clearDeferredFloor: true);
      await onOtherMailBatch!(const [], next); _config = next;
    }
    // A handled page advances floor beyond discoveredThrough. Compare with
    // the pass's starting floor, or observe a slot actually freed this pass.
    // Continue only with progress and room; a full/parked queue stays idle.
    if (floor != null && entries.length < DeferredDeltaMail.maxCount &&
        ((initialFloor != null && discoveredThrough >= initialFloor) ||
            entries.length < known.length)) {
      _moreReceive = true;
    }
    return false;
  }

  void _finishDownload(int uid, bool success) {
    final done = _requestedDownloads.remove(uid);
    if (done == null || done.isCompleted) return;
    if (success) { done.complete(); }
    else { done.completeError(StateError('Could not download this mail. Try again.')); }
  }
}
