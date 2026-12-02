import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/email/delta_download.dart';
import 'package:conest/src/email/imap.dart';
import 'package:conest/src/email_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mail_server.dart';

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition timed out');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

EmailCarrierConfig account(FakeMailServer server, {int last = 0, List<DeferredDeltaMail> deferred = const [], int? floor}) => EmailCarrierConfig(
  mail: 'bob@chat.test', password: 'pw', imapHost: 'chat.test', imapPort: server.imapPort,
  smtpHost: 'chat.test', smtpPort: server.smtpPort, mailboxKey: Uint8List(32),
  uidValidity: 7, lastUid: last, deferred: deferred, deferredFloorUid: floor);

String mail(int id) => 'From: <alice@chat.test>\r\nMessage-ID: <$id@chat.test>\r\nContent-Type: multipart/encrypted\r\n\r\nbody';

void main() {
  test('bounded discovery handles sparse UIDs and deletion sequence changes', () async {
    final server = await FakeMailServer.start(); addTearDown(server.close);
    server.deliver('bob@chat.test', mail(1));
    server.mailboxes['bob@chat.test']!.add(FakeMail(0xfffffff0, Uint8List(1)));
    final client = await ImapClient.connect('chat.test', server.imapPort, connector: server.connect);
    addTearDown(client.close);
    await client.login('bob@chat.test', 'pw'); await client.select('INBOX');
    expect(await client.uidPageAfter(1, limit: 1), [0xfffffff0]);
    await client.delete(1);
    expect(await client.uidPageAfter(1), [0xfffffff0]);
    expect(server.sequenceFetchRanges.every((r) => r.$2 - r.$1 < 128), isTrue);
    expect(server.uidSearches, 0);
  });

  test('one Download in a 5000-mail overflow refills only its freed slot', () async {
    final server = await FakeMailServer.start(); addTearDown(server.close);
    for (var i = 1; i <= 5000; i++) { server.deliver('bob@chat.test', mail(i)); }
    final deferred = [for (var i = 1; i <= 128; i++) DeferredDeltaMail(uid: i, size: 100)];
    final channel = EmailCarrierChannel(config: account(server, last: 5000, deferred: deferred, floor: 129),
      connector: server.connect, onFrame: (_, _) {}, deferOtherMail: (_) => true,
      onOtherMailBatch: (mails, cursor) async => [for (final m in mails) m.userRequested]);
    addTearDown(channel.stop); channel.start();
    await until(() => channel.state == EmailCarrierState.connected);
    final baseline = server.metadataRequests;
    await channel.downloadDeferred(7, 1);
    await until(() => channel.config.deferred.any((m) => m.uid == 129));
    expect(channel.config.deferred.length, 128);
    expect(channel.config.deferredFloorUid, 130);
    expect(server.metadataRequests - baseline, lessThan(70));
    expect(server.fetched, [1]);
    expect(server.uidSearches, 0);
  });

  test('poison UID is isolated after three attempts without fetching bodies again', () async {
    final server = await FakeMailServer.start(); addTearDown(server.close);
    server.deliver('bob@chat.test', mail(1)); server.deliver('bob@chat.test', mail(2));
    var attempts = 0, prepares = 0; final committed = <int>[];
    final channel = EmailCarrierChannel(config: account(server), connector: server.connect,
      onFrame: (_, _) {}, prepareOtherMail: (m) async { prepares++; return 100; },
      onOtherMailBatch: (mails, cursor) async {
        if (mails.any((m) => m.uid == 1)) { attempts++; throw const OtherMailRetryException(uid: 1); }
        committed.addAll(mails.map((m) => m.uid)); return List.filled(mails.length, true);
      });
    addTearDown(channel.stop); channel.start();
    await until(() => committed.contains(2));
    // The batch callback records committed before the IMAP UID delete finishes.
    await until(() => !server.mailboxes['bob@chat.test']!.any((m) => m.uid == 2));
    expect(attempts, 3); expect(prepares, 2); expect(server.fetched, [1, 2]);
    expect(channel.config.deferred.single.uid, 1);
    expect(channel.config.deferred.single.reason, 'failed');
    expect(server.mailboxes['bob@chat.test']!.map((m) => m.uid), [1]);
  });

  test('manual unsupported or missing mail keeps its UID and returns an error', () async {
    final server = await FakeMailServer.start(); addTearDown(server.close);
    server.deliver('bob@chat.test', mail(1));
    final channel = EmailCarrierChannel(config: account(server, last: 1,
      deferred: const [DeferredDeltaMail(uid: 1, size: 100), DeferredDeltaMail(uid: 9, size: 100)]),
      connector: server.connect, onFrame: (_, _) {},
      onOtherMailBatch: (mails, cursor) async => List.filled(mails.length, false));
    addTearDown(channel.stop); channel.start();
    await until(() => channel.state == EmailCarrierState.connected);
    await expectLater(channel.downloadDeferred(7, 1), throwsStateError);
    await expectLater(channel.downloadDeferred(7, 9), throwsStateError);
    expect(channel.config.deferred.map((m) => m.uid), [1, 9]);
    expect(server.mailboxes['bob@chat.test']!.length, 1);
  });

  test('local durability retry retains fetched and prepared mail', () async {
    final server = await FakeMailServer.start(); addTearDown(server.close);
    server.deliver('bob@chat.test', mail(1));
    var attempts = 0, prepares = 0;
    final first = Completer<void>();
    final channel = EmailCarrierChannel(config: account(server), connector: server.connect,
      onFrame: (_, _) {}, prepareOtherMail: (m) async { prepares++; return 100; },
      onOtherMailBatch: (mails, cursor) async {
        if (mails.isNotEmpty && ++attempts == 1) { first.complete(); throw const OtherMailRetryException(); }
        return List.filled(mails.length, true);
      });
    addTearDown(channel.stop); channel.start(); await first.future;
    channel.retryPendingMail();
    await until(() => attempts == 2);
    expect(server.fetched, [1]); expect(prepares, 1);
  });
}
