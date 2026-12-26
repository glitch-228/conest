import 'dart:async';

import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import '../transfer/own_device_sync_policy.dart';
import 'route_visibility.dart';

class OwnSyncStatusButton extends StatefulWidget {
  const OwnSyncStatusButton(this.controller, {super.key});
  final MessengerController controller;

  @override
  State<OwnSyncStatusButton> createState() => _OwnSyncStatusButtonState();
}

class _OwnSyncStatusButtonState extends State<OwnSyncStatusButton> {
  Object _view = Object();
  VoidCallback? _retire;

  @override
  void didUpdateWidget(OwnSyncStatusButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) {
      _view = Object();
      _retire?.call();
    }
  }

  @override
  void dispose() {
    _retire?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final check = widget.controller.ownSyncCheck;
    return TextButton.icon(
      key: const ValueKey('check-sync-status'),
      icon: const Icon(Icons.sync_outlined),
      label: Text(l10nOf(context).devicesCheckSync),
      onPressed: () => _open(view, check),
    );
  }

  Future<void> _open(Object view, OwnSyncCheck check) async {
    bool current() => mounted && identical(view, _view) && check.current;
    if (_retire != null || !current() || !_visible(context)) return;
    final initial = check.sample();
    if (initial == null || !current() || !_visible(context)) return;
    final status = ValueNotifier<OwnSyncStatus?>(initial);
    var retired = false;
    var closed = false;
    void retire() {
      if (retired) return;
      retired = true;
      // didUpdateWidget/dispose can run while the overlay is being built.
      scheduleMicrotask(() {
        if (!closed) status.value = null;
      });
    }

    void changed() {
      if (!current()) retire();
    }

    _retire = retire;
    check.changes.addListener(changed);
    final route = DialogRoute<void>(
      context: context,
      builder: (dialog) => ValueListenableBuilder<OwnSyncStatus?>(
        valueListenable: status,
        builder: (_, value, _) => _snapshot(
          dialog,
          !retired && current() ? value : null,
          refresh: () {
            if (retired || closed || !current() || !_visible(dialog)) return;
            final next = check.sample();
            if (next != null &&
                !retired &&
                !closed &&
                current() &&
                _visible(dialog)) {
              status.value = next;
            }
          },
        ),
      ),
    );
    try {
      await Navigator.of(context, rootNavigator: true).push(route);
      await route.completed;
    } finally {
      closed = true;
      _retire = null;
      check.changes.removeListener(changed);
      status.dispose();
    }
  }
}

bool _visible(BuildContext context) =>
    context.mounted &&
    WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
    allContainingRoutesCurrent(context);

/// A point-in-time view. Checking it never requests a sync or wakes a route.
Future<void> showOwnSyncStatus(BuildContext context, OwnSyncStatus status) =>
    showDialog<void>(
      context: context,
      builder: (dialog) => _snapshot(dialog, status),
    );

Widget _snapshot(
  BuildContext context,
  OwnSyncStatus? status, {
  VoidCallback? refresh,
}) {
  final strings = l10nOf(context);
  final close = TextButton(
    onPressed: () {
      if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    },
    child: Text(strings.actionClose),
  );
  if (status == null) {
    return AlertDialog(
      scrollable: true,
      content: Text(strings.devicesSyncRetired),
      actions: [close],
    );
  }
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
    SyncLimit.fastUnconfirmed when !metered => strings.devicesSyncConfirmAgain,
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
        for (var i = 0; i < status.peers.length; i++) ...[
          const SizedBox(height: 12),
          Text(
            status.peers[i].name,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            strings.devicesSyncCounts(
              status.peers[i].queued,
              status.historyFor(i).active,
            ),
          ),
          if (status.peers[i].deferred > 0)
            Text(strings.devicesSyncDeferred(status.peers[i].deferred)),
          if (status.historyFor(i).partial)
            Text(strings.devicesSyncPartial)
          else if (status.historyFor(i).waiting > 0)
            Text(strings.devicesSyncWaiting(status.historyFor(i).waiting)),
        ],
        const SizedBox(height: 12),
        Text(
          strings.devicesSyncQueueHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
    actions: [
      if (refresh != null)
        TextButton(
          key: const ValueKey('refresh-sync-status'),
          onPressed: refresh,
          child: Text(strings.devicesSyncRefresh),
        ),
      close,
    ],
  );
}
