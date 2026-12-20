import 'package:conest/src/messenger_controller.dart';
import 'package:conest/src/transfer/own_device_sync_policy.dart';
import 'package:conest/src/ui/own_sync_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('scheduled history retries remain visible with no active asks', (
    tester,
  ) async {
    const allowed = SyncPermission(allowed: true);
    const status = OwnSyncStatus(allowed, allowed, [
      (name: 'Phone', queued: 0, asked: 0, deferred: 2),
      (name: 'Laptop', queued: 1, asked: 1, deferred: 0),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showOwnSyncStatus(context, status),
            child: const Text('Show'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Active history requests 0'), findsOneWidget);
    expect(find.textContaining('Active history requests 1'), findsOneWidget);
    expect(
      find.text('Chats with a history retry scheduled: 2'),
      findsOneWidget,
    );
    expect(find.textContaining('retry scheduled: 0'), findsNothing);
    expect(
      find.text('An empty queue does not confirm delivery.'),
      findsOneWidget,
    );
  });
}
