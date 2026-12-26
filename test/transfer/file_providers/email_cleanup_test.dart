import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/transfer/file_providers/email_object_io.dart';
import 'package:conest/src/transfer/file_providers/provider.dart';
import 'package:crypto/crypto.dart';

import 'package:conest/src/transfer/file_providers/email_cleanup.dart';
import 'package:flutter_test/flutter_test.dart';

const _scope = (accountId: 'owner', mailbox: 'Sent', uidValidity: 12);
ProviderDescriptor _object(String recipient) => ProviderDescriptor(
  providerId: 'email',
  transferId: 'transfer',
  objectId: 'piece',
  recipientId: recipient,
  length: 2,
  digest: sha256.convert([1, 2]).toString(),
  expiresAtMs: 2000,
);

final _descriptor = _object('peer');
final _copy = (scope: _scope, uid: 42, binding: _descriptor.binding);
final _other = _object('other').binding;

final class _Submit implements ObjectSmtp {
  @override
  final Object incarnation = Object();
  bool reserved = false;
  bool submitted = false;

  @override
  bool permits(ProviderDescriptor descriptor) =>
      identical(descriptor, _descriptor);

  @override
  Future<bool> reserve(
    ProviderDescriptor descriptor,
    Future<void> cancelled,
  ) async {
    if (reserved || !permits(descriptor)) return false;
    reserved = true;
    return true;
  }

  @override
  Future<Uint8List> encode(Uint8List sealed, Future<void> cancelled) async {
    expect(sealed, [1, 2]);
    return Uint8List.fromList([7, 8, 9]);
  }

  @override
  Future<void> submit(
    Uint8List message,
    Future<void> cancelled, {
    required bool Function() authorize,
  }) async {
    expect(message, [7, 8, 9]);
    expect(reserved, isTrue);
    submitted = authorize();
  }
}

final class _Outbox implements SentCopyJournal {
  bool allowed = true;
  @override
  bool permitsCleanup(SentCopy copy) => allowed && copy == sent;
  SentCopy? sent = _copy;
  String? completed = _copy.binding;

  @override
  SentCopy? ownedCopy(String binding) {
    expect(binding, _copy.binding);
    return sent;
  }

  @override
  bool hasAuthenticatedCompletion(String binding) => completed == binding;
}

final class _Mailbox implements SentCopyMailbox {
  @override
  MailScope scope = _scope;
  @override
  Object selection = Object();
  Completer<void>? readTurn;
  bool skipReadGrant = false;
  bool Function()? readCheck;
  Future<void>? stop;
  Future<void>? commandStop;
  final queued = Completer<void>();
  Completer<void>? dispatch;
  bool Function()? lastCheck;
  final messages = {42: _copy.binding, 43: _other};
  int reads = 0;
  int deletes = 0;
  Completer<void>? pause;
  bool fail = false;
  bool uncertainReply = false;
  bool skipGrant = false;
  bool exactExpunge = true;
  Object? retired;
  bool lostAfterRemoval = false;
  bool failBeforeDispatch = false;
  final issued = Completer<void>();
  Completer<void>? reply;
  bool issuing = false;

  @override
  Future<bool> matches(
    SentCopy copy, {
    required Future<void> cancelled,
    required bool Function() authorize,
  }) async {
    expect(copy, _copy);
    readCheck = authorize;
    stop = cancelled;
    if (readTurn != null) await readTurn!.future;
    if (skipReadGrant) return true;
    if (!authorize()) return false;
    reads++;
    await pause?.future;
    return messages[copy.uid] == copy.binding;
  }

  @override
  Future<bool> deleteExact(
    SentCopy copy, {
    required Future<void> cancelled,
    required bool Function() authorize,
  }) async {
    expect(copy, _copy);
    commandStop = cancelled;
    lastCheck = authorize;
    if (!queued.isCompleted) queued.complete();
    await dispatch?.future;
    if (failBeforeDispatch) throw StateError('queue closed');
    // Check and mutate in one synchronous turn for the mailbox owner.
    if (skipGrant) return true;
    if (issuing ||
        !exactExpunge ||
        identical(selection, retired) ||
        messages[copy.uid] != copy.binding ||
        !authorize()) {
      return false;
    }
    expect(scope, copy.scope);
    deletes++;
    if (!fail && !uncertainReply) messages.remove(copy.uid);
    if (fail || uncertainReply || lostAfterRemoval || reply != null) {
      retired = selection;
    }
    // A caller can stop waiting, but the mailbox still owns the command.
    if (reply != null) {
      issuing = true;
      if (!issued.isCompleted) issued.complete();
      try {
        await reply!.future;
      } finally {
        retired = selection;
        issuing = false;
      }
    }
    if (fail) throw StateError('disconnected');
    if (uncertainReply) return false;
    if (lostAfterRemoval) throw StateError('reply lost');
    return true;
  }
}

