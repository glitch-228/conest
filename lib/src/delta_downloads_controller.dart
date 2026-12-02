part of 'messenger_controller.dart';

extension DeltaDownloadsController on MessengerController {
  bool _trustedDeltaHint(String hint) {
    final chats = deltaChats;
    var cached = _deltaTrustedHints;
    if (cached == null || !identical(cached.$1, chats)) {
      final members = {for (final c in chats.chats.values) if (c.kept) ...c.members};
      cached = (chats, {for (final p in chats.peers.values) if (p.verified || members.contains(p.fingerprint)) p.addr});
      _deltaTrustedHints = cached;
    }
    return cached.$2.contains(hint);
  }

  int _deltaClassificationCeiling(String hint) {
    if (!_trustedDeltaHint(hint)) return 64 * 1024;
    // Text and gossip need room independently of attachment presets.
    var decoded = 2 * 1024 * 1024;
    final preset = _snapshot.identity?.connectivity.autoDownloadPreset ?? AutoDownloadPreset.medium;
    for (final mime in const ['image/jpeg', 'audio/ogg', 'video/mp4', 'application/octet-stream']) {
      for (final mib in const [1, 2, 5, 10, 20]) {
        if (preset.allows(mimeType: mime, sizeBytes: mib * 1024 * 1024,
            network: _networkCostClass, verifiedContact: true)) {
          decoded = max(decoded, mib * 1024 * 1024);
        }
      }
    }
    return min(42 * 1024 * 1024, decoded * 2 + 512 * 1024);
  }

  Future<bool> _allowDeltaClassification(int size, String hint) async {
    if (!deltaChatEnabled || _networkCostClass == NetworkCostClass.offline) return false;
    if (_networkCostClass == NetworkCostClass.unmetered) return true;
    try {
      await _startDeltaChat();
      final store = await _openDeltaOutbox();
      return await store.reserveClassification(size, trusted: _trustedDeltaHint(hint));
    } catch (_) { return false; }
  }

