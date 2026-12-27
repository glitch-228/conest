import 'dart:async';

import 'group_history_event.dart';
import 'group_history_journal.dart';
import 'account/account_model.dart';
import 'group_accounts.dart';
import 'group_membership_history.dart';
import 'isolated_group_pulls.dart';
import 'models.dart';

const groupSyncPageSize = 32;

class GroupSyncCursor {
  const GroupSyncCursor({
    required this.authorDeviceId,
    required this.afterSequence,
  });
  final String authorDeviceId;
  final int afterSequence;
}

class GroupSyncInventoryEntry {
  const GroupSyncInventoryEntry({
    required this.eventId,
    required this.authorDeviceId,
    required this.sequence,
  });
  final String eventId;
  final String authorDeviceId;
  final int sequence;
}

class GroupSyncInventory {
  GroupSyncInventory({
    required List<GroupSyncInventoryEntry> entries,
    required this.next,
  }) : entries = List.unmodifiable(entries);
  final List<GroupSyncInventoryEntry> entries;
  final GroupSyncCursor? next;
}

/// Implement this interface using encrypted, group-scoped peer envelopes.
/// The network adapter must bind requesterDeviceId to its authenticated sender,
/// never to an identity supplied in an untrusted request body.
abstract interface class GroupHistoryExchange {
  Future<List<GroupHistoryEvent>> membershipPage(
    String requesterDeviceId, {
    String? afterEventId,
  });
  Future<GroupSyncInventory> inventory(
    String requesterDeviceId, {
    GroupSyncCursor? cursor,
  });
  Future<List<GroupHistoryEvent>> events(
    String requesterDeviceId,
    List<String> ids,
  );
}

/// Optional: a peer that also serves the device lists a membership record
/// pins by digest (accounts mode). A peer without it is asked for nothing.
abstract interface class DeviceListExchange {
  Future<List<AccountDeviceList>> deviceLists(
    String requesterDeviceId,
    List<String> digests,
  );
}

/// Durable, transport-independent catch-up. Journal contents are the persisted
/// progress: an interrupted exchange restarts metadata paging but requests only
/// missing events. A carrier need not be the author or the group owner.
///
/// The controller still owns local group-removal state and payload projection
/// (edit ownership, receipt targets, etc.). Construct this only for an approved
/// group, and stop using it when the local group is explicitly removed.
class GroupHistoryReplica implements GroupHistoryExchange, DeviceListExchange {
  GroupHistoryReplica._(
    this.journal,
    this.localDeviceId,
    this._membership, {
    this.beforeAppend,
    this.onImported,
    this.missingLists = const [],
  });

  /// Told of every event that became durable here (once each): the account's
  /// other devices hear of it.
  final void Function(GroupHistoryEvent event)? onImported;

  /// Called before a membership record is appended to the journal: the
  /// device lists it pins must be durable first, or a restart could not
  /// rebuild the history.
  final Future<void> Function()? beforeAppend;

  /// Digests of device lists the retained records pin that are not held
  /// (after a crash between the append and the save of the lists). The
  /// replica is behind until a catch-up fetches them; nothing is signed
  /// meanwhile.
  List<String> missingLists;
  bool get behind => missingLists.isNotEmpty;

  final GroupHistoryJournal journal;
  final String localDeviceId;
  GroupMembershipHistory _membership;
  Future<void> _tail = Future.value();
  GroupMembershipHistory get membership => _membership.fork();

  bool hasCurrentHead(String id) => _membership.current?.id == id;

  /// See [GroupMembershipHistory.admittedByRevokedAuthors] (cached).
  Future<Set<String>> admittedByRevoked() =>
      _membership.admittedByRevokedAuthors();

