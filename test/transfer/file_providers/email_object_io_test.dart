import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/email/carrier_mail.dart';
import 'package:conest/src/transfer/file_providers/email_object_io.dart';
import 'package:conest/src/transfer/file_providers/provider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

ProviderDescriptor _object({
  String? membership = 'membership',
  String recipient = 'peer',
  int length = 2,
  String? digest,
}) => ProviderDescriptor(
  providerId: 'email',
  transferId: 'transfer',
  objectId: 'piece',
  recipientId: recipient,
  length: length,
  digest: digest ?? sha256.convert([1, 2]).toString(),
  expiresAtMs: 2000,
  groupId: membership == null ? null : 'group',
  membershipId: membership,
);

// Represents one established, bounded authoritative namespace. Only this
// synthetic disk survives reopening the adapter. No production storage.
final class _Journal {
  final Set<(String, String)> committed = {};
  int capacity = 4;
  bool missing = false;
  bool corrupt = false;
  bool failWrite = false;
  int submissions = 0;
  bool reserve(String account, ProviderDescriptor pinned) {
    if (missing || corrupt || committed.length >= capacity) return false;
    if (failWrite) throw StateError('durability failed');
    return committed.add((account, pinned.binding));
  }
}

final class _Mail implements ObjectSmtp, ObjectImap {
  _Mail({_Journal? journal, this.account = 'local', ProviderDescriptor? pinned})
    : journal = journal ?? _Journal(),
      pinned = pinned ?? _object();

  final _Journal journal;
  final String account;
  final ProviderDescriptor pinned;
  @override
  Object incarnation = Object();
  bool member = true;
  bool retention = true;
  bool signed = true;
  int now = 1000;
  Completer<void>? commitGate;
  final committing = Completer<void>();
  final committed = Completer<void>();
  Completer<void>? ack;
  Uint8List? submitted;
  bool immutable = false;
  bool dispatchedWithMarker = false;

  @override
  bool permits(ProviderDescriptor descriptor) =>
      descriptor.binding == pinned.binding &&
      member &&
      retention &&
      signed &&
      now < pinned.expiresAtMs;

  @override
  Future<bool> reserve(
    ProviderDescriptor descriptor,
    Future<void> cancelled,
  ) async {
    if (!permits(descriptor) || !identical(cancelled, stop)) return false;
    final original = incarnation;
    committing.complete();
    await commitGate?.future;
    // A write already in progress may commit after cancellation.
    final won = journal.reserve(account, pinned);
    committed.complete();
    return won && permits(descriptor) && identical(original, incarnation);
  }

  final piece = Uint8List.fromList([1, 2]);
  Uint8List? message = Uint8List.fromList([7, 8, 9]);
  Uint8List? decoded = Uint8List.fromList([1, 2]);
  final encoding = Completer<void>();
  final calls = <String>[];
  Future<void>? stop;
  void Function()? onSubmit;
  final queued = Completer<void>();
  Completer<void>? release;
  bool Function()? lastCheck;
  Object selection = Object();
  late String receivedBinding = pinned.binding;
  final waitingToRead = Completer<void>();
  Completer<void>? readTurn;
  final reading = Completer<void>();
  Completer<void>? delayPeek;
  final decoding = Completer<void>();
  Completer<void>? delayDecode;

  @override
  Future<Uint8List> encode(Uint8List sealed, Future<void> cancelled) async {
    calls.add('encode');
    stop = cancelled;
    if (!encoding.isCompleted) encoding.complete();
    await Future<void>.value();
    expect(sealed, [1, 2]);
    return message!;
  }

  @override
  Future<void> submit(
    Uint8List bytes,
    Future<void> cancelled, {
    required bool Function() authorize,
  }) async {
    lastCheck = authorize;
    queued.complete();
    await release?.future;
    if (!authorize()) return;
    calls.add('submit');
    dispatchedWithMarker = journal.committed.contains((
      account,
      pinned.binding,
    ));
    submitted = bytes;
    journal.submissions++;
    try {
      final first = bytes.first;
      bytes[0] = first;
    } on UnsupportedError {
      immutable = true;
    }
    onSubmit?.call();
    await ack?.future;
  }

  @override
  Future<Uint8List?> peek(int maxBytes, Future<void> cancelled) async {
    stop = cancelled;
    expect(maxBytes, maxCarrierMailBytes);
    if (!waitingToRead.isCompleted) waitingToRead.complete();
    if (readTurn != null) await readTurn!.future;
    calls.add('peek');
    if (!reading.isCompleted) reading.complete();
    if (delayPeek != null) await delayPeek!.future;
    return message;
  }