  Future<int> _prepareDeltaMail(FetchedDeltaMail mail) {
    final epoch = _deltaEpoch;
    final result = _deltaQueue.then((_) async {
      if (!deltaChatEnabled || epoch != _deltaEpoch) return 0;
      if (!mail.prepared) {
        final protocol = await _startDeltaChat();
        if (protocol == null) return 0;
        final read = await protocol.readMail(deltaChats, mail.raw);
        if (epoch != _deltaEpoch) throw const OtherMailRetryException();
        mail.parsed = read;
        mail.prepared = true;
        mail.decodedBytes = read == null ? 32 * 1024 * 1024 :
            read.files.fold<int>(0, (sum, f) => sum + f.bytes.length) +
            read.text.length * 2 + read.headers.fields.fold<int>(0,
              (sum, field) => sum + 2 * (field.$1.length + field.$2.length)) +
            read.gossip.values.fold<int>(0, (sum, key) => sum + key.bytes.length) +
            64 * 1024;
      }
      return mail.decodedBytes;
    });
    _deltaQueue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  bool _deltaFilesAllowed(DeltaChats chats, DeltaIncoming read) {
    final author = read.signer?.fingerprintHex;
    final group = read.header('chat-group-id');
    final chat = group == null
        ? chats.chats[author]
        : chats.chats[DeltaChat.groupKey(group)];
    final trusted =
        (chats.peers[author]?.verified ?? false) ||
        ((chat?.kept ?? false) && (chat?.members.contains(author) ?? false));
    final preset =
        _snapshot.identity?.connectivity.autoDownloadPreset ??
        AutoDownloadPreset.medium;
    return read.files.every(
      (file) => preset.allows(
        mimeType: file.mimeType,
        sizeBytes: file.bytes.length,
        network: _networkCostClass,
        verifiedContact: trusted,
      ),
    );
  }

  void _setDeltaMailCursor(EmailCarrierConfig cursor) {
    final current = emailCarrierConfig;
    if (current == null || !current.sameMailboxAs(cursor)) {
      throw const OtherMailRetryException();
    }
    _snapshot = _snapshot.copyWith(
      carrierAccounts: {
        ..._snapshot.carrierAccounts,
        TransportKind.deltaChat.name: current
            .copyWith(
              uidValidity: cursor.uidValidity,
              lastUid: cursor.lastUid,
              deferred: cursor.deferred,
              deferredFloorUid: cursor.deferredFloorUid,
              clearDeferredFloor: cursor.deferredFloorUid == null,
            )
            .toJson(),
      },
    );
  }

  Future<List<bool>> _onDeltaMailBatch(
    List<FetchedDeltaMail> mails,
    EmailCarrierConfig cursor,
  ) async {
    if (!deltaChatEnabled || mails.isEmpty) {
      await _saveDeltaMailPosition(cursor);
      return List.filled(mails.length, false);
    }
    final consumed = <bool>[];
    final step = await _deltaRun(
      (protocol, chats) async {
        var next = chats;
        final outgoing = <DeltaOutgoingMail>[];
        final deferred = <int>[];
        for (final mail in mails) {
          final step = await protocol.receiveParsed(
            next,
            mail.prepared ? mail.parsed : await protocol.readMail(next, mail.raw),
            filesAllowed: (read) =>
                mail.userRequested || _deltaFilesAllowed(next, read),
          );
          if (step.deferred) deferred.add(mail.uid);
          if (step.retry) throw OtherMailRetryException(uid: mail.uid);
          next = step.chats;
          consumed.add(step.consumed);
          outgoing.addAll(step.mails);
        }
        if (deferred.isNotEmpty) {
          throw OtherMailRetryException(deferredUids: deferred);
        }
        return DeltaStep(
          next,
          mails: outgoing,
          consumed: consumed.any((value) => value),
        );
      },
      retryMailOnSaveFailure: true,
      mailCursor: cursor,
    );
    if (step == null) throw const OtherMailRetryException();
    return consumed;
  }

  bool _sameDeltaDeferred(EmailCarrierConfig a, EmailCarrierConfig b) {
    if (a.deferred.length != b.deferred.length) return false;
    for (var i = 0; i < a.deferred.length; i++) {
      final x = a.deferred[i], y = b.deferred[i];
      if (x.uid != y.uid || x.size != y.size || x.reason != y.reason || x.firstSeen != y.firstSeen) return false;
    }
    return a.uidValidity == b.uidValidity;
  }

  Future<void> _saveDeltaMailPosition(EmailCarrierConfig cursor) async {
    final old = emailCarrierConfig;
    if (old == null || !old.sameMailboxAs(cursor)) throw const OtherMailRetryException();
    final sameDeferred = _sameDeltaDeferred(old, cursor);
    if (sameDeferred && old.lastUid == cursor.lastUid && old.deferredFloorUid == cursor.deferredFloorUid) return;
    if (!sameDeferred && deltaChatEnabled) {
      await _saveDeltaChats(_withDeferredDeltaMails(deltaChats, cursor), mailCursor: cursor);
    } else {
      _setDeltaMailCursor(cursor);
      // Nothing can be deleted on this path. Coalesce cursor-only writes.
      unawaited(_saveSnapshotSilently(notify: false, debounce: true).catchError((Object _) {
        recordError('delta', 'The email cursor could not be saved.');
      }));
    }
  }

  String _deferredDeltaKey(EmailCarrierConfig cursor, int uid) {
    var cached = _deltaDeferredNamespace;
    if (cached == null || !identical(cached.$1, cursor)) {
      cached = (cursor, attachmentStorageKey('${cursor.mail}/${base64Url.encode(cursor.mailboxKey)}'));
      _deltaDeferredNamespace = cached;
    }
    return 'deferred:${cached.$2}/${cursor.uidValidity}/$uid';
  }

  DeltaChats _withDeferredDeltaMails(DeltaChats chats, EmailCarrierConfig cursor) {
    final previous = chats.chats;
    final next = {...previous}..removeWhere((key, _) => key.startsWith('deferred:'));
    var changed = false;
    for (final mail in cursor.deferred) {
      final key = _deferredDeltaKey(cursor, mail.uid);
      final old = previous[key];
      next[key] = old ?? DeltaChat(
        key: key, members: const [], name: 'Delta Chat', left: true,
        messages: [DeltaChatMessage(id: key, author: '', text: '',
          at: mail.firstSeen ?? _now().toUtc(), deferredUid: mail.uid)],
      );
      changed = changed || old == null;
    }
    if (!changed && next.length == previous.length) return chats;
    return chats.copyWith(chats: next);
  }

  DeferredDeltaMail? deferredDeltaMailFor(DeltaChatMessage message) {
    final config = emailCarrierConfig;
    if (config == null || message.deleted || message.deferredUid == null ||
        message.id != _deferredDeltaKey(config, message.deferredUid!)) { return null; }
    return config.deferred.where((m) => m.uid == message.deferredUid).firstOrNull;
  }

  Future<void> downloadDeltaMail(DeltaChatMessage message) async {
    final mail = deferredDeltaMailFor(message);
    final config = emailCarrierConfig;
    final channel = _emailChannel;
    final validity = config?.uidValidity;
    if (mail == null || validity == null || channel == null) {
      throw StateError('This mail is no longer available.');
    }
    await channel.downloadDeferred(validity, mail.uid);
  }
}
