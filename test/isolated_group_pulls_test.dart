import 'dart:async';
import 'dart:convert';

import 'package:conest/src/isolated_group_pulls.dart';
import 'package:flutter_test/flutter_test.dart';

class _Slot implements Timer {
  @override
  bool get isActive => true;
  @override
  int get tick => 0;
  @override
  void cancel() => throw StateError('Diagnostics cannot cancel a timer.');
}

void main() {
  test('group observations require the isolated build', () {
    expect(
      IsolatedGroupPulls.start(() => 0) != null,
      const bool.fromEnvironment('CONEST_ISOLATED_LAB'),
    );
  });
  if (!isolatedGroupPullsEnabled) return;

  test('coalescing keeps the cooldown and active pull disjoint', () {
    var now = 100;
    final trace = IsolatedGroupPulls.start(() => now)!;
    final timer = _Slot();
    trace.scheduled(timer, const Duration(microseconds: 50), cooldown: true);
    now = 110;
    trace.notice(timer);
    now = 155;
    trace.waitingForActive(timer);
    now = 160;
    trace.notice(timer);
    now = 170;
    final sample = trace.begin(timer)!;
    expect(trace.begin(timer), isNull);
    final before = trace.report();
    now = 185;
    sample.attachmentImported();
    now = 189;
    sample.attachmentImported();
    now = 190;
    sample.imported(4);
    now = 200;
    sample.projected();
    expect(jsonDecode(jsonEncode(trace.report())), {
      'droppedNotices': 0,
      'pulls': [
        {
          'notices': 2,
          'noticeToPullUs': 60,
          'lastNoticeToPullUs': 10,
          'cooldownUs': 40,
          'activePullUs': 15,
          'attachments': 2,
          'firstAttachmentUs': 15,
          'throughImportUs': 20,
          'imported': 4,
          'throughPageUs': 30,
        },
      ],
    });
    expect((before['pulls'] as List).single, isNot(contains('imported')));
  });

  test('a late notice excludes time already spent in the active pull', () {
    var now = 0;
    final trace = IsolatedGroupPulls.start(() => now)!;
    final timer = _Slot();
    trace.scheduled(timer, Duration.zero, cooldown: false);
    trace.waitingForActive(timer);
    now = 300;
    trace.notice(timer);
    now = 315;
    trace.begin(timer)!.failed();
    final canceled = _Slot();
    trace.scheduled(canceled, Duration.zero, cooldown: false);
    trace.notice(canceled);
    trace.cancel(canceled);
    expect(trace.begin(canceled), isNull);
    expect(trace.report()['pulls'], [
      {
        'notices': 1,
        'noticeToPullUs': 15,
        'lastNoticeToPullUs': 15,
        'cooldownUs': 0,
        'activePullUs': 15,
        'failed': 1,
      },
      {'notices': 1, 'canceled': 1},
    ]);
  });

  test('uncaptured slots, saturation and abandoned timers stay bounded', () {
    final trace = IsolatedGroupPulls.start(() => 0)!;
    trace.notice(_Slot());
    final slots = List.generate(
      IsolatedGroupPulls.maxPending + 1,
      (_) => _Slot(),
    );
    for (final slot in slots) {
      trace.scheduled(slot, Duration.zero, cooldown: false);
    }
    trace.notice(slots.last);
    expect(trace.begin(slots.last), isNull);
    expect(trace.report()['pulls'], isEmpty);
    for (final slot in slots) {
      trace.cancel(slot);
    }
    for (var i = 0; i <= IsolatedGroupPulls.maxRows; i++) {
      final slot = _Slot();
      trace.scheduled(slot, Duration.zero, cooldown: false);
      for (var j = 0; j < (i == 0 ? 256 : 1); j++) {
        trace.notice(slot);
      }
      trace.begin(slot);
    }
    final report = trace.report();
    expect(report['droppedNotices'], 4);
    final rows = report['pulls'] as List;
    expect(rows, hasLength(IsolatedGroupPulls.maxRows));
    expect(rows.first['notices'], 255);
  });
}
