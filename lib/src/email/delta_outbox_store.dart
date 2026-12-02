import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../attachment_safety.dart' show restrictFileToOwner;

class DeltaMailDraft {
  const DeltaMailDraft({
    required this.to,
    required this.body,
    required this.chat,
    required this.remote,
    this.messageId,
  });
  final List<String> to;
  final String body, chat;
  final String? messageId;
  final bool remote;
}

class DeltaMailFailure {
  const DeltaMailFailure(this.chat, this.messageId, this.reason, this.at);
  final String chat, reason;
  final String? messageId;
  final DateTime at;
  Map<String, dynamic> toJson() => {
    'chat': chat,
    if (messageId != null) 'message': messageId,
    'reason': reason,
    'at': at.toUtc().toIso8601String(),
  };
}

class DeltaRecipientJob {
  const DeltaRecipientJob(this.address, {this.attempts = 0, this.due});
  final String address;
  final int attempts;
  final DateTime? due;
  DeltaRecipientJob retry(int attempts, DateTime due) =>
      DeltaRecipientJob(address, attempts: attempts, due: due);
  Map<String, dynamic> toJson() => {
    'address': address,
    'attempts': attempts,
    if (due != null) 'due': due!.toUtc().toIso8601String(),
  };
}

class DeltaMailJob {
  const DeltaMailJob({
    required this.id,
    required this.chat,
    required this.size,
    required this.created,
    required this.recipients,
    required this.remote,
    this.messageId,
    this.split = false,
  });
  final String id, chat;
  final int size;
  final DateTime created;
  final List<DeltaRecipientJob> recipients;
  final bool remote, split;
  final String? messageId;
  bool expired(DateTime now) =>
      !now.isBefore(created.add(const Duration(hours: 24)));
  DeltaMailJob copy({List<DeltaRecipientJob>? recipients, bool? split}) =>
      DeltaMailJob(
        id: id,
        chat: chat,
        size: size,
        created: created,
        recipients: recipients ?? this.recipients,
        remote: remote,
        messageId: messageId,
        split: split ?? this.split,
      );
  Map<String, dynamic> toJson() => {
    'id': id,
    'chat': chat,
    'size': size,
    'created': created.toUtc().toIso8601String(),
    'remote': remote,
    if (messageId != null) 'message': messageId,
    if (split) 'split': true,
    'recipients': [for (final r in recipients) r.toJson()],
  };
}

class DeltaOutboxStage {
  const DeltaOutboxStage(this.ids, this.added, this.failures);
  final Set<String> ids, added;
  final List<DeltaMailFailure> failures;
}

class DeltaMailTurn {
  const DeltaMailTurn(this.job, this.to);
  final DeltaMailJob job;
  final List<String> to;
}

/// Payloads and retry metadata live beside the vault, not inside its snapshot.
/// The vault publishes job IDs atomically with the corresponding Delta state.
class DeltaOutboxStore {
  DeltaOutboxStore(
    this.directory,
    List<int> key,
    this.account, {
    DateTime Function()? now,
    this.canAllocate,
    this.beforeRename,
    this.payloadLimit = maxBytes,
    this.replyReserve = maxRemoteBytes,
  }) : _key = List<int>.of(key),
       _now = now ?? DateTime.now;

  static const maxJobs = 64, maxOrdinary = 48, maxRecipientJobs = 8;
  static const maxBytes = 512 * 1024 * 1024;
  static const maxRecipientBytes = 128 * 1024 * 1024;
  static const maxRemoteBytes = 8 * 1024 * 1024;
  static const maxBodyBytes = 42 * 1024 * 1024;
  static const maxIndexBytes = 512 * 1024;
  static const meteredDailyBytes = 32 * 1024 * 1024;
  static const untrustedDailyBytes = 2 * 1024 * 1024;
  final Directory directory;
  final List<int> _key;
  final String account;
  final DateTime Function() _now;
  final Future<bool> Function(int bytes)? canAllocate;
  final Future<void> Function(File target)? beforeRename;
  final int payloadLimit, replyReserve;
  final Map<String, DeltaMailJob> _jobs = {};
  final Set<String> _ready = {};
  final List<DeltaMailFailure> _failures = [];
  Future<void> _tail = Future.value();
  bool _closed = false;
  DeltaOutboxStage? _stage;
  String _budgetDay = '';
  int _metered = 0, _untrusted = 0;