void main() {
  late _Outbox outbox;
  late _Mailbox mailbox;
  EmailCleanup start() => EmailCleanup(_copy.binding, outbox, mailbox);

  setUp(() {
    outbox = _Outbox();
    mailbox = _Mailbox();
  });

  test('a different object arriving during queue wait survives', () async {
    final gate = mailbox.dispatch = Completer<void>();
    final result = start().tryDelete();
    await mailbox.queued.future;
    mailbox.messages[42] = _other;
    gate.complete();
    expect(await result, MailCleanupResult.skipped);
    expect(mailbox.messages[42], _other);
    expect(mailbox.deletes, 0);
  });

  test('independent cleanup attempts cannot both issue a command', () async {
    final gate = mailbox.dispatch = Completer<void>();
    final result = Future.wait([start().tryDelete(), start().tryDelete()]);
    await mailbox.queued.future;
    gate.complete();
    expect(
      (await result).where((won) => won == MailCleanupResult.deleted),
      hasLength(1),
    );
    expect(mailbox.deletes, 1);
  });

  test(
    'pending command blocks another selection until reconciliation',
    () async {
      final gate = mailbox.reply = Completer<void>();
      mailbox.uncertainReply = true;
      final attempt = start().tryDelete();
      await mailbox.issued.future;
      mailbox.selection = Object();
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.deletes, 1);
      gate.complete();
      expect(await attempt, MailCleanupResult.uncertain);
      mailbox.uncertainReply = false;
      mailbox.reply = null;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      mailbox.selection = Object();
      expect(await start().tryDelete(), MailCleanupResult.deleted);
      expect(mailbox.deletes, 2);
      expect(mailbox.messages, {43: _other});
    },
  );

  test('delivery without matching authenticated completion is inert', () async {
    for (final completion in [null, _other]) {
      outbox.completed = completion;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
    }
    expect(mailbox.reads, 0);
    expect(mailbox.deletes, 0);
  });

  test('restart needs local ownership and a valid matching UID', () async {
    for (final sent in [
      null,
      (scope: _scope, uid: 42, binding: _other),
      (scope: _scope, uid: 0, binding: _copy.binding),
      (scope: _scope, uid: 0x100000000, binding: _copy.binding),
    ]) {
      outbox.sent = sent;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
    }
    expect(mailbox.reads, 0);
    expect(mailbox.deletes, 0);
  });

  test('UID is scoped to account, folder and UIDVALIDITY', () async {
    for (final scope in [
      (accountId: 'other', mailbox: 'Sent', uidValidity: 12),
      (accountId: 'owner', mailbox: 'Inbox', uidValidity: 12),
      (accountId: 'owner', mailbox: 'Sent', uidValidity: 13),
    ]) {
      mailbox.scope = scope;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
    }
    expect(mailbox.reads, 0);
    expect(mailbox.deletes, 0);
  });

  test('invalid UIDVALIDITY is denied even when the scope matches', () async {
    for (final value in [0, -1, 0x100000000]) {
      final scope = (accountId: 'owner', mailbox: 'Sent', uidValidity: value);
      mailbox.scope = scope;
      outbox.sent = (scope: scope, uid: 42, binding: _copy.binding);
      expect(await start().tryDelete(), MailCleanupResult.skipped);
    }
    expect(mailbox.reads, 0);
    expect(mailbox.deletes, 0);
  });

  test('an unrelated message at the recorded UID survives', () async {
    mailbox.messages[42] = _other;
    expect(await start().tryDelete(), MailCleanupResult.skipped);
    expect(mailbox.deletes, 0);
  });

  for (final change in [
    'cancel',
    'ownership',
    'permission',
    'completion',
    'mailbox',
  ]) {
    test('rechecks $change after the asynchronous read', () async {
      final cleanup = start();
      final pause = mailbox.pause = Completer<void>();
      final result = cleanup.tryDelete();
      expect(mailbox.reads, 1);
      switch (change) {
        case 'cancel':
          cleanup.cancel();
        case 'ownership':
          outbox.sent = null;
        case 'permission':
          outbox.allowed = false;
        case 'completion':
          outbox.completed = null;
        case 'mailbox':
          mailbox.scope = (
            accountId: 'owner',
            mailbox: 'Sent',
            uidValidity: 13,
          );
      }
      pause.complete();
      expect(await result, MailCleanupResult.skipped);
      expect(mailbox.deletes, 0);
    });
  }

  for (final phase in ['read', 'delete']) {
    for (final change in [
      'cancel',
      'ownership',
      'replacement',
      'permission',
      'completion',
      'reconnect',
      'mailbox',
      'UIDVALIDITY',
    ]) {
      test('queued $phase refuses $change at dispatch', () async {
        final cleanup = start();
        final gate = Completer<void>();
        if (phase == 'read') {
          mailbox.readTurn = gate;
        } else {
          mailbox.dispatch = gate;
        }
        final result = cleanup.tryDelete();
        if (phase == 'delete') await mailbox.queued.future;
        switch (change) {
          case 'cancel':
            cleanup.cancel();
          case 'ownership':
            outbox.sent = null;
          case 'replacement':
            outbox.sent = (scope: _scope, uid: 43, binding: _copy.binding);
          case 'permission':
            outbox.allowed = false;
          case 'completion':
            outbox.completed = _other;
          case 'reconnect':
            mailbox.selection = Object();
          case 'mailbox':
            mailbox.scope = (
              accountId: 'other',
              mailbox: 'Sent',
              uidValidity: 12,
            );
          case 'UIDVALIDITY':
            mailbox.scope = (
              accountId: 'owner',
              mailbox: 'Sent',
              uidValidity: 13,
            );
        }
        gate.complete();
        expect(await result, MailCleanupResult.skipped);
        expect(mailbox.reads, phase == 'read' ? 0 : 1);
        expect(mailbox.deletes, 0);
        expect(mailbox.messages, {42: _copy.binding, 43: _other});
      });
    }
  }

  test(
    'a verification result without its own grant cannot queue deletion',
    () async {
      final cleanup = start();
      mailbox.skipReadGrant = true;
      expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.queued.isCompleted, isFalse);
      final stale = mailbox.readCheck!;
      final priorStop = mailbox.stop;
      mailbox.skipReadGrant = false;
      final gate = mailbox.pause = Completer<void>();
      final retry = cleanup.tryDelete();
      expect(mailbox.stop, isNot(same(priorStop)));
      expect(stale(), isFalse);
      expect(mailbox.readCheck!(), isFalse);
      gate.complete();
      expect(await retry, MailCleanupResult.deleted);
      expect(mailbox.reads, 1);
      expect(mailbox.deletes, 1);
    },
  );

  for (final phase in ['read queue', 'verification', 'delete queue']) {
    test('cancel releases stalled $phase and ignores late failure', () async {
      final cleanup = start();
      final gate = Completer<void>();
      switch (phase) {
        case 'read queue':
          mailbox.readTurn = gate;
        case 'verification':
          mailbox.pause = gate;
        case 'delete queue':
          mailbox.dispatch = gate;
      }
      var finished = false;
      final attempt = cleanup.tryDelete().whenComplete(() => finished = true);
      if (phase == 'delete queue') {
        await mailbox.queued.future;
        expect(mailbox.commandStop, same(mailbox.stop));
      }
      expect(finished, isFalse);
      cleanup.cancel();
      cleanup.cancel();
      await pumpEventQueue(times: 1);
      expect(finished, isTrue);
      expect(await attempt, MailCleanupResult.skipped);
      await mailbox.stop;
      expect(mailbox.readCheck!(), isFalse);
      if (phase == 'delete queue') expect(mailbox.lastCheck!(), isFalse);
      gate.completeError(TimeoutException('late'));
      await pumpEventQueue(times: 1);
      expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.reads, phase == 'read queue' ? 0 : 1);
      expect(mailbox.deletes, 0);
      expect(mailbox.messages, {42: _copy.binding, 43: _other});
    });
  }

  test('cancellation wins over a queued delete confirmation', () async {
    final cleanup = start();
    final gate = mailbox.reply = Completer<void>();
    final attempt = cleanup.tryDelete();
    await mailbox.issued.future;
    gate.complete();
    cleanup.cancel();
    expect(await attempt, MailCleanupResult.uncertain);
    expect(mailbox.deletes, 1);
    expect(mailbox.messages, {43: _other});
  });

  for (final outcome in ['late confirmation', 'lost reply', 'not removed']) {
    test('cancel after issuance stays uncertain for $outcome', () async {
      final cleanup = start();
      final gate = mailbox.reply = Completer<void>();
      final retained = outcome == 'not removed';
      mailbox.uncertainReply = retained;
      var finished = false;
      final attempt = cleanup.tryDelete().whenComplete(() => finished = true);
      await mailbox.issued.future;
      expect(finished, isFalse);
      expect(mailbox.commandStop, same(mailbox.stop));
      cleanup.cancel();
      await pumpEventQueue(times: 1);
      expect(finished, isTrue);
      expect(await attempt, MailCleanupResult.uncertain);
      await mailbox.commandStop;
      expect(mailbox.lastCheck!(), isFalse);
      expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.deletes, 1);
      if (outcome == 'late confirmation') {
        gate.complete();
      } else {
        gate.completeError(TimeoutException('lost reply'));
      }
      await pumpEventQueue(times: 1);
      expect(mailbox.issuing, isFalse);
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.deletes, 1);
      expect(mailbox.messages, {if (retained) 42: _copy.binding, 43: _other});
    });
  }

  test('reselect during verification requires a fresh read', () async {
    final gate = mailbox.pause = Completer<void>();
    final result = start().tryDelete();
    mailbox.selection = Object();
    gate.complete();
    expect(await result, MailCleanupResult.skipped);
    expect(mailbox.queued.isCompleted, isFalse);
    expect(await start().tryDelete(), MailCleanupResult.deleted);
    expect(mailbox.reads, 2);
    expect(mailbox.deletes, 1);
  });

  test('concurrent attempts and restart delete only the owned copy', () async {
    final cleanup = start();
    final pending = cleanup.tryDelete();
    expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
    expect(await pending, MailCleanupResult.deleted);
    expect(mailbox.lastCheck!(), isFalse);
    expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
    expect(mailbox.reads, 1);
    expect(await start().tryDelete(), MailCleanupResult.skipped);
    expect(mailbox.deletes, 1);
    expect(mailbox.messages, {43: _other});
  });

  test('unused authorization expires before the next attempt', () async {
    final cleanup = start();
    mailbox.failBeforeDispatch = true;
    await expectLater(cleanup.tryDelete(), throwsStateError);
    final stale = mailbox.lastCheck!;
    mailbox.failBeforeDispatch = false;
    final retry = cleanup.tryDelete();
    expect(stale(), isFalse);
    expect(await retry, MailCleanupResult.deleted);
    expect(mailbox.deletes, 1);
  });

  for (final outcome in ['error', 'false', 'lost reply']) {
    test('a consumed grant is uncertain after $outcome', () async {
      final cleanup = start();
      mailbox.fail = outcome == 'error';
      mailbox.uncertainReply = outcome == 'false';
      mailbox.lostAfterRemoval = outcome == 'lost reply';
      expect(await cleanup.tryDelete(), MailCleanupResult.uncertain);
      expect(mailbox.lastCheck!(), isFalse);
      mailbox.fail = mailbox.uncertainReply = mailbox.lostAfterRemoval = false;
      expect(await cleanup.tryDelete(), MailCleanupResult.skipped);
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.deletes, 1);
      mailbox.selection = Object();
      outbox.sent = null;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      outbox.sent = _copy;
      final removed = outcome == 'lost reply';
      expect(
        await start().tryDelete(),
        removed ? MailCleanupResult.skipped : MailCleanupResult.deleted,
      );
      expect(mailbox.reads, 3);
      expect(mailbox.deletes, removed ? 1 : 2);
      expect(mailbox.messages, {43: _other});
    });
  }

  test(
    'unsupported exact expunge or success without a grant cannot confirm deletion',
    () async {
      mailbox.exactExpunge = false;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      mailbox.skipGrant = true;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.lastCheck!(), isFalse);
      expect(mailbox.deletes, 0);
      expect(mailbox.messages, {42: _copy.binding, 43: _other});
    },
  );

  test('invalid bindings cannot reach the journal or mailbox', () async {
    for (final bad in ['', 'object', 'z' * 64, '0' * 65]) {
      expect(
        await EmailCleanup(bad, outbox, mailbox).tryDelete(),
        MailCleanupResult.skipped,
      );
    }
    expect(mailbox.reads, 0);
  });

  test(
    'SMTP acceptance grants neither ownership nor recipient completion',
    () async {
      outbox.sent = null;
      outbox.completed = null;
      outbox.allowed = false;
      final smtp = _Submit();
      final io = EmailObjectIo(
        _descriptor.length,
        _descriptor.digest,
        () => true,
      );
      expect(
        await io.send(
          smtp,
          Uint8List.fromList([1, 2]),
          descriptor: _descriptor,
        ),
        MailSubmission.accepted,
      );
      expect(smtp.submitted, isTrue);
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      // Independent local correlation and authenticated recipient evidence.
      outbox.sent = _copy;
      outbox.completed = _other;
      outbox.allowed = true;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      outbox.completed = _copy.binding;
      outbox.allowed = false;
      expect(await start().tryDelete(), MailCleanupResult.skipped);
      expect(mailbox.reads, 0);
      outbox.allowed = true;
      expect(await start().tryDelete(), MailCleanupResult.deleted);
      expect(mailbox.messages, {43: _other});
    },
  );
}
