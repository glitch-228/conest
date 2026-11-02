import 'dart:convert';
import 'dart:io';

import 'package:conest/src/email/delta_outbox_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late DeltaOutboxStore store;
  late DateTime now;
  final key = List<int>.generate(32, (i) => i);
  setUp(() async {
    root = await Directory.systemTemp.createTemp('m24c-outbox-r2-');
    now = DateTime.utc(2026, 11, 2);
    store = DeltaOutboxStore(root, key, 'account', now: () => now);
    await store.open({});
  });
  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  DeltaMailDraft draft(
    String id, {
    String? chat,
    bool remote = false,
    List<String> to = const ['one@example.org'],
  }) => DeltaMailDraft(
    to: to,
    body: 'Message-ID: <$id@example.org>\r\n\r\nprivate $id',
    chat: chat ?? id,
    messageId: id,
    remote: remote,
  );
  Future<void> add(List<DeltaMailDraft> drafts) async {
    final staged = await store.prepare(drafts);
    await store.publish(staged);
  }

  test(
    'Delta outgoing payload needs vault publication and stays encrypted',
    () async {
      final staged = await store.prepare([draft('secret')]);
      expect(await store.next(), isNull);
      final bodyFile = File('${root.path}/${staged.added.single}');
      expect(
        latin1.decode(await bodyFile.readAsBytes()),
        isNot(contains('private secret')),
      );
      await store.publish(staged);
      final turn = (await store.next())!;
      expect(await store.body(turn.job), contains('private secret'));
      final published = store.ids;
      await store.close();
      store = DeltaOutboxStore(root, key, 'account', now: () => now);
      await store.open(published);
      expect((await store.next())!.job.id, turn.job.id);
    },
  );

  test('Delta crash before publication prunes prepared payloads', () async {
    final staged = await store.prepare([draft('orphan')]);
    await store.close();
    store = DeltaOutboxStore(root, key, 'account', now: () => now);
    await store.open({});
    expect(await store.next(), isNull);
    expect(await File('${root.path}/${staged.added.single}').exists(), isFalse);
  });

  test(
    'Delta backoff rotates chats while preserving original before edit',
    () async {
      await add([
        draft('original', chat: 'chat'),
        draft('edit', chat: 'chat'),
        draft('other'),
      ]);
      final original = (await store.next())!;
      await store.retry(original);
      final other = (await store.next())!;
      expect(other.job.messageId, 'other');
      await store.accepted(other);
      expect(await store.next(), isNull);
      now = now.add(const Duration(seconds: 30));
      final retried = (await store.next())!;
      expect(retried.job.messageId, 'original');
      await store.accepted(retried);
      expect((await store.next())!.job.messageId, 'edit');
    },
  );

  test('Delta reply flood cannot evict a queued user delete', () async {
    await add([draft('delete', chat: 'user')]);
    await add([for (var i = 0; i < 20; i++) draft('reply$i', remote: true)]);
    expect(store.jobs.any((j) => j.messageId == 'delete'), isTrue);
    expect(store.jobs.where((j) => j.remote).length, lessThanOrEqualTo(8));
    expect(store.failures.any((f) => f.reason == 'replyFull'), isTrue);
  });

  test(
    'Delta DATA split shares payload and retries recipients independently',
    () async {
      await add([
        draft('group', to: ['bad@example.org', 'good@example.org']),
      ]);
      final group = (await store.next())!;
      await store.split(group);
      var first = (await store.next())!;
      expect(first.to, ['bad@example.org']);
      await store.retry(first);
      final good = (await store.next())!;
      expect(good.to, ['good@example.org']);
      await store.accepted(good);
      now = now.add(const Duration(seconds: 30));
      first = (await store.next())!;
      await store.rejected(first);
      expect(store.count, 0);
    },
  );

  test(
    'Delta saturated group recipient does not block another recipient',
    () async {
      await add([for (var i = 0; i < 8; i++) draft('direct$i')]);
      await add([
        draft('group', to: ['one@example.org', 'two@example.org']),
      ]);
      final group = store.jobs.singleWhere((j) => j.messageId == 'group');
      expect(group.recipients.map((r) => r.address), ['two@example.org']);
      expect(store.failures.any((f) => f.reason == 'recipientFull'), isTrue);
    },
  );

  test(
    'Delta limiter refusal preserves attempts but expires visibly at 24 hours',
    () async {
      await add([draft('limited')]);
      await store.retry(
        (await store.next())!,
        limiterWait: const Duration(days: 2),
      );
      expect(store.jobs.single.recipients.single.attempts, 0);
      now = now.add(const Duration(hours: 24));
      expect(await store.next(), isNull);
      expect(store.failures.single.reason, 'expired');
    },
  );

  test(
    'Delta metered classification budget survives restart and bounds strangers',
    () async {
      expect(
        await store.reserveClassification(2 * 1024 * 1024, trusted: false),
        isTrue,
      );
      expect(await store.reserveClassification(1, trusted: false), isFalse);
      await store.close();
      store = DeltaOutboxStore(root, key, 'account', now: () => now);
      await store.open({});
      expect(await store.reserveClassification(1, trusted: false), isFalse);
      expect(
        await store.reserveClassification(30 * 1024 * 1024, trusted: true),
        isTrue,
      );
      expect(await store.reserveClassification(1, trusted: true), isFalse);
      now = now.add(const Duration(days: 1));
      expect(await store.reserveClassification(1, trusted: false), isTrue);
    },
  );

  test(
    'Delta ordinary payloads leave a byte reserve for remote replies',
    () async {
      await store.close();
      store = DeltaOutboxStore(
        root,
        key,
        'account',
        now: () => now,
        payloadLimit: 1000,
        replyReserve: 100,
      );
      await store.open({});
      DeltaMailDraft bytes(String chat, int size, {bool remote = false}) =>
          DeltaMailDraft(
            to: ['$chat@example.org'],
            body: 'x' * size,
            chat: chat,
            remote: remote,
          );
      await add([bytes('one', 800)]);
      await expectLater(store.prepare([bytes('two', 101)]), throwsStateError);
      await add([bytes('reply', 90, remote: true)]);
      expect(store.jobs.where((j) => j.remote), hasLength(1));
    },
  );

  test(
    'Delta remote drafts bound actual staged bytes and reject overlapping stages',
    () async {
      await store.close();
      store = DeltaOutboxStore(
        root,
        key,
        'account',
        now: () => now,
        payloadLimit: 1000,
        replyReserve: 100,
      );
      await store.open({});
      final stage = await store.prepare([
        for (var i = 0; i < 20; i++)
          DeltaMailDraft(
            to: ['reply@example.org'],
            body: 'x' * 80,
            chat: '$i',
            remote: true,
          ),
      ]);
      var bytes = 0;
      await for (final file in root.list()) {
        if (file is File && file.uri.pathSegments.last != 'index') {
          bytes += await file.length();
        }
      }
      expect(bytes, 80 + 28);
      await expectLater(store.prepare([draft('more')]), throwsStateError);
      await store.abort(stage);
      expect(await store.next(), isNull);
    },
  );

  test(
    'Delta actual remote spool rename failure does not fail incoming preparation',
    () async {
      await store.close();
      store = DeltaOutboxStore(
        root,
        key,
        'account',
        now: () => now,
        beforeRename: (target) async {
          if (target.uri.pathSegments.last != 'index') {
            await Directory(target.path).create();
          }
        },
      );
      await store.open({});
      final stage = await store.prepare([draft('reply', remote: true)]);
      expect(stage.added, isEmpty);
      expect(stage.failures.single.reason, 'replyStorage');
      await store.publish(stage);
      expect(store.count, 0);
    },
  );
}
