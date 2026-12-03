import 'package:flutter_test/flutter_test.dart';
import 'package:conest/src/debug_file_timings.dart';

void main() {
  test('disabled timing capture stores no events', () {
    final timings = DebugFileTimings();
    timings.recordCompletion('message', 10);
    timings.recordConfirmation('message', 'peer', 12);
    expect(timings.completionMs('message'), isNull);
    expect(timings.confirmationMs('message'), isEmpty);
  });

  test('completion keeps first observation and evicts oldest at the cap', () {
    final timings = DebugFileTimings()..begin();
    timings.recordCompletion('first', 10);
    timings.recordCompletion('first', 20);
    for (var index = 0; index < DebugFileTimings.maxMessages; index++) {
      timings.recordCompletion('message-$index', index);
    }
    expect(timings.completionMs('first'), isNull);
    expect(timings.completionMs('message-0'), isNotNull);
    expect(timings.completionMs('message-127'), 127);
  });

  test('recipient receipts keep first observation and are bounded', () {
    final timings = DebugFileTimings()..begin();
    timings.recordConfirmation('message', 'peer-0', 10);
    timings.recordConfirmation('message', 'peer-0', 20);
    for (
      var index = 1;
      index < DebugFileTimings.maxRecipientsPerMessage + 1;
      index++
    ) {
      timings.recordConfirmation('message', 'peer-$index', index);
    }
    expect(timings.confirmationMs('message'), hasLength(32));
    expect(timings.confirmationMs('message').first, 10);
  });

  test('new capture and clear reset observations and stop capture', () {
    final timings = DebugFileTimings()..begin();
    timings.recordCompletion('message', 10);
    timings.recordConfirmation('message', 'peer', 12);
    timings.begin();
    expect(timings.completionMs('message'), isNull);
    expect(timings.confirmationMs('message'), isEmpty);
    timings.recordCompletion('message', 30);
    expect(timings.completionMs('message'), 30);
    timings.clear();
    timings.recordCompletion('after-clear', 40);
    expect(timings.capturing, isFalse);
    expect(timings.completionMs('after-clear'), isNull);
  });
}
