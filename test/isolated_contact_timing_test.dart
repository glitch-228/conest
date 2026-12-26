import 'dart:convert';

import 'package:conest/src/isolated_contact_timing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const isolated = bool.fromEnvironment('CONEST_ISOLATED_LAB');

  test('contact timings never sample an ordinary build', () {
    var reads = 0;
    final timing = IsolatedContactTimings.start(() => ++reads);
    expect(timing != null, isolated);
    expect(reads, 0);
  });

  if (!isolated) return;

  test('elapsed stages partition one handler even with overlapping sends', () {
    var now = 100;
    final trace = IsolatedContactTimings.start(() => now)!;
    final handler = trace.begin(ContactOperation.incomingUpdate)!;
    now += 10;
    handler.enter(ContactStage.verifyInvite);
    now += 20;
    handler.enter(ContactStage.persistence);
    final answer = trace.begin(ContactOperation.answerDelivery)!;
    now += 30;
    handler.enter(ContactStage.groupRefresh);
    now += 40;
    handler.enter(ContactStage.persistence);
    now += 50;
    handler.finish();
    handler.finish();
    final snapshot = trace.toJson();
    expect(snapshot['handlers'], [
      {
        'operation': 'incomingUpdate',
        'totalUs': 150,
        'stagesUs': {
          'other': 10,
          'verifyInvite': 20,
          'persistence': 80,
          'groupRefresh': 40,
        },
      },
    ]);
    expect(snapshot['active'], 1);
    now += 100;
    answer.finish();
    expect(snapshot['deliveryAttempts'], [
      {'operation': 'answerDelivery'},
    ]);
    expect(trace.toJson()['deliveryAttempts'], [
      {
        'operation': 'answerDelivery',
        'totalUs': 220,
        'stagesUs': {'delivery': 220},
      },
    ]);
  });

  test('contact scopes stop at the work and history limits and retire', () {
    var reads = 0;
    final trace = IsolatedContactTimings.start(() => ++reads)!;
    final scopes = List.generate(
      IsolatedContactTimings.maxActive,
      (_) => trace.begin(ContactOperation.incomingRequest)!,
    );
    expect(trace.begin(ContactOperation.incomingRequest), isNull);
    for (final scope in scopes) {
      scope.finish();
    }
    for (
      var i = scopes.length;
      i < IsolatedContactTimings.maxPerDirection;
      i++
    ) {
      trace.begin(ContactOperation.incomingUpdate)!.finish();
    }
    expect(trace.begin(ContactOperation.incomingUpdate), isNull);
    final pending = trace.begin(ContactOperation.profileDelivery)!;
    expect(trace.toJson()['dropped'], 2);
    expect(jsonEncode(trace.toJson()).length, lessThan(64000));
    trace.close();
    final before = reads;
    pending.enter(ContactStage.other);
    pending.finish();
    expect(trace.begin(ContactOperation.incomingRequest), isNull);
    expect(reads, before);
    expect(trace.toJson()['handlers'], isEmpty);
    expect(trace.toJson()['deliveryAttempts'], isEmpty);
  });
}
