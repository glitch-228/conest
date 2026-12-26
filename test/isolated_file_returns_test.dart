import 'dart:convert';

import 'package:conest/src/isolated_file_returns.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const isolated = bool.fromEnvironment('CONEST_ISOLATED_LAB');

  test('file control observations require an isolated build', () {
    expect(IsolatedFileReturns.start() != null, isolated);
  });

  if (!isolated) return;

  test('batched and retried controls join only known completed files', () {
    final receiver = IsolatedFileReturns.start()!;
    final sender = IsolatedFileReturns.start()!;
    const ack = 'ack-f38fe8a6c6023cec59bf';
    const retry = 'ack-366664d88fc355e530ef';
    receiver.link(ack, 'absent', group: true);
    expect(receiver.forFile('absent', group: true), isNull);
    for (final id in ['private-file-a', 'private-file-b']) {
      receiver.completed(id, group: true);
      receiver.link(ack, id, group: true);
      receiver.link(ack, id, group: true);
    }
    receiver.completed('private-file-a', group: false);
    receiver.handingOff(ack);
    receiver.accepted(ack);
    expect(receiver.forFile('private-file-a', group: false), isEmpty);
    final first = receiver.forFile('private-file-a', group: true)!.single;
    expect(first, receiver.forFile('private-file-b', group: true)!.single);
    expect(first['attempts'], 1);
    expect(first['accepted'], 1);
    expect(sender.report()['incoming'], isEmpty);

    sender.received(ack);
    sender.dispatch(ack);
    receiver.link(retry, 'private-file-a', group: true);
    receiver.handingOff(retry);
    receiver.handingOff(retry);
    receiver.accepted(retry);
    sender.received(retry);
    sender.dispatch(retry);
    sender.opened(retry);
    final sent = receiver.forFile('private-file-a', group: true)!;
    expect(sent.last['tag'], isNot(first['tag']));
    expect(sent.last['attempts'], 2);
    expect(receiver.forFile('private-file-b', group: true), hasLength(1));
    expect(sender.report(), {
      'truncated': false,
      'incoming': [
        {'tag': first['tag'], 'received': 1, 'dispatch': 1},
        {'tag': sent.last['tag'], 'received': 1, 'dispatch': 1, 'opened': 1},
      ],
    });
    final json = jsonEncode([sent, sender.report()]);
    for (final secret in [ack, retry, 'private-file']) {
      expect(json, isNot(contains(secret)));
    }
  });

  test('bounds preserve earlier links and report dropped observations', () {
    final trace = IsolatedFileReturns.start()!;
    for (var i = 0; i <= IsolatedFileReturns.maxFiles; i++) {
      trace.completed('file-$i', group: false);
    }
    for (var i = 0; i <= IsolatedFileReturns.maxIncoming; i++) {
      trace.received('nonce-$i');
      trace.link('nonce-$i', 'file-0', group: false);
    }
    expect(trace.report()['truncated'], isTrue);
    expect(
      trace.report()['incoming'],
      hasLength(IsolatedFileReturns.maxIncoming),
    );
    expect(
      trace.forFile('file-0', group: false),
      hasLength(IsolatedFileReturns.maxOutgoing),
    );
    expect(
      trace.forFile('file-${IsolatedFileReturns.maxFiles}', group: false),
      isNull,
    );
  });
}