  static Future<GroupHistoryReplica> restore({
    required GroupHistoryJournal journal,
    required String groupId,
    required String localDeviceId,
    required GroupMemberProfile trustedOwner,
    PinnedListStore? lists,
    DeviceListView? view,
    Future<void> Function()? beforeAppend,
    void Function(GroupHistoryEvent event)? onImported,
  }) async {
    final walker = _ChainWalker(journal);
    final membership = GroupMembershipHistory(
      groupId: groupId,
      trustedOwner: trustedOwner,
      lists: lists,
      view: view,
      chainAdmits: walker.admits,
    );
    String? cursor;
    var missing = const <String>[];
    scan:
    while (true) {
      final page = await journal.readMembershipPage(afterEventId: cursor);
      if (page.isEmpty) break;
      for (final proof in page) {
        final record = GroupMembershipRecord.fromEvent(proof);
        final result = await membership.import(record);
        if (result == GroupMembershipImport.missingDeviceLists) {
          // The records are durable but a list they pin is not: stop here
          // and let a catch-up fetch it by digest. Nothing is thrown away.
          missing = membership.missingListDigests(record);
          break scan;
        }
        if (result == GroupMembershipImport.missingParents) {
          throw const FormatException(
            'Journal is missing a membership dependency.',
          );
        }
      }
      cursor = page.last.eventId;
    }
    return GroupHistoryReplica._(
      journal,
      localDeviceId,
      membership,
      beforeAppend: beforeAppend,
      onImported: onImported,
      missingLists: missing,
    );
  }

  /// Device lists the record named by digest are fetched with the proofs
  /// (the caller puts them into the list store before importing).
  PinnedListStore get lists => _membership.lists;

