part of 'messenger_controller.dart';

extension DeltaOutboxController on MessengerController {
  Set<String> get _publishedDeltaJobs => {
    for (final id in (_deltaConfig?['outboxJobs'] is List
        ? _deltaConfig!['outboxJobs'] as List : const []).take(64))
      if (id is String && RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id)) id,
  };

  Future<DeltaOutboxStore> _openDeltaOutbox() {
    if (_deltaOutboxIOSuspended ||
        (_deltaOutboxIORetryAt?.isAfter(_now()) ?? false)) {
      return Future.error(StateError('Delta outgoing storage is waiting.'));
    }
    final existing = _deltaOutboxOpening;
    if (existing != null) return existing;
    late final Future<DeltaOutboxStore> opening;
    opening = () async {
    final epoch = _deltaEpoch;
    final email = emailCarrierConfig;
    final protocol = _deltaProtocol;
    if (email == null || protocol == null) throw StateError('Delta Chat is off.');
    final account = attachmentStorageKey('${email.mail}/${base64Url.encode(email.mailboxKey)}/${protocol.fingerprint}');
    final location = await _vaultStore.deltaOutboxStore(account);
    final store = DeltaOutboxStore(location.directory, location.key, account,
      now: _now,
      canAllocate: (bytes) async {
        final capacity = await _storageCapacityProvider(location.directory.path);
        return _canAllocateStorage(capacity, bytes);
      });
    try {
      await store.open(_publishedDeltaJobs);
      if (_disposed || epoch != _deltaEpoch || !deltaChatEnabled ||
          !(emailCarrierConfig?.sameMailboxAs(email) ?? false)) {
        await store.close();
        throw StateError('The Delta account changed.');
      }
      _deltaOutbox = store;
      final legacy = DeltaControlMail.restore(_deltaConfig?['outbox']);
      if (legacy.isNotEmpty) {
        final drafts = <DeltaMailDraft>[];
        for (final mail in legacy) {
          final parsed = await DeltaMail.read(Uint8List.fromList(latin1.encode(mail.mail)), protocol.key);
          if (epoch != _deltaEpoch) throw StateError('The Delta account changed.');
          final group = parsed?.header('chat-group-id');
          final peer = deltaChats.peers.values.where((p) => mail.to.contains(p.addr)).firstOrNull;
          drafts.add(DeltaMailDraft(to: mail.to, body: mail.mail,
            chat: group == null ? peer?.fingerprint ?? 'legacy:${mail.to.first}' : DeltaChat.groupKey(group),
            remote: false));
        }
        final staged = await store.prepare(drafts, legacyMigration: true);
        try {
          if (epoch != _deltaEpoch) throw StateError('The Delta account changed.');
          await _saveDeltaChats(deltaChats, outgoing: staged);
        } catch (_) {
          await store.abort(staged);
          rethrow;
        }
        await store.publish(staged);
      }
      await _applyDeltaSendFailures();
      return store;
    } catch (_) {
      await store.close();
      if (epoch == _deltaEpoch) { _deltaOutbox = null; _deltaOutboxOpening = null; }
      rethrow;
    }
  }().catchError((Object error, StackTrace stack) {
    if (identical(_deltaOutboxOpening, opening)) {
      _deltaOutboxOpening = null;
    }
    Error.throwWithStackTrace(error, stack);
  });
    return _deltaOutboxOpening = opening;
  }

  Future<DeltaOutboxStage?> _prepareDeltaOutgoing(DeltaStep step, {required bool remote}) async {
    if (step.mails.isEmpty) return null;
    try {
      final store = await _openDeltaOutbox();
      return await store.prepare([
        for (final mail in step.mails) DeltaMailDraft(
          to: mail.to, body: mail.mail,
          chat: mail.chatKey ?? step.chatKey ?? 'reply:${mail.to.first}',
          messageId: mail.messageId,
          remote: remote),
      ]);
    } catch (_) {
      if (!remote) rethrow;
      // An outgoing spool failure is never an incoming delivery failure.
      return DeltaOutboxStage(_publishedDeltaJobs, {}, [
        for (final mail in step.mails)
          DeltaMailFailure(mail.chatKey ?? step.chatKey ?? 'reply',
            mail.messageId, 'replyStorage', _now()),
      ]);
    }
  }

  Future<void> _publishDeltaOutgoing(DeltaOutboxStage stage) async {
    final store = _deltaOutbox;
    if (store != null && store.ownsStage(stage)) {
      try { await store.publish(stage); } catch (_) {
        recordError('delta', 'Outgoing Delta mail metadata could not be updated.');
      }
    }
    for (final failure in stage.failures) { _deltaFailedChats.add(failure.chat); }
    await _applyDeltaSendFailures();
  }

  Future<void> _applyDeltaSendFailures() async {
    final failures = _deltaOutbox?.failures ?? const <DeltaMailFailure>[];
    final previousFailures = _deltaFailedChats.toSet();
    _deltaFailedChats..clear()..addAll([
      for (final failure in failures) failure.chat,
      for (final failure in _persistedDeltaFailures()) failure.chat,
    ]);
    var chats = deltaChats;
    final old = chats;
    for (final failure in failures) {
      _deltaFailedChats.add(failure.chat);
      final id = failure.messageId;
      if (id != null) {
        final message = chats.chats[failure.chat]?.messages.where((m) => m.id == id).firstOrNull;
        if (message != null && message.state != DeltaMessageState.failed) chats = chats.markFailed(failure.chat, id);
      }
    }
    if (!identical(old, chats)) await _saveDeltaChats(chats);
    if (_deltaFailedChats.any((chat) => !previousFailures.contains(chat))) {
      setStatus('A Delta Chat message could not be sent.');
    }
  }

  int get pendingDeltaOutgoingCount => _deltaOutbox?.jobs.length ?? _publishedDeltaJobs.length;

  @visibleForTesting
  DateTime? get deltaOutgoingNextDeadlineForTesting => _deltaOutbox?.nextDeadline;

  bool get deltaSmtpSignInRequired => emailCarrierConfig?.smtpAuthSuspended ?? false;

  bool deltaSendFailed(String chatKey) => _deltaFailedChats.contains(chatKey);

  List<DeltaMailFailure> _persistedDeltaFailures() {
    final rows = _deltaConfig?['outboxFailures'];
    if (rows is! List) return const [];
    final result = <DeltaMailFailure>[];
    for (final row in rows.take(64)) {
      if (row is! Map) continue;
      final chat = row['chat'], message = row['message'], reason = row['reason'], date = row['at'];
      if (chat is! String || chat.length > 512 || reason is! String || reason.length > 64 ||
          date is! String || date.length > 40 ||
          (message != null && (message is! String || message.length > 256))) {
        continue;
      }
      final at = DateTime.tryParse(date);
      if (at != null && _now().difference(at) <= const Duration(days: 7)) {
        result.add(DeltaMailFailure(chat, message as String?, reason, at));
      }
    }
    return result;
  }

  List<Map<String, dynamic>> _deltaFailureHistory(List<DeltaMailFailure> added) {
    final result = <Map<String, dynamic>>[];
    var bytes = 0;
    for (final failure in [..._persistedDeltaFailures(), ...added].reversed) {
      if (result.length >= 64) break;
      final row = failure.toJson();
      final size = utf8.encode(jsonEncode(row)).length;
      if (size > 48 * 1024 - bytes) continue;
      result.add(row); bytes += size;
    }
    return result.reversed.toList();
  }

  void _retryDeltaControls({bool added = false, bool force = false}) {
    if (_disposed || !deltaChatEnabled || !conestActive || _emailChannel == null ||
        _emailChannel!.state == EmailCarrierState.stopped ||
        _deltaOutboxIOSuspended) {
      return;
    }
    if (!added && !force && _deltaControlRetry != null) return;
    final due = _emailChannel!.smtpAuthSuspended
        ? _deltaOutbox?.nextExpiry : _deltaOutbox?.nextDeadline;
    if (_deltaOutbox != null && due == null) return;
    // Incoming batches do not cancel a failed job's backoff.
    if (!force && _deltaControlRetry != null &&
        (!added || due == null || !(due.isBefore(_deltaOutboxWakeAt ?? due)))) {
      return;
    }
    if (_deltaControlSending) return;
    _deltaControlRetry?.cancel();
    final now = _now();
    var at = due == null || due.isBefore(now) ? now : due;
    final retry = _deltaOutboxIORetryAt;
    if (retry != null && retry.isAfter(at)) at = retry;
    _deltaOutboxWakeAt = at;
    _deltaControlRetry = Timer(at.difference(now), () {
      _deltaControlRetry = null;
      _deltaOutboxWakeAt = null;
      unawaited(_drainDeltaControls());
    });
  }

  Future<void> _drainDeltaControls() async {
    if (_deltaControlSending) return;
    _deltaControlSending = true;
    final epoch = _deltaEpoch;
    try {
      final opened = _deltaQueue.then((_) => _openDeltaOutbox());
      _deltaQueue = opened.then((_) {}, onError: (Object _) {});
      final store = await opened;
      for (var i = 0; i < DeltaOutboxStore.maxJobs; i++) {
        if (_disposed || epoch != _deltaEpoch || !deltaChatEnabled || !conestActive) return;
        final channel = _emailChannel;
        if (channel == null || channel.state == EmailCarrierState.stopped) return;
        final ready = _deltaQueue.then((_) => store.next());
        _deltaQueue = ready.then((_) {}, onError: (Object _) {});
        final turn = await ready;
        if (turn == null) break;
        if (channel.smtpAuthSuspended) break;
        try {
          final body = await store.body(turn.job);
          await channel.sendMail(turn.to, body, stillWanted: () =>
            !_disposed && epoch == _deltaEpoch && deltaChatEnabled && conestActive &&
            identical(channel, _emailChannel));
          await _deltaOutboxOutcome(epoch, () => store.accepted(turn));
        } on LimiterRefused catch (error) {
          await _deltaOutboxOutcome(epoch, () => store.retry(turn, limiterWait: error.retryIn ?? const Duration(seconds: 30)));
        } on SmtpException catch (error) {
          if (error.authenticationFailure) return;
          if (error.permanentFailure) {
            if (error.stage == SmtpStage.data && turn.to.length > 1 && !turn.job.split) {
              await _deltaOutboxOutcome(epoch, () => store.split(turn));
            } else {
              await _deltaOutboxOutcome(epoch, () => store.rejected(turn, recipient: error.recipient));
            }
          } else {
            if (error.recipient != null && turn.to.length > 1) {
              await _deltaOutboxOutcome(epoch, () => store.split(turn));
              await _deltaOutboxOutcome(epoch, () => store.retry(DeltaMailTurn(turn.job, [error.recipient!])));
            } else { await _deltaOutboxOutcome(epoch, () => store.retry(turn)); }
          }
        } on FormatException {
          await _deltaOutboxOutcome(epoch, () => store.rejected(turn, reason: 'payload'));
        } catch (_) {
          if (_disposed || epoch != _deltaEpoch) return;
          await _deltaOutboxOutcome(epoch, () => store.retry(turn));
        }
      }
      final changed = _deltaQueue.then((_) => _applyDeltaSendFailures());
      _deltaQueue = changed.then((_) {}, onError: (Object _) {});
      await changed;
    } catch (_) {
      if (!_disposed && epoch == _deltaEpoch) {
        _deltaOutboxIOFailures++;
        _deltaOutboxIOSuspended = _deltaOutboxIOFailures >= 8;
        _deltaOutboxIORetryAt = _now().add(Duration(seconds: min(1800, 30 * (1 << min(_deltaOutboxIOFailures - 1, 6)))));
        recordError('delta', 'Outgoing Delta mail could not be read.');
      }
    } finally {
      if (epoch == _deltaEpoch) {
        _deltaControlSending = false;
        if (!_disposed) _retryDeltaControls();
      }
    }
  }

  Future<void> _deltaOutboxOutcome(int epoch, Future<void> Function() outcome) {
    final result = _deltaQueue.then((_) async {
      if (epoch == _deltaEpoch && !_disposed) {
        await outcome();
        final config = _deltaConfig;
        final store = _deltaOutbox;
        if (config != null && store != null) {
          _snapshot = _snapshot.copyWith(carrierAccounts: {
            ..._snapshot.carrierAccounts,
            'deltaChats': {...config, 'outboxJobs': [for (final job in store.jobs) job.id]},
          });
          // Removal is already durable in the side store. The next state
          // checkpoint also prunes these bounded snapshot IDs.
        }
      }
    });
    _deltaQueue = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<void> retryDeltaOutgoing() async {
    _deltaOutboxIOFailures = 0;
    _deltaOutboxIORetryAt = null;
    _deltaOutboxIOSuspended = false;
    final config = emailCarrierConfig;
    if (config == null) return;
    _emailChannel?.resumeSmtpAuthentication();
    _snapshot = _snapshot.copyWith(carrierAccounts: {
      ..._snapshot.carrierAccounts,
      TransportKind.deltaChat.name: config.copyWith(smtpAuthSuspended: false).toJson(),
    });
    await _saveSnapshotSilently(notify: true);
    _retryDeltaControls(force: true);
  }

  Future<void> _stopDeltaOutgoing({bool delete = false, bool markFailed = false}) async {
    final savedConfig = _deltaConfig;
    final savedEmail = emailCarrierConfig;
    final published = _publishedDeltaJobs;
    final epoch = ++_deltaEpoch;
    _deltaStarting = null;
    _deltaControlSending = false;
    _deltaControlRetry?.cancel(); _deltaControlRetry = null;
    _deltaOutboxWakeAt = null;
    final opening = _deltaOutboxOpening;
    _deltaOutboxOpening = null;
    var store = _deltaOutbox;
    _deltaOutbox = null;
    if (opening != null) {
      try { await opening; } catch (_) { /* opening was invalidated */ }
    }
    if (markFailed && store == null) {
      final account = savedConfig?['outboxAccount'];
      if (account is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(account)) {
        try {
          final location = await _vaultStore.deltaOutboxStore(account);
          store = DeltaOutboxStore(location.directory, location.key, account, now: _now);
          await store.open(published);
        } catch (_) {
          recordError('delta', 'The replaced email account has unreadable outgoing mail.');
        }
      }
    }
    if (markFailed) {
      final retiring = store;
      final saved = _deltaQueue.then((_) async {
        if (epoch != _deltaEpoch || savedEmail == null ||
            !(emailCarrierConfig?.sameMailboxAs(savedEmail) ?? false)) return;
        final retiringConfig = _deltaConfig;
        await retiring?.reconcilePublication(_publishedDeltaJobs);
        var chats = deltaChats;
        for (final job in retiring?.retainedJobs ?? const <DeltaMailJob>[]) {
          if (job.messageId != null) { chats = chats.markFailed(job.chat, job.messageId!); }
        }
        for (final failure in retiring?.failures ?? const <DeltaMailFailure>[]) {
          if (failure.messageId != null) { chats = chats.markFailed(failure.chat, failure.messageId!); }
        }
        final config = _deltaConfig;
        if (config != null) {
          _snapshot = _snapshot.copyWith(carrierAccounts: {
            ..._snapshot.carrierAccounts,
            'deltaChats': {...config, 'outboxJobs': const [], 'outbox': const [], 'outboxAccount': null},
          });
        }
        try {
          await _saveDeltaChats(chats);
        } catch (_) {
          if (retiringConfig != null) {
            _snapshot = _snapshot.copyWith(carrierAccounts: {
              ..._snapshot.carrierAccounts, 'deltaChats': retiringConfig,
            });
          }
          if (retiring != null) {
            _deltaOutbox = retiring;
            _deltaOutboxOpening = Future.value(retiring);
          }
          _retryDeltaControls(force: true);
          rethrow;
        }
      });
      _deltaQueue = saved.then((_) {}, onError: (Object _) {});
      await saved;
    }
    await store?.close(delete: delete);
    if (epoch == _deltaEpoch) _deltaFailedChats.clear();
  }

  void _onDeltaSmtpAuthFailure(EmailCarrierConfig source) {
    final current = emailCarrierConfig;
    final channel = _emailChannel;
    if (current == null || channel == null || !current.sameMailboxAs(source)) return;
    _deltaControlRetry?.cancel(); _deltaControlRetry = null;
    _deltaOutboxWakeAt = null;
    _snapshot = _snapshot.copyWith(carrierAccounts: {
      ..._snapshot.carrierAccounts,
      TransportKind.deltaChat.name: current.copyWith(smtpAuthSuspended: true).toJson(),
    });
    setStatus('Email sign-in failed. Update the account credentials to send again.');
    unawaited(_saveSnapshotSilently(notify: true, debounce: true).catchError((Object _) {}));
    _retryDeltaControls();
  }

  Future<void> _clearDeltaRuntime({bool delete = false}) async {
    await _stopDeltaOutgoing(delete: delete);
    _deltaProtocol = null; _deltaStarting = null;
    _deltaAvatars.clear(); _deltaDeferredNamespace = null; _deltaTrustedHints = null;
    _emailConfigCache = null;
    _deltaChatsCache = null; _deltaIndexedChats = null;
    _deltaReferencedChats = null;
    _deltaDescriptorIndex.clear(); _deltaIdsByCacheName.clear();
    _deltaConestDescriptors.clear();
    _deltaConestConversationsFrom = null; _deltaConestArchivesFrom = null;
    final cache = _deltaFileCache; _deltaFileCache = null;
    try { await (await cache)?.whenIdle(); } catch (_) { /* failed opener */ }
    _deltaOutboxIOFailures = 0; _deltaOutboxIORetryAt = null; _deltaOutboxIOSuspended = false;
  }
}
