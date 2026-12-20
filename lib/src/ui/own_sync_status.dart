import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import '../transfer/own_device_sync_policy.dart';

/// A point-in-time view. Checking it never requests a sync or wakes a route.
Future<void> showOwnSyncStatus(BuildContext context, OwnSyncStatus status) {
  return showDialog<void>(
    context: context,
    builder: (context) {
      final strings = l10nOf(context);
      final history = status.history;
      final metered = status.files.limit == SyncLimit.filesMetered;
      final speed = history.speed == SyncSpeed.fast
          ? strings.devicesSyncFast
          : strings.devicesSyncSteady;
      final restriction = switch (history.limit) {
        SyncLimit.paused => strings.devicesSyncPauseHint,
        SyncLimit.cold => strings.devicesSyncCold,
        SyncLimit.lowBattery => strings.devicesSyncLowBattery,
        SyncLimit.batterySaver => strings.devicesSyncSaver,
        SyncLimit.fastUnconfirmed when !metered =>
          strings.devicesSyncConfirmAgain,
        _ => null,
      };
      return AlertDialog(
        scrollable: true,
        title: Text(strings.devicesSyncSnapshot),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (history.allowed) Text(strings.devicesSyncHistorySpeed(speed)),
            if (restriction != null) Text(restriction),
            if (metered) Text(strings.devicesSyncMetered),
            for (final peer in status.peers) ...[
              const SizedBox(height: 12),
              Text(peer.name, style: Theme.of(context).textTheme.titleSmall),
              Text(strings.devicesSyncCounts(peer.queued, peer.asked)),
              if (peer.deferred > 0)
                Text(strings.devicesSyncDeferred(peer.deferred)),
            ],
            const SizedBox(height: 12),
            Text(
              strings.devicesSyncQueueHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(strings.actionClose),
          ),
        ],
      );
    },
  );
}