  Future<T> _serialize<T>(Future<T> Function() work) {
    final result = _tail.then((_) => work());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<GroupMembershipImport> importMembership(
    GroupHistoryEvent proof, {
    void Function()? validateDecision,
  }) => _serialize(() async {
    validateDecision?.call();
    final candidate = _membership.fork();
    final record = GroupMembershipRecord.fromEvent(proof);
    final result = await candidate.import(record);
    if (result == GroupMembershipImport.accepted) {
      // The vault is rewritten whole: only a record that pins a list the
      // vault does not hold yet waits for a save.
      if (record.group.memberAccounts.any(
        (entry) => !lists.isSaved(entry.listDigest),
      )) {
        await beforeAppend?.call();
      }
      // A local device decision may have lost its authority while the
      // vault saved its list. No await before the journal command.
      validateDecision?.call();
      await journal.append(proof);
      _membership = candidate;
    }
    return result;
  });

  /// Already signed membership proofs are handled separately. The caller binds
  /// carrierDeviceId to the authenticated transport session before this call.
  Future<bool> importEvent(
    GroupHistoryEvent event, {
    required String carrierDeviceId,
  }) => _serialize(() async {
    if (!await _membership.canForward(
      event,
      carrierDeviceId: carrierDeviceId,
      recipientDeviceId: localDeviceId,
    )) {
      throw const FormatException('Unauthorized group history event.');
    }
    final added = await journal.append(event);
    if (added) onImported?.call(event);
    return added;
  });

  void _requirePeer(String peer) {
    final head = _membership.current;
    if (head == null ||
        !_membership.isActiveOrSibling(peer) ||
        !_membership.isActiveOrSibling(localDeviceId)) {
      throw StateError(
        'Group membership must be current and undisputed before serving history.',
      );
    }
  }

  @override
  Future<List<GroupHistoryEvent>> membershipPage(
    String requesterDeviceId, {
    String? afterEventId,
  }) async {
    // During a fork, existing peers common to every head may exchange the
    // signed control records needed for resolution; ordinary history stays shut.
    if (!_membership.activeInEveryHead(requesterDeviceId) ||
        !_membership.activeInEveryHead(localDeviceId)) {
      throw StateError('Unauthorized membership history request.');
    }
    final heads = _membership.heads;
    final page = await journal.readMembershipPage(afterEventId: afterEventId);
    if (heads.join(',') != _membership.heads.join(',')) {
      throw StateError('Membership changed during history request.');
    }
    return page;
  }

  @override
  Future<List<AccountDeviceList>> deviceLists(
    String requesterDeviceId,
    List<String> digests,
  ) async {
    if (digests.isEmpty ||
        digests.length > 16 ||
        !_membership.activeInEveryHead(requesterDeviceId) ||
        !_membership.activeInEveryHead(localDeviceId)) {
      throw StateError('Unauthorized device list request.');
    }
    return [
      for (final digest in digests.toSet())
        ?_membership.lists.get(digest),
    ];
  }

  /// Fetches the lists [proof]'s record pins that are not held, from [peer].
  /// The digest is recomputed from the content, so a peer cannot slip in a
  /// different list under a wanted digest.
  Future<void> _fetchLists(GroupHistoryExchange peer, GroupHistoryEvent proof) async {
    if (peer is! DeviceListExchange) return;
    final wanted = _membership
        .missingListDigests(GroupMembershipRecord.fromEvent(proof))
        .toSet();
    if (wanted.isEmpty || wanted.length > 16) return;
    final received = await (peer as DeviceListExchange).deviceLists(
      localDeviceId,
      wanted.toList(),
    );
    if (received.length > 16) {
      throw const FormatException('Oversized device list response.');
    }
    for (final list in received) {
      if (wanted.contains(deviceListDigest(list))) _membership.lists.put(list);
    }
  }

  /// Keep the exact signed history used by canForward across later waits.
  /// Every accepted membership import replaces _membership. A device-list
  /// change can revoke access without replacing it or changing its head.
  Future<bool Function()?> fileAuthority(
    GroupHistoryEvent event,
    String recipient,
    DeviceListView? expectedView,
  ) async {
    final history = _membership;
    final view = history.view;
    final epoch = view?.epoch;
    bool current() =>
        !behind && identical(history, _membership) && view?.epoch == epoch;
    if (behind ||
        !identical(view, expectedView) ||
        event.kind != GroupEventKind.attachment ||
        !await history.canForward(
          event,
          carrierDeviceId: localDeviceId,
          recipientDeviceId: recipient,
        ) ||
        !current()) {
      return null;
    }
    return current;
  }

  // A page may already contain rows selected before a device revocation.
  // Never publish that partial answer under a later account view.
  bool Function() _pageAuthority() {
    final head = _membership.current!.id;
    final view = _membership.view;
    final epoch = view?.epoch;
    return () =>
        head == _membership.current?.id &&
        identical(view, _membership.view) &&
        epoch == view?.epoch;
  }

  @override
  Future<GroupSyncInventory> inventory(
    String requesterDeviceId, {
    GroupSyncCursor? cursor,
  }) async {
    _requirePeer(requesterDeviceId);
    final current = _pageAuthority();
    if (cursor != null &&
        (cursor.afterSequence < 0 ||
            cursor.afterSequence > groupEventMaxCounter)) {
      throw const FormatException('Invalid inventory cursor.');
    }
    final page = await journal.readInventoryPage(
      author: cursor?.authorDeviceId,
      afterSequence: cursor?.afterSequence ?? 0,
      limit: groupSyncPageSize,
    );
    final entries = <GroupSyncInventoryEntry>[];
    for (final event in page.events) {
      if (event.kind != GroupEventKind.membership &&
          await _membership.canForward(
            event,
            carrierDeviceId: localDeviceId,
            recipientDeviceId: requesterDeviceId,
          )) {
        entries.add(
          GroupSyncInventoryEntry(
            eventId: event.eventId,
            authorDeviceId: event.authorDeviceId,
            sequence: event.sequence,
          ),
        );
      }
    }
    GroupSyncCursor? next;
    if (page.more) {
      final last = page.events.last;
      next = GroupSyncCursor(
        authorDeviceId: last.authorDeviceId,
        afterSequence: last.sequence,
      );
    }
    if (!current()) {
      throw StateError('Membership changed during inventory.');
    }
    return GroupSyncInventory(entries: entries, next: next);
  }

  @override
  Future<List<GroupHistoryEvent>> events(
    String requesterDeviceId,
    List<String> ids,
  ) async {
    _requirePeer(requesterDeviceId);
    if (ids.isEmpty ||
        ids.length > groupSyncPageSize ||
        ids.toSet().length != ids.length) {
      throw const FormatException('Invalid history request size.');
    }
    final current = _pageAuthority();
    final result = <GroupHistoryEvent>[];
    for (final event in await journal.readEvents(ids)) {
      if (event.kind != GroupEventKind.membership &&
          await _membership.canForward(
            event,
            carrierDeviceId: localDeviceId,
            recipientDeviceId: requesterDeviceId,
          )) {
        result.add(event);
      }
    }
    if (!current()) {
      throw StateError('Membership changed during event request.');
    }
    return result;
  }

  /// A revoked author's events count only along its own chain below the
  /// cutoff (see [GroupMembershipHistory.chainTargets]). Ascending inventory
  /// would offer the early ones before their successors are held, so fetch
  /// the cutoff event by id first and walk back by `previousEventId`.
  Future<int> _backfillChains(
    GroupHistoryExchange peer,
    String carrierDeviceId,
    IsolatedGroupPull? sample,
  ) async {
    var imported = 0;
    var budget = 1024;
    for (final target in _membership.chainTargets().entries) {
      final author = target.key;
      var wanted = target.value.eventId;
      while (budget > 0) {
        final held = await journal.readEvents([wanted]);
        if (held.isNotEmpty) {
          final previous = held.single.previousEventId;
          if (previous == null) break;
          wanted = previous;
          budget--;
          continue;
        }
        final received = await peer.events(localDeviceId, [wanted]);
        if (received.length != 1 ||
            received.single.eventId != wanted ||
            received.single.authorDeviceId != author) {
          break;
        }
        try {
          if (await importEvent(
            received.single,
            carrierDeviceId: carrierDeviceId,
          )) {
            imported++;
            if (isolatedGroupPullsEnabled &&
                sample != null &&
                received.single.kind == GroupEventKind.attachment) {
              sample.attachmentImported();
            }
          }
        } on FormatException {
          // Not on the chain after all: leave it, the inventory decides.
          break;
        }
        budget--;
        final previous = received.single.previousEventId;
        if (previous == null) break;
        wanted = previous;
      }
    }
    return imported;
  }

  /// Returns the number of newly durable ordinary events. Batches can be
  /// interrupted safely: the next invocation derives missing IDs from disk.
  Future<int> pullFrom(
    GroupHistoryExchange peer, {
    required String carrierDeviceId,
    int maxPages = 256,
    IsolatedGroupPull? sample,
  }) async {
    if (maxPages < 1 || maxPages > 4096) {
      throw ArgumentError('Invalid sync work budget.');
    }
    final progress = await journal.syncProgress(carrierDeviceId);
    var membershipComplete =
        progress['phase'] == 'inventory' &&
        progress['head'] == _membership.current?.id;
    String? membershipCursor = progress['membershipAfter'] is String
        ? progress['membershipAfter'] as String
        : null;
    GroupSyncCursor? cursor;
    if (progress['head'] == _membership.current?.id &&
        progress['author'] is String &&
        progress['sequence'] is int) {
      final sequence = progress['sequence'] as int;
      if (sequence >= 0 && sequence <= groupEventMaxCounter) {
        cursor = GroupSyncCursor(
          authorDeviceId: progress['author'] as String,
          afterSequence: sequence,
        );
      }
    }
    Future<void> saveProgress() => journal.saveSyncProgress(carrierDeviceId, {
      'phase': membershipComplete ? 'inventory' : 'membership',
      'head': _membership.current?.id,
      'membershipAfter': membershipCursor,
      'author': cursor?.authorDeviceId,
      'sequence': cursor?.afterSequence,
    });
    final beforeHead = _membership.current?.id;
    var pages = 0;
    while (!membershipComplete) {
      if (++pages > maxPages) {
        throw StateError('History exchange work budget reached; resume later.');
      }
      final page = await peer.membershipPage(
        localDeviceId,
        afterEventId: membershipCursor,
      );
      if (page.length > groupSyncPageSize) {
        throw const FormatException('Oversized membership page.');
      }
      if (page.isEmpty) {
        membershipComplete = true;
        break;
      }
      for (final proof in page) {
        var result = await importMembership(proof);
        if (result == GroupMembershipImport.missingDeviceLists) {
          await _fetchLists(peer, proof);
          result = await importMembership(proof);
        }
        if (result == GroupMembershipImport.missingParents ||
            result == GroupMembershipImport.missingDeviceLists) {
          throw const FormatException('Peer omitted a membership dependency.');
        }
      }
      if (membershipCursor == page.last.eventId) {
        throw const FormatException('Membership cursor did not advance.');
      }
      membershipCursor = page.last.eventId;
      if (beforeHead != _membership.current?.id) cursor = null;
      await saveProgress();
    }
    membershipCursor = null;
    // Every retained record imports again: the lists were fetched.
    missingLists = const [];
    if (beforeHead != _membership.current?.id) cursor = null;
    await saveProgress();
    _requirePeer(carrierDeviceId);
    var imported = await _backfillChains(peer, carrierDeviceId, sample);
    do {
      if (++pages > maxPages) {
        throw StateError('History exchange work budget reached; resume later.');
      }
      final page = await peer.inventory(localDeviceId, cursor: cursor);
      if (page.entries.length > groupSyncPageSize) {
        throw const FormatException('Oversized history inventory.');
      }
      final advertisedById = {for (final entry in page.entries) entry.eventId: entry};
      final ids = advertisedById.keys.toList();
      if (ids.length != page.entries.length ||
          page.entries.any(
            (entry) =>
                !RegExp(r'^[0-9a-f]{64}$').hasMatch(entry.eventId) ||
                entry.authorDeviceId.isEmpty ||
                entry.authorDeviceId.length > 128 ||
                entry.sequence < 1 ||
                entry.sequence > groupEventMaxCounter,
          )) {
        throw const FormatException('Invalid group inventory entry.');
      }
      final retained = ids.isEmpty
          ? <String>{}
          : await journal.retainedIds(ids);
      final missing = ids.where((id) => !retained.contains(id)).toList();
      if (missing.isNotEmpty) {
        final wanted = missing.toSet();
        while (wanted.isNotEmpty) {
          final received = await peer.events(localDeviceId, wanted.toList());
          if (received.length > groupSyncPageSize) {
            throw const FormatException('Oversized history response.');
          }
          if (received.isEmpty) {
            throw StateError(
              'History provider is missing requested events; retry another peer.',
            );
          }
          for (final event in received) {
            if (!wanted.remove(event.eventId)) {
              throw const FormatException('Unrequested history event.');
            }
            final advertised = advertisedById[event.eventId]!;
            if (event.authorDeviceId != advertised.authorDeviceId ||
                event.sequence != advertised.sequence) {
              throw const FormatException(
                'History response does not match inventory.',
              );
            }
            if (await importEvent(event, carrierDeviceId: carrierDeviceId)) {
              imported++;
              if (isolatedGroupPullsEnabled &&
                  sample != null &&
                  event.kind == GroupEventKind.attachment) {
                sample.attachmentImported();
              }
            }
          }
        }
      }
      final next = page.next;
      if (cursor != null &&
          next != null &&
          (next.authorDeviceId.compareTo(cursor.authorDeviceId) < 0 ||
              (next.authorDeviceId == cursor.authorDeviceId &&
                  next.afterSequence <= cursor.afterSequence))) {
        throw const FormatException(
          'History inventory cursor did not advance.',
        );
      }
      cursor = next;
      // Completion clears progress below. Avoid flushing a redundant
      // inventory-start checkpoint immediately before that clear.
      if (next != null) await saveProgress();
    } while (cursor != null);
    await journal.saveSyncProgress(carrierDeviceId, {});
    return imported;
  }
}

/// Walks a revoked author's chain back from its cutoff event through the
/// journal, so that an event counts only if the cutoff event reaches it by
/// `previousEventId` (a sequence number below the cutoff is not enough).
class _ChainWalker {
  _ChainWalker(this.journal);

  final GroupHistoryJournal journal;
  final _walks = <String, _Walk>{};
  static const int _maxWalks = 64;

  Future<bool> admits(
    GroupHistoryEvent event,
    GroupHistoryCheckpoint cutoff,
  ) async {
    final key = '${event.authorDeviceId}|${cutoff.eventId}';
    var walk = _walks[key];
    if (walk == null) {
      while (_walks.length >= _maxWalks) {
        _walks.remove(_walks.keys.first);
      }
      walk = _walks[key] = _Walk(cutoff.eventId);
    }
    var steps = 0;
    while (!walk.ids.contains(event.eventId) &&
        walk.next != null &&
        steps++ < 4096) {
      final held = await journal.readEvents([walk.next!]);
      if (held.isEmpty ||
          held.single.authorDeviceId != event.authorDeviceId) {
        break;
      }
      final previous = held.single.previousEventId;
      walk.next = previous;
      if (previous != null) walk.ids.add(previous);
    }
    return walk.ids.contains(event.eventId);
  }
}

class _Walk {
  _Walk(String cutoffEventId) : next = cutoffEventId {
    ids.add(cutoffEventId);
  }

  final ids = <String>{};
  String? next;
}