  int get count => _ready.length;
  List<DeltaMailJob> get jobs => [for (final id in _ready) ?_jobs[id]];
  List<DeltaMailJob> get retainedJobs => _jobs.values.toList();
  List<DeltaMailFailure> get failures => List.unmodifiable(_failures);
  Set<String> get ids => Set.of(_ready);
  bool ownsStage(DeltaOutboxStage stage) => identical(_stage, stage);

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) {
      if (_closed) throw StateError('Delta outbox is closed.');
      return action();
    });
    _tail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> open(Set<String> published) => _serial(() async {
    await directory.create(recursive: true);
    final index = File('${directory.path}/index');
    if (await index.exists()) {
      if (await index.length() > maxIndexBytes * 2 + 28) {
        throw const FormatException('Delta outbox index is too large.');
      }
      final data = await _openBytes(
        await index.readAsBytes(),
        _key,
        '$account/index',
      );
      final json = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
      for (final row in (json['jobs'] as List? ?? const []).take(maxJobs * 2)) {
        final job = _restoreJob(row);
        if (job != null &&
            published.contains(job.id) &&
            _jobs.length < maxJobs &&
            _jobs.values.fold<int>(0, (n, j) => n + j.size) + job.size <=
                maxBytes) {
          _jobs[job.id] = job;
        }
      }
      for (final row in (json['failures'] as List? ?? const []).take(64)) {
        if (row is! Map) continue;
        final at = DateTime.tryParse(row['at'] is String ? row['at'] : '');
        final chat = row['chat'],
            reason = row['reason'],
            message = row['message'];
        if (at != null &&
            chat is String &&
            chat.length <= 512 &&
            reason is String &&
            reason.length <= 64 &&
            (message == null || message is String && message.length <= 256)) {
          _failures.add(DeltaMailFailure(chat, message, reason, at));
        }
      }
      _budgetDay = json['day'] is String
          ? (json['day'] as String).substring(
              0,
              min(10, (json['day'] as String).length),
            )
          : '';
      _metered = (json['metered'] is int ? json['metered'] as int : 0).clamp(
        0,
        meteredDailyBytes,
      );
      _untrusted = (json['untrusted'] is int ? json['untrusted'] as int : 0)
          .clamp(0, untrustedDailyBytes);
    }
    _ready.addAll(_jobs.keys);
    await _expire();
    await _removeOrphans();
    await _save();
  });

  static DeltaMailJob? _restoreJob(Object? row) {
    if (row is! Map) return null;
    final id = row['id'], chat = row['chat'], size = row['size'];
    final created = DateTime.tryParse(
      row['created'] is String ? row['created'] : '',
    );
    if (id is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(id) ||
        chat is! String ||
        chat.length > 512 ||
        size is! int ||
        size < 0 ||
        size > maxBodyBytes ||
        created == null) {
      return null;
    }
    final recipients = <DeltaRecipientJob>[];
    for (final r in (row['recipients'] as List? ?? const []).take(64)) {
      if (r is! Map || r['address'] is! String) continue;
      final address = r['address'] as String;
      if (address.length > 320 || RegExp(r'[\r\n\x00]').hasMatch(address)) {
        continue;
      }
      recipients.add(
        DeltaRecipientJob(
          address,
          attempts: (r['attempts'] is int ? r['attempts'] as int : 0).clamp(
            0,
            8,
          ),
          due: DateTime.tryParse(r['due'] is String ? r['due'] : ''),
        ),
      );
    }
    if (recipients.isEmpty) return null;
    final message = row['message'];
    return DeltaMailJob(
      id: id,
      chat: chat,
      size: size,
      created: created,
      recipients: recipients,
      remote: row['remote'] == true,
      split: row['split'] == true,
      messageId: message is String && message.length <= 256 ? message : null,
    );
  }

  Future<DeltaOutboxStage> prepare(
    List<DeltaMailDraft> drafts, {
    bool legacyMigration = false,
  }) => _serial(() async {
    if (_stage != null) {
      throw StateError('Delta outgoing publication is still pending.');
    }
    if (drafts.length > maxJobs) {
      throw StateError('Too many outgoing Delta mails.');
    }
    await _expire();
    await _removeOrphans();
    final chosen = {
      for (final id in _ready)
        if (_jobs[id] != null) id,
    };
    final added = <String>{};
    final failures = <DeltaMailFailure>[];
    try {
      for (final draft in drafts) {
        if (draft.to.isEmpty ||
            draft.to.length > 64 ||
            draft.chat.length > 512) {
          throw const FormatException('Invalid Delta outgoing mail.');
        }
        var inputSize = draft.body.length;
        bool recipientFull(String address) {
          final same = [
            for (final id in chosen)
              if (_jobs[id]!.recipients.any((r) => r.address == address))
                _jobs[id]!,
          ];
          return same.length >= maxRecipientJobs ||
              same.fold<int>(0, (n, j) => n + j.size) + inputSize >
                  maxRecipientBytes;
        }

        final to = <String>[];
        for (final address in draft.to.toSet()) {
          final full = recipientFull(address);
          if (full && !draft.remote && !legacyMigration) {
            if (draft.to.length == 1) {
              throw StateError('Delta outgoing mail is full.');
            }
            failures.add(
              DeltaMailFailure(
                draft.chat,
                draft.messageId,
                'recipientFull',
                _now(),
              ),
            );
          } else {
            to.add(address);
          }
        }
        if (to.isEmpty) continue;
        bool fits() {
          // Published payloads replaced by this stage still exist until the
          // vault commits. Include them in the physical staging ceiling.
          final retainedBytes = _jobs.values.fold<int>(0, (n, j) => n + j.size);
          final rows = [for (final id in chosen) _jobs[id]!];
          return retainedBytes + inputSize <= payloadLimit &&
              chosen.length < maxJobs &&
              rows.fold<int>(0, (n, j) => n + j.size) + inputSize <=
                  payloadLimit &&
              (draft.remote
                  ? rows.where((j) => j.remote).length <
                            maxJobs - maxOrdinary &&
                        rows
                                    .where((j) => j.remote)
                                    .fold<int>(0, (n, j) => n + j.size) +
                                inputSize <=
                            replyReserve
                  : (legacyMigration ||
                            rows.where((j) => !j.remote).length <
                                maxOrdinary) &&
                        rows
                                    .where((j) => !j.remote)
                                    .fold<int>(0, (n, j) => n + j.size) +
                                inputSize <=
                            payloadLimit - replyReserve);
        }

        while (draft.remote && (!fits() || to.any(recipientFull))) {
          final fullPeers = to.where(recipientFull).toSet();
          final old = chosen
              .where(
                (id) =>
                    _jobs[id]!.remote &&
                    (!fits() ||
                        _jobs[id]!.recipients.any(
                          (r) => fullPeers.contains(r.address),
                        )),
              )
              .firstOrNull;
          if (old == null) break;
          chosen.remove(old);
          final oldChat = _jobs[old]!.chat;
          if (added.remove(old)) {
            _jobs.remove(old);
            await _deleteBody(old);
          }
          failures.add(DeltaMailFailure(oldChat, null, 'replyFull', _now()));
        }
        if (!fits() || !legacyMigration && to.any(recipientFull)) {
          if (!draft.remote) throw StateError('Delta outgoing mail is full.');
          failures.add(
            DeltaMailFailure(draft.chat, draft.messageId, 'replyFull', _now()),
          );
          continue;
        }
        final id = base64UrlEncode(
          List.generate(18, (_) => Random.secure().nextInt(256)),
        );
        final secret = List<int>.of(_key),
            aad = '$account/$id',
            body = draft.body;
        final sealed = (await _sealTextInWorker(
          body,
          secret,
          aad,
        )).materialize().asUint8List();
        final size = sealed.length - 28;
        inputSize = size;
        if (size > maxBodyBytes ||
            !fits() ||
            !legacyMigration && to.any(recipientFull) ||
            (canAllocate != null && !await canAllocate!(sealed.length))) {
          if (!draft.remote) {
            throw const FileSystemException(
              'Not enough space for outgoing Delta mail.',
            );
          }
          failures.add(
            DeltaMailFailure(
              draft.chat,
              draft.messageId,
              'replyStorage',
              _now(),
            ),
          );
          continue;
        }
        try {
          await _write(File('${directory.path}/$id'), sealed);
        } on FileSystemException {
          if (!draft.remote) rethrow;
          failures.add(
            DeltaMailFailure(
              draft.chat,
              draft.messageId,
              'replyStorage',
              _now(),
            ),
          );
          continue;
        }
        _jobs[id] = DeltaMailJob(
          id: id,
          chat: draft.chat,
          size: size,
          created: _now().toUtc(),
          remote: draft.remote,
          messageId: draft.messageId,
          recipients: [for (final a in to) DeltaRecipientJob(a)],
        );
        chosen.add(id);
        added.add(id);
      }
      try {
        await _save();
      } on FileSystemException {
        if (drafts.any((d) => !d.remote)) rethrow;
        for (final id in added) {
          _jobs.remove(id);
          await _deleteBody(id);
        }
        return _stage = DeltaOutboxStage(Set.of(_ready), {}, [
          for (final d in drafts)
            DeltaMailFailure(d.chat, d.messageId, 'replyStorage', _now()),
        ]);
      }
      return _stage = DeltaOutboxStage(chosen, added, failures);
    } catch (_) {
      for (final id in added) {
        _jobs.remove(id);
        await _deleteBody(id);
      }
      rethrow;
    }
  });

  Future<void> reconcilePublication(Set<String> published) async {
    final stage = _stage;
    if (stage == null) return;
    if (stage.ids.length == published.length && stage.ids.containsAll(published)) {
      await publish(stage);
    } else {
      await abort(stage);
    }
  }

  Future<void> publish(DeltaOutboxStage stage) => _serial(() async {
    if (!identical(_stage, stage)) {
      throw StateError('Stale Delta outgoing publication.');
    }
    _stage = null;
    _ready
      ..clear()
      ..addAll(stage.ids.where(_jobs.containsKey));
    for (final failure in stage.failures) {
      _addFailure(failure);
    }
    final discarded = _jobs.keys.where((id) => !_ready.contains(id)).toList();
    for (final id in discarded) {
      _jobs.remove(id);
    }
    await _save();
    for (final id in discarded) {
      await _deleteBody(id);
    }
  });

  Future<void> abort(DeltaOutboxStage stage) => _serial(() async {
    if (!identical(_stage, stage)) return;
    _stage = null;
    for (final id in stage.added) {
      _jobs.remove(id);
      await _deleteBody(id);
    }
    await _save();
  });

  Future<DeltaMailTurn?> next() => _serial(() async {
    await _expire();
    final before = <String, Set<String>>{};
    for (final job in jobs) {
      final prior = before.putIfAbsent(job.chat, () => <String>{});
      final available = [
        for (final r in job.recipients)
          if (!prior.contains(r.address) &&
              (r.due == null || !r.due!.isAfter(_now())))
            r.address,
      ];
      prior.addAll(job.recipients.map((r) => r.address));
      if (available.isNotEmpty) {
        return DeltaMailTurn(job, job.split ? [available.first] : available);
      }
    }
    return null;
  });

  DateTime? get nextDeadline {
    DateTime? result;
    final seen = <String, Set<String>>{};
    for (final job in jobs) {
      final prior = seen.putIfAbsent(job.chat, () => <String>{});
      final expiry = job.created.add(const Duration(hours: 24));
      if (result == null || expiry.isBefore(result)) result = expiry;
      for (final r in job.recipients) {
        if (!prior.contains(r.address)) {
          final due = r.due ?? _now();
          if (result == null || due.isBefore(result)) result = due;
        }
        prior.add(r.address);
      }
    }
    return result;
  }

  DateTime? get nextExpiry {
    DateTime? result;
    for (final job in jobs) {
      final at = job.created.add(const Duration(hours: 24));
      if (result == null || at.isBefore(result)) result = at;
    }
    return result;
  }

  Future<String> body(DeltaMailJob job) => _serial(() async {
    if (!_ready.contains(job.id)) {
      throw StateError('Delta job is no longer active.');
    }
    final file = File('${directory.path}/${job.id}');
    if (await file.length() != job.size + 28 || job.size > maxBodyBytes) {
      throw const FormatException('Invalid Delta outgoing payload.');
    }
    final input = TransferableTypedData.fromList([await file.readAsBytes()]);
    final secret = List<int>.of(_key), aad = '$account/${job.id}';
    return _openBodyInWorker(input, secret, aad);
  });

  Future<void> accepted(DeltaMailTurn turn) => _serial(() async {
    final previousOrder = List<String>.of(_ready);
    final job = _jobs[turn.job.id];
    if (job == null) return;
    final left = job.recipients
        .where((r) => !turn.to.contains(r.address))
        .toList();
    if (left.isEmpty) {
      _jobs.remove(job.id);
      _ready.remove(job.id);
    } else {
      _jobs[job.id] = job.copy(recipients: left);
    }
    try {
      await _save();
    } catch (_) {
      _jobs[job.id] = job;
      _ready
        ..clear()
        ..addAll(previousOrder);
      rethrow;
    }
    if (left.isEmpty) await _deleteBody(job.id);
  });

  Future<void> split(DeltaMailTurn turn) => _serial(() async {
    final job = _jobs[turn.job.id];
    if (job != null) {
      _jobs[job.id] = job.copy(split: true);
      await _save();
    }
  });

  Future<void> retry(DeltaMailTurn turn, {Duration? limiterWait}) =>
      _serial(() async {
        final job = _jobs[turn.job.id];
        if (job == null) return;
        final retried = <DeltaRecipientJob>[];
        final exhausted = <String>[];
        for (final r in job.recipients) {
          if (!turn.to.contains(r.address)) {
            retried.add(r);
            continue;
          }
          final attempts = r.attempts + (limiterWait == null ? 1 : 0);
          if (attempts >= 8 || job.expired(_now())) {
            exhausted.add(r.address);
            continue;
          }
          final delay =
              limiterWait ??
              Duration(seconds: min(1800, 30 * (1 << (attempts - 1))));
          retried.add(
            r.retry(
              attempts,
              _now().add(
                delay < const Duration(seconds: 1)
                    ? const Duration(seconds: 1)
                    : delay,
              ),
            ),
          );
        }
        _jobs[job.id] = job.copy(recipients: retried);
        if (exhausted.isNotEmpty) _dropRecipients(job, exhausted, 'retryLimit');
        await _save();
        await _removeOrphans();
      });

  Future<void> rejected(
    DeltaMailTurn turn, {
    String? recipient,
    String reason = 'permanent',
  }) => _serial(() async {
    final job = _jobs[turn.job.id];
    if (job == null) return;
    final removed = recipient == null ? turn.to : [recipient];
    _dropRecipients(job, removed, reason);
    await _save();
    await _removeOrphans();
  });

  void _dropRecipients(DeltaMailJob job, List<String> removed, String reason) {
    _addFailure(DeltaMailFailure(job.chat, job.messageId, reason, _now()));
    // A dependent edit/delete must not overtake a failed original for this recipient.
    var reached = false;
    for (final other in jobs) {
      if (other.id == job.id) reached = true;
      if (!reached || other.chat != job.chat || other.remote != job.remote) {
        continue;
      }
      final remaining = other.recipients
          .where((r) => !removed.contains(r.address))
          .toList();
      if (remaining.length != other.recipients.length && other.id != job.id) {
        _addFailure(
          DeltaMailFailure(other.chat, other.messageId, 'dependency', _now()),
        );
      }
      if (remaining.isEmpty) {
        _ready.remove(other.id);
        _jobs.remove(other.id);
      } else {
        _jobs[other.id] = other.copy(recipients: remaining);
      }
    }
  }

  Future<bool> reserveClassification(int bytes, {required bool trusted}) =>
      _serial(() async {
        final today = _now().toUtc().toIso8601String().substring(0, 10);
        if (_budgetDay.compareTo(today) < 0) {
          _budgetDay = today;
          _metered = 0;
          _untrusted = 0;
        }
        if (bytes < 0 ||
            bytes > meteredDailyBytes - _metered ||
            !trusted && bytes > untrustedDailyBytes - _untrusted) {
          return false;
        }
        _metered += bytes;
        if (!trusted) _untrusted += bytes;
        await _save();
        return true;
      });

  void _addFailure(DeltaMailFailure failure) {
    _failures.removeWhere(
      (f) => _now().difference(f.at) > const Duration(days: 7),
    );
    if (_failures.length >= 64) _failures.removeAt(0);
    _failures.add(failure);
  }

  Future<void> _expire() async {
    var changed = false;
    for (final job in jobs) {
      if (_ready.contains(job.id) && job.expired(_now())) {
        _dropRecipients(
          job,
          job.recipients.map((r) => r.address).toList(),
          'expired',
        );
        changed = true;
      }
    }
    if (changed) {
      await _save();
      await _removeOrphans();
    }
  }

  Future<void> _save() async {
    final data = {
      'jobs': [for (final j in _jobs.values) j.toJson()],
      'failures': [for (final f in _failures) f.toJson()],
      'day': _budgetDay,
      'metered': _metered,
      'untrusted': _untrusted,
    };
    final secret = List<int>.of(_key), aad = '$account/index';
    final sealed = (await _sealIndexInWorker(
      data,
      secret,
      aad,
    )).materialize().asUint8List();
    if (sealed.length > maxIndexBytes * 2 + 28) {
      throw StateError('Delta outgoing metadata is full.');
    }
    await _write(File('${directory.path}/index'), sealed);
  }

  Future<void> _write(File target, List<int> bytes) async {
    if (_closed) throw StateError('Delta outbox is closed.');
    await directory.create(recursive: true);
    final temp = File('${target.path}.tmp');
    try {
      await temp.create();
      await restrictFileToOwner(temp);
      await temp.writeAsBytes(bytes, flush: true);
      await beforeRename?.call(target);
      if (_closed) throw StateError('Delta outbox is closed.');
      await temp.rename(target.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _deleteBody(String id) async {
    final file = File('${directory.path}/$id');
    if (await file.exists()) await file.delete();
  }

  Future<void> _removeOrphans() async {
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File) continue;
      final name = file.uri.pathSegments.last;
      if (name == 'index' || _jobs.containsKey(name)) continue;
      await file.delete();
    }
  }

  Future<void> close({bool delete = false}) async {
    _closed = true;
    await _tail;
    _jobs.clear();
    _ready.clear();
    _failures.clear();
    _key.fillRange(0, _key.length, 0);
    if (delete && await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

Future<TransferableTypedData> _sealText(
  String body,
  List<int> key,
  String aad,
) async => TransferableTypedData.fromList([
  await _sealBytes(utf8.encode(body), key, aad),
]);
Future<TransferableTypedData> _sealIndex(
  Map<String, Object> data,
  List<int> key,
  String aad,
) async => TransferableTypedData.fromList([
  await _sealBytes(utf8.encode(jsonEncode(data)), key, aad),
]);
Future<Uint8List> _sealBytes(List<int> clear, List<int> key, String aad) async {
  final cipher = Chacha20.poly1305Aead();
  final box = await cipher.encrypt(
    clear,
    secretKey: SecretKey(key),
    aad: utf8.encode(aad),
  );
  return Uint8List(28 + box.cipherText.length)
    ..setRange(0, 12, box.nonce)
    ..setRange(12, 28, box.mac.bytes)
    ..setRange(28, 28 + box.cipherText.length, box.cipherText);
}

Future<Uint8List> _openBytes(Uint8List data, List<int> key, String aad) async {
  if (data.length < 28) {
    throw const FormatException('Truncated Delta outgoing payload.');
  }
  return Uint8List.fromList(
    await Chacha20.poly1305Aead().decrypt(
      SecretBox(
        Uint8List.sublistView(data, 28),
        nonce: Uint8List.sublistView(data, 0, 12),
        mac: Mac(Uint8List.sublistView(data, 12, 28)),
      ),
      secretKey: SecretKey(key),
      aad: utf8.encode(aad),
    ),
  );
}

// Top-level dispatchers prevent closures from retaining the store/queue context.
Future<TransferableTypedData> _sealTextInWorker(
  String body,
  List<int> key,
  String aad,
) => Isolate.run(() => _sealText(body, key, aad));
Future<TransferableTypedData> _sealIndexInWorker(
  Map<String, Object> data,
  List<int> key,
  String aad,
) => Isolate.run(() => _sealIndex(data, key, aad));
Future<String> _openBodyInWorker(
  TransferableTypedData data,
  List<int> key,
  String aad,
) => Isolate.run(
  () async =>
      utf8.decode(await _openBytes(data.materialize().asUint8List(), key, aad)),
);