  @override
  Future<Uint8List?> decode(
    Uint8List bytes,
    int maxBytes,
    Future<void> cancelled,
  ) async {
    calls.add('decode');
    expect(cancelled, same(stop));
    expect(bytes, message);
    expect(bytes, isNot(same(message)));
    expect(maxBytes, pinned.length);
    if (!decoding.isCompleted) decoding.complete();
    await delayDecode?.future;
    return receivedBinding == pinned.binding ? decoded : null;
  }
}

void main() {
  final digest = sha256.convert([1, 2]).toString();
  late _Mail mail;
  late EmailObjectIo io;
  late bool allowed;

  setUp(() {
    mail = _Mail();
    allowed = true;
    io = EmailObjectIo(2, digest, () => allowed);
  });

  test('invalid lengths and denied access never touch a port', () async {
    for (final length in [0, -1, maxCarrierMailBytes + 1]) {
      final attempt = EmailObjectIo(length, digest, () => true);
      expect(await attempt.fetch(mail), isNull);
    }
    expect(
      await io.send(mail, Uint8List(1), descriptor: mail.pinned),
      MailSubmission.skipped,
    );
    allowed = false;
    expect(await EmailObjectIo(2, digest, () => allowed).fetch(mail), isNull);
    expect(mail.calls, isEmpty);
  });

  test('malformed digests never reach either port', () async {
    for (final value in ['', digest.toUpperCase(), '${digest}0']) {
      final sender = EmailObjectIo(2, value, () => true);
      expect(
        await sender.send(mail, mail.piece, descriptor: mail.pinned),
        MailSubmission.skipped,
      );
      expect(await EmailObjectIo(2, value, () => true).fetch(mail), isNull);
    }
    expect(mail.calls, isEmpty);
  });

  test('same-length substitution cannot be sent or delivered', () async {
    final other = Uint8List.fromList([2, 1]);
    expect(
      await io.send(mail, other, descriptor: mail.pinned),
      MailSubmission.skipped,
    );
    expect(mail.calls, isEmpty);
    mail.decoded = other;
    expect(await EmailObjectIo(2, digest, () => true).fetch(mail), isNull);
    expect(mail.calls, ['peek', 'decode']);
  });

  test('large decoded pieces are checked against the signed digest', () async {
    const size = 65537;
    final bytes = Uint8List(size);
    final hash = sha256.convert(bytes).toString();
    mail = _Mail(
      pinned: _object(length: size, digest: hash, membership: null),
    );
    mail.decoded = bytes;
    final copy = await EmailObjectIo(size, hash, () => true).fetch(mail);
    bytes.last = 1;
    expect(copy?.last, 0);
    expect(await EmailObjectIo(size, hash, () => true).fetch(mail), isNull);
  });

  test('revocation while verifying stops encoding', () async {
    final pending = io.send(mail, mail.piece, descriptor: mail.pinned);
    allowed = false;
    expect(await pending, MailSubmission.skipped);
    expect(mail.calls, isEmpty);
  });

  test('snapshots input and submits once even with concurrent calls', () async {
    final pending = io.send(mail, mail.piece, descriptor: mail.pinned);
    mail.piece[0] = 4;
    expect(
      await io.send(mail, mail.piece, descriptor: mail.pinned),
      MailSubmission.skipped,
    );
    expect(await pending, MailSubmission.accepted);
    expect(mail.submitted, [7, 8, 9]);
    expect(mail.immutable, isTrue);
    expect(mail.dispatchedWithMarker, isTrue);
    expect(mail.calls, ['encode', 'submit']);
  });

  test('SMTP checks the complete encoded message size', () async {
    for (final size in [0, maxCarrierMailBytes + 1, maxCarrierMailBytes]) {
      mail.message = Uint8List(size);
      final attempt = EmailObjectIo(2, digest, () => true);
      final result = await attempt.send(
        mail,
        mail.piece,
        descriptor: mail.pinned,
      );
      expect(
        result,
        size == maxCarrierMailBytes
            ? MailSubmission.accepted
            : MailSubmission.skipped,
      );
    }
    expect(mail.calls, ['encode', 'encode', 'encode', 'submit']);
  });

  test('cancellation during encoding prevents submission', () async {
    final pending = io.send(mail, mail.piece, descriptor: mail.pinned);
    await mail.encoding.future;
    io.cancel();
    await mail.stop;
    expect(await pending, MailSubmission.skipped);
    expect(mail.calls, ['encode']);
  });

  for (final change in ['cancel', 'revoke']) {
    test('queued SMTP refuses $change at dispatch', () async {
      final gate = mail.release = Completer<void>();
      final result = io.send(mail, mail.piece, descriptor: mail.pinned);
      await mail.queued.future;
      if (change == 'cancel') {
        io.cancel();
      } else {
        allowed = false;
      }
      gate.complete();
      expect(await result, MailSubmission.uncertain);
      allowed = true;
      expect(mail.lastCheck!(), isFalse);
      expect(mail.calls, ['encode']);
    });
  }

  test('failed queue cannot reuse its authorization', () async {
    final gate = mail.release = Completer<void>();
    final result = io.send(mail, mail.piece, descriptor: mail.pinned);
    await mail.queued.future;
    gate.completeError(TimeoutException('queue'));
    expect(await result, MailSubmission.uncertain);
    expect(mail.lastCheck!(), isFalse);
    expect(mail.calls, ['encode']);
  });

  test('lost SMTP acknowledgement leaves delivery uncertain', () async {
    mail.onSubmit = () {
      expect(mail.lastCheck!(), isFalse);
      throw TimeoutException('ack');
    };
    expect(
      await io.send(mail, mail.piece, descriptor: mail.pinned),
      MailSubmission.uncertain,
    );
    expect(
      await io.send(mail, mail.piece, descriptor: mail.pinned),
      MailSubmission.skipped,
    );
    expect(mail.calls, ['encode', 'submit']);
  });

  test('cancellation during submission leaves delivery uncertain', () async {
    mail.onSubmit = io.cancel;
    expect(
      await io.send(mail, mail.piece, descriptor: mail.pinned),
      MailSubmission.uncertain,
    );
    expect(
      await io.send(mail, mail.piece, descriptor: mail.pinned),
      MailSubmission.skipped,
    );
    expect(mail.calls, ['encode', 'submit']);
  });

  test('missing, empty and oversized mail never reaches decode', () async {
    for (final size in [null, 0, maxCarrierMailBytes + 1]) {
      mail.message = size == null ? null : Uint8List(size);
      expect(await EmailObjectIo(2, digest, () => true).fetch(mail), isNull);
    }
    expect(mail.calls, ['peek', 'peek', 'peek']);
  });

  test('authorization lost during peek prevents decoding', () async {
    final pending = io.fetch(mail);
    allowed = false;
    expect(await pending, isNull);
    expect(mail.calls, ['peek']);
  });

  test('rejects failed authentication and wrong decoded lengths', () async {
    for (final size in [null, 1, 3]) {
      mail.decoded = size == null ? null : Uint8List(size);
      expect(await EmailObjectIo(2, digest, () => true).fetch(mail), isNull);
    }
    expect(mail.calls, ['peek', 'decode', 'peek', 'decode', 'peek', 'decode']);
  });

  test('identical bytes from another signed offer fail decoding', () async {
    mail.receivedBinding = _object(recipient: 'other').binding;
    expect(await io.fetch(mail), isNull);
    expect(mail.calls, ['peek', 'decode']);
  });

  test('late decode is discarded and restart reads a fresh copy', () async {
    final gate = mail.delayDecode = Completer<void>();
    final pending = io.fetch(mail);
    await mail.decoding.future;
    expect(mail.calls, ['peek', 'decode']);
    io.cancel();
    gate.complete();
    expect(await pending, isNull);
    expect(await io.fetch(mail), isNull);
    final copy = await EmailObjectIo(2, digest, () => allowed).fetch(mail);
    mail.decoded![0] = 5;
    expect(copy, [1, 2]);
    expect(mail.calls, ['peek', 'decode', 'peek', 'decode']);
  });

  Future<MailSubmission> send(
    _Mail owner, {
    EmailObjectIo? attempt,
    ProviderDescriptor? descriptor,
  }) => (attempt ?? EmailObjectIo(2, digest, () => true)).send(
    owner,
    owner.piece,
    descriptor: descriptor ?? owner.pinned,
  );

  test(
    'concurrent adapters have one winner and reopening cannot resend',
    () async {
      final other = _Mail(journal: mail.journal);
      final gate = Completer<void>();
      mail.commitGate = other.commitGate = gate;
      final first = send(mail);
      final second = send(other);
      await Future.wait([mail.committing.future, other.committing.future]);
      expect(mail.journal.submissions, 0);
      gate.complete();
      expect(
        await Future.wait([first, second]),
        unorderedEquals([MailSubmission.accepted, MailSubmission.uncertain]),
      );
      expect(
        await send(_Mail(journal: mail.journal)),
        MailSubmission.uncertain,
      );
      expect(mail.journal.submissions, 1);
      expect(mail.journal.committed, hasLength(1));
    },
  );

  test('the owner checks the complete binding and isolates accounts', () async {
    final journal = mail.journal;
    final other = _object(membership: 'other');
    expect(await send(mail, descriptor: other), MailSubmission.skipped);
    expect(mail.calls, isEmpty);
    expect(journal.committed, isEmpty);
    expect(await send(mail), MailSubmission.accepted);
    expect(
      await send(_Mail(journal: journal, account: 'second')),
      MailSubmission.accepted,
    );
    expect(
      await send(_Mail(journal: journal, pinned: other)),
      MailSubmission.accepted,
    );
    expect(
      await send(
        _Mail(
          journal: journal,
          pinned: _object(recipient: 'other'),
        ),
      ),
      MailSubmission.accepted,
    );
    expect(journal.committed, hasLength(4));
    expect(journal.submissions, 4);
  });

  test(
    'full journal refuses admission without evicting an earlier marker',
    () async {
      final journal = mail.journal..capacity = 1;
      expect(await send(mail), MailSubmission.accepted);
      expect(
        await send(_Mail(journal: journal, account: 'other')),
        MailSubmission.uncertain,
      );
      expect(journal.committed.single, ('local', mail.pinned.binding));
      expect(journal.submissions, 1);
    },
  );

  for (final damaged in ['missing', 'corrupt', 'write failure']) {
    test('established journal refuses $damaged', () async {
      final journal = mail.journal
        ..missing = damaged == 'missing'
        ..corrupt = damaged == 'corrupt'
        ..failWrite = damaged == 'write failure';
      expect(await send(mail), MailSubmission.uncertain);
      expect(journal.submissions, 0);
      expect(journal.committed, isEmpty);
    });
  }

  test('encoded bytes are snapshotted before persistence', () async {
    final gate = mail.commitGate = Completer<void>();
    final result = send(mail);
    await mail.committing.future;
    mail.message![0] = 123;
    expect(mail.queued.isCompleted, isFalse);
    gate.complete();
    expect(await result, MailSubmission.accepted);
    expect(mail.submitted, [7, 8, 9]);
    expect(mail.immutable, isTrue);
  });

  test('cancel before reserve never opens the journal', () async {
    io.cancel();
    expect(await send(mail, attempt: io), MailSubmission.skipped);
    expect(mail.committing.isCompleted, isFalse);
    expect(mail.journal.committed, isEmpty);
  });

  test(
    'cancel during persistence preserves uncertainty even if it commits late',
    () async {
      final gate = mail.commitGate = Completer<void>();
      final result = send(mail, attempt: io);
      await mail.committing.future;
      io.cancel();
      expect(await result, MailSubmission.uncertain);
      gate.complete();
      await mail.committed.future;
      expect(mail.queued.isCompleted, isFalse);
      expect(
        await send(_Mail(journal: mail.journal)),
        MailSubmission.uncertain,
      );
      expect(mail.journal.submissions, 0);
    },
  );

  for (final stage in ['encoding', 'reserve', 'paced']) {
    for (final reason in [
      'session',
      'membership',
      'retention',
      'signature',
      'expiry',
      'policy',
    ]) {
      test('losing $reason during $stage prevents submission', () async {
        final gate = Completer<void>();
        if (stage == 'reserve') mail.commitGate = gate;
        if (stage == 'paced') mail.release = gate;
        final result = send(mail, attempt: io);
        await switch (stage) {
          'encoding' => mail.encoding.future,
          'reserve' => mail.committing.future,
          _ => mail.queued.future,
        };
        switch (reason) {
          case 'session':
            mail.incarnation = Object();
          case 'membership':
            mail.member = false;
          case 'retention':
            mail.retention = false;
          case 'signature':
            mail.signed = false;
          case 'expiry':
            mail.now = mail.pinned.expiresAtMs;
          default:
            allowed = false;
        }
        gate.complete();
        expect(
          await result,
          stage == 'encoding'
              ? MailSubmission.skipped
              : MailSubmission.uncertain,
        );
        expect(mail.journal.submissions, 0);
        expect(mail.committing.isCompleted, stage != 'encoding');
        if (stage != 'encoding') {
          expect(
            await send(_Mail(journal: mail.journal)),
            MailSubmission.uncertain,
          );
          expect(mail.journal.submissions, 0);
        }
      });
    }
  }

  for (final outcome in ['lost', 'throw', 'stall']) {
    test(
      'accepted SMTP with $outcome reply cannot submit a second time',
      () async {
        final dispatched = Completer<void>();
        final gate = mail.ack = Completer<void>();
        mail.onSubmit = dispatched.complete;
        final result = send(mail, attempt: io);
        await dispatched.future;
        expect(mail.dispatchedWithMarker, isTrue);
        if (outcome == 'stall') {
          io.cancel();
        } else {
          gate.completeError(
            outcome == 'lost'
                ? TimeoutException('lost reply')
                : StateError('failed reply'),
          );
        }
        expect(await result, MailSubmission.uncertain);
        expect(mail.lastCheck!(), isFalse);
        expect(
          await send(_Mail(journal: mail.journal)),
          MailSubmission.uncertain,
        );
        expect(mail.journal.submissions, 1);
        if (!gate.isCompleted) gate.complete();
      },
    );
  }
}
