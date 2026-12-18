import 'dart:async';
import 'dart:convert';

import 'package:conest/src/debug_group_history_trace.dart';
import 'package:conest/src/group_history_wire.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a delayed response misses its request and a fresh pull recovers',
    (tester) async {
      final trace = DebugGroupHistoryTrace();
      final requests = <Map<String, Object?>>[];
      final wire = GroupHistoryWire(
        groupId: 'private-group',
        debugTrace: () => trace,
        send: (_, request) async => requests.add(request),
        localExchange: () => throw UnimplementedError(),
      );
      addTearDown(wire.close);
      Future<bool> reply(String peer, int index) => wire.handle(peer, {
        ...requests[index],
        'type': 'response',
        'payload': {'entries': [], 'next': null},
      });
      final remote = wire.remote('private-peer');
      final first = expectLater(
        remote.inventory('local'),
        throwsA(isA<TimeoutException>()),
      );
      await tester.pump(const Duration(seconds: 31));
      await first;
      final second = remote.inventory('local');
      expect(await reply('private-peer', 0), isFalse);
      expect(await reply('wrong-peer', 1), isFalse);
      expect(await reply('private-peer', 1), isTrue);
      expect((await second).entries, isEmpty);
      final events = (trace.toJson()['events'] as List)
          .cast<Map<String, Object>>();
      expect(events.map((e) => e['stage']), [
        'requestStarted',
        'timedOut',
        'requestStarted',
        'responseUnmatched',
        'responseRejected',
        'responseMatched',
      ]);
      expect(events[0]['rpc'], events[3]['rpc']);
      expect(events[2]['rpc'], events[5]['rpc']);
      expect(events[0]['rpc'], isNot(events[2]['rpc']));
      expect(jsonEncode(events), isNot(contains('private')));
      for (final request in requests) {
        expect(jsonEncode(events), isNot(contains(request['requestId'])));
      }
    },
  );

  test('untrusted fields stay out of reports and work is bounded', () {
    final trace = DebugGroupHistoryTrace();
    for (var i = 0; i < DebugGroupHistoryTrace.capacity + 1; i++) {
      trace.record(HistoryStage.requestHandled, 'private-op', 'private-id');
    }
    final report = trace.toJson();
    expect(report['dropped'], 1);
    expect(report['events'], hasLength(DebugGroupHistoryTrace.capacity));
    expect(jsonEncode(report), isNot(contains('private')));
    trace.stop();
    trace.record(HistoryStage.responseSent, 'events', 'id');
    expect(trace.toJson(), report);
  });
}
