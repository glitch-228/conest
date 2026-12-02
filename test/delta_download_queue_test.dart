import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/email/carrier_mail.dart';
import 'package:conest/src/email/delta_download.dart';
import 'package:conest/src/email_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mail_server.dart';

void main() {
  late FakeMailServer server;
  final channels = <EmailCarrierChannel>[];
  const user = 'bob@chat.test';
  EmailCarrierConfig account() => EmailCarrierConfig(
    mail: user,
    password: 'password',
    imapHost: 'chat.test',
    imapPort: 993,
    smtpHost: 'chat.test',
    smtpPort: 465,
    mailboxKey: EmailCarrierConfig.newMailboxKey(),
    uidValidity: 7,
  );
  String message(String id, {int bytes = 10, String extra = ''}) =>
      'From: <alice@chat.test>\r\nMessage-ID: <$id>\r\n$extra'
      'Content-Type: multipart/encrypted\r\n\r\n${'x' * bytes}';
  Future<void> until(bool Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('mail queue did not progress');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  setUp(() async {
    server = await FakeMailServer.start();
    channels.clear();
  });
  tearDown(() async {
    for (final channel in channels) {
      await channel.stop();
    }
    await server.close();
  });

  test(
    'Delta full deferred list preserves overflow UIDs and delivers later mail',
    () async {
      var saved = account();
      final received = <int>[];
      final channel = EmailCarrierChannel(
        config: saved,
        connector: server.connect,
        onFrame: (_, _) {},
        deferOtherMail: (size) => size > 64000,
        onOtherMailBatch: (mails, cursor) async {
          saved = cursor;
          received.addAll(mails.map((m) => m.uid));
          return List.filled(mails.length, true);
        },
      );
      channels.add(channel);
      for (var i = 0; i < 129; i++) {
        server.deliver(user, message('large-$i', bytes: 65000));
      }
      server.deliver(user, message('tail'));
      final tail = server.mailboxes[user]!.last;
      channel.start();
      await until(() => tail.deleted);
      expect(saved.deferred, hasLength(128));
      expect(saved.deferredFloorUid, 129);
      expect(saved.lastUid, tail.uid);
      expect(received, [tail.uid]);
      final restored = EmailCarrierConfig.fromJson(saved.toJson())!;
      expect(restored.deferredFloorUid, 129);
      await channel
          .downloadDeferred(7, saved.deferred.first.uid)
          .timeout(const Duration(seconds: 3));
      await until(() => saved.deferred.any((m) => m.uid == 129));
      expect(saved.deferred, hasLength(128));
      expect(saved.deferredFloorUid, isNull);
    },
  );

  test('Delta partial overflow page keeps its next undiscovered UID', () async {
    var saved = account();
    final channel = EmailCarrierChannel(
      config: saved,
      connector: server.connect,
      onFrame: (_, _) {},
      deferOtherMail: (size) => size > 64000,
      onOtherMailBatch: (mails, cursor) async {
        saved = cursor;
        return List.filled(mails.length, true);
      },
    );
    channels.add(channel);
    for (var i = 0; i < 257; i++) {
      server.deliver(user, message('large-$i', bytes: 65000));
    }
    server.deliver(user, message('tail'));
    final tail = server.mailboxes[user]!.last;
    channel.start();
    await until(() => tail.deleted);
    expect(saved.deferredFloorUid, 129);
    await channel.downloadDeferred(7, saved.deferred.first.uid);
    await until(() => saved.deferred.any((mail) => mail.uid == 129));
    expect(
      saved.deferredFloorUid, 130,
      reason: 'unvisited backlog must remain discoverable',
    );
    expect(EmailCarrierConfig.fromJson(saved.toJson())!.deferredFloorUid, 130);
  });

  test('Delta storage retry releases storage UIDs but preserves poison parking', () async {
    var saved = account();
    var capacityAvailable = false;
    var poisonAttempts = 0;
    final channel = EmailCarrierChannel(
      config: saved,
      connector: server.connect,
      onFrame: (_, _) {},
      deferOtherMail: (_) => false,
      onOtherMailBatch: (mails, cursor) async {
        if (mails.any((mail) => mail.uid == 1)) {
          poisonAttempts++;
          throw const OtherMailRetryException(uid: 1);
        }
        if (!capacityAvailable && mails.any((mail) => mail.uid == 2)) {
          throw const OtherMailRetryException(deferredUids: [2]);
        }
        saved = cursor;
        return List.filled(mails.length, true);
      },
    );
    channels.add(channel);
    server.deliver(user, message('poison'));
    server.deliver(user, message('storage'));
    server.deliver(user, message('tail'));
    final storage = server.mailboxes[user]![1];
    final tail = server.mailboxes[user]!.last;
    channel.start();
    await until(() => tail.deleted);
    expect(saved.deferred.map((mail) => mail.reason), ['failed', 'storage']);
    expect(poisonAttempts, EmailCarrierChannel.maxOtherMailAttempts);
    expect(storage.deleted, isFalse);
    capacityAvailable = true;
    channel.retryPendingMail();
    await until(() => storage.deleted);
    expect(saved.deferred.single.uid, 1);
    expect(poisonAttempts, EmailCarrierChannel.maxOtherMailAttempts);
    expect(server.fetched.where((uid) => uid == 1), hasLength(1));
    expect(server.fetched.where((uid) => uid == 2), hasLength(2));
  });

  test('Delta capacity event fills overflow after a full queue frees one slot', () async {
    var saved = account().copyWith(
      lastUid: 129,
      deferredFloorUid: 129,
      deferred: [
        for (var uid = 1; uid <= 128; uid++)
          DeferredDeltaMail(
            uid: uid, size: uid == 1 ? 10 : 65000,
            reason: uid == 1 ? 'storage' : 'policy',
          ),
      ],
    );
    final channel = EmailCarrierChannel(
      config: saved,
      connector: server.connect,
      onFrame: (_, _) {},
      deferOtherMail: (size) => size > 64000,
      onOtherMailBatch: (mails, cursor) async {
        saved = cursor;
        return List.filled(mails.length, true);
      },
    );
    channels.add(channel);
    server.deliver(user, message('storage-retry'));
    for (var i = 2; i <= 129; i++) {
      server.deliver(user, message('large-$i', bytes: 65000));
    }
    final first = server.mailboxes[user]!.first;
    channel.start();
    await until(() => server.idleCommands > 0);
    channel.retryPendingMail();
    await until(() => first.deleted);
    await until(() => saved.deferred.any((mail) => mail.uid == 129));
    expect(saved.deferred, hasLength(128));
    expect(saved.deferredFloorUid, isNull);
    expect(
      server.sequenceFetchRanges.every((range) => range.$2 - range.$1 < 128),
      isTrue, reason: 'continuation retains the bounded UID page size',
    );
    expect(server.fetched, [1]);
  });

  test('Delta overflow continues after a full page of handled carrier UIDs', () async {
    var saved = account().copyWith(
      lastUid: 258,
      deferredFloorUid: 129,
      deferred: [
        for (var uid = 1; uid <= 128; uid++)
          DeferredDeltaMail(uid: uid, size: 65000),
      ],
    );
    final frames = <Uint8List>[];
    final channel = EmailCarrierChannel(
      config: saved,
      connector: server.connect,
      onFrame: (_, frame) => frames.add(frame),
      deferOtherMail: (size) => size > 64000,
      onOtherMailBatch: (mails, cursor) async {
        saved = cursor;
        return List.filled(mails.length, true);
      },
    );
    channels.add(channel);
    for (var uid = 1; uid <= 128; uid++) {
      server.deliver(user, message('large-$uid', bytes: 65000));
    }
    for (var uid = 129; uid <= 257; uid++) {
      server.deliver(user, CarrierMail.build(
        from: 'alice@chat.test', to: user, mailboxKey: saved.mailboxKey,
        frame: Uint8List.fromList([17, uid % 256]), date: DateTime.utc(2026, 12, 2),
      ));
    }
    server.deliver(user, message('hidden-delta', bytes: 65000));
    channel.start();
    await until(() => channel.state == EmailCarrierState.connected);
    await channel.downloadDeferred(7, 1);
    await until(() => saved.deferred.any((mail) => mail.uid == 258));
    expect(saved.deferred, hasLength(128));
    expect(saved.deferredFloorUid, isNull);
    expect(
      server.sequenceFetchRanges.every((range) => range.$2 - range.$1 < 128),
      isTrue, reason: 'continuation retains the bounded UID page size',
    );
    expect(frames, hasLength(129));
    expect(server.fetched.where((uid) => uid == 258), isEmpty,
      reason: 'large Delta mail stays deferred, not consumed while scanning');
  });

  test('Delta parking each batch reuses its UID discovery work', () async {
    var saved = account();
    final channel = EmailCarrierChannel(
      config: saved,
      connector: server.connect,
      onFrame: (_, _) {},
      deferOtherMail: (_) => false,
      onOtherMailBatch: (mails, cursor) async {
        if (mails.isNotEmpty) {
          throw OtherMailRetryException(
            deferredUids: mails.map((m) => m.uid).toList(),
          );
        }
        saved = cursor;
        return [];
      },
    );
    channels.add(channel);
    for (var i = 0; i < 100; i++) {
      server.deliver(user, message('small-file-$i'));
    }
    final last = server.mailboxes[user]!.last.uid;
    channel.start();
    await until(() => saved.lastUid == last);
    expect(saved.deferred, hasLength(100));
    expect(server.uidSearches, lessThanOrEqualTo(2));
  });

  test(
    'Delta optional malformed and long headers cannot block or lose a deferred UID',
    () async {
      var saved = account();
      final channel = EmailCarrierChannel(
        config: saved,
        connector: server.connect,
        onFrame: (_, _) {},
        deferOtherMail: (size) => size > 64000,
        onOtherMailBatch: (mails, cursor) async {
          saved = cursor;
          return List.filled(mails.length, true);
        },
      );
      channels.add(channel);
      server.deliver(
        user,
        message('header-big', bytes: 65000, extra: 'From: ${'z' * 20000}\r\n'),
      );
      server.deliver(user, message('z' * 300, bytes: 65000));
      server.deliver(
        user,
        message('invalid-name', bytes: 65000, extra: 'Invalid Name: x\r\n'),
      );
      server.deliver(user, message('tail'));
      final tail = server.mailboxes[user]!.last;
      channel.start();
      await until(() => tail.deleted);
      expect(saved.deferred, hasLength(3));
      expect(
        EmailCarrierConfig.fromJson(saved.toJson())!.deferred,
        hasLength(3),
      );
      expect(saved.deferred[1].messageId, isEmpty);
      expect(saved.deferred[2].from, isEmpty);
      expect(server.fetched, [tail.uid]);
    },
  );

  test(
    'Delta Download queued during an active fetch runs before IDLE',
    () async {
      var saved = account();
      final channel = EmailCarrierChannel(
        config: saved,
        connector: server.connect,
        onFrame: (_, _) {},
        deferOtherMail: (_) => true,
        onOtherMailBatch: (mails, cursor) async {
          saved = cursor;
          return List.filled(mails.length, true);
        },
      );
      channels.add(channel);
      server.deliver(user, message('first'));
      server.deliver(user, message('second'));
      channel.start();
      await until(() => saved.deferred.length == 2);
      final first = saved.deferred.first.uid, second = saved.deferred.last.uid;
      final started = Completer<void>(), release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.beforeBodyFetch = (mail) async {
        if (mail.uid == first) {
          started.complete();
          await release.future;
        }
      };
      final firstDone = channel.downloadDeferred(7, first);
      await started.future;
      final secondDone = channel.downloadDeferred(7, second);
      release.complete();
      await Future.wait([
        firstDone,
        secondDone,
      ]).timeout(const Duration(seconds: 3));
      expect(server.fetched, [first, second]);
      expect(saved.deferred, isEmpty);
    },
  );

  test(
    'Delta unsavable mail is parked after bounded retries without blocking later mail',
    () async {
      var saved = account();
      var attempts = 0;
      final gaveUp = <int>[];
      final channel = EmailCarrierChannel(
        config: saved,
        connector: server.connect,
        onFrame: (_, _) {},
        deferOtherMail: (_) => false,
        onOtherMailGaveUp: gaveUp.add,
        onOtherMailBatch: (mails, cursor) async {
          if (mails.any((m) => m.uid == 1)) {
            attempts++;
            throw const OtherMailRetryException(uid: 1);
          }
          saved = cursor;
          return List.filled(mails.length, true);
        },
      );
      channels.add(channel);
      server.deliver(user, message('poison'));
      server.deliver(user, message('tail'));
      final tail = server.mailboxes[user]!.last;
      channel.start();
      await until(() => tail.deleted);
      expect(attempts, EmailCarrierChannel.maxOtherMailAttempts);
      expect(gaveUp, [1]);
      expect(saved.deferred.single.uid, 1);
      expect(server.mailboxes[user]!.single.deleted, isFalse);
    },
  );

  test(
    'Delta enabled preserves large Conest carrier delivery on metered links',
    () async {
      final config = account();
      final frames = <Uint8List>[];
      final channel = EmailCarrierChannel(
        config: config,
        connector: server.connect,
        onFrame: (_, frame) => frames.add(frame),
        deferOtherMail: (size) => size > 64000,
        onOtherMailBatch: (mails, cursor) async =>
            List.filled(mails.length, false),
      );
      channels.add(channel);
      final frame = Uint8List(100000)..[0] = 17;
      server.deliver(
        user,
        CarrierMail.build(
          from: 'alice@chat.test',
          to: user,
          mailboxKey: config.mailboxKey,
          frame: frame,
          date: DateTime.now(),
        ),
      );
      channel.start();
      await until(() => frames.isNotEmpty);
      expect(frames.single, frame);
      expect(channel.config.deferred, isEmpty);
      expect(server.prefixesFetched, [1]);
    },
  );
}
