import 'package:conest/src/ui/bulk_selection_monitor.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Source extends ChangeNotifier {
  void emit() => notifyListeners();
}

void main() {
  testWidgets(
    'coalesces updates, classifies bounded batches and stops on dispose',
    (tester) async {
      final source = _Source();
      final values = List.filled(130, BulkSelectionState.waiting);
      var reads = 0;
      final monitor = BulkSelectionMonitor<int>(
        source: source,
        keys: List.generate(values.length, (index) => index),
        classify: (index) {
          reads++;
          return values[index];
        },
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(monitor.counts, (ready: 0, waiting: 130, unavailable: 0, paused: 0));
      values[0] = BulkSelectionState.ready;
      values[1] = BulkSelectionState.unavailable;
      values[2] = BulkSelectionState.paused;
      source.emit();
      source.emit();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(monitor.counts, (ready: 1, waiting: 127, unavailable: 1, paused: 1));
      expect(reads, 260);
      monitor.dispose();
      source.emit();
      await tester.pump(const Duration(seconds: 1));
      expect(reads, 260);
      source.dispose();
    },
  );
  testWidgets('stopping during a batch prevents further work', (tester) async {
    final source = _Source();
    var reads = 0;
    final monitor = BulkSelectionMonitor<int>(
      source: source,
      keys: List.generate(200, (i) => i),
      batchSize: 1,
      classify: (_) {
        reads++;
        return BulkSelectionState.waiting;
      },
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(reads, 1);
    monitor.dispose();
    await tester.pump();
    expect(reads, 1);
    source.dispose();
  });
}
