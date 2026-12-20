import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../messenger_controller.dart';
import 'route_visibility.dart';

class LinkedHistoryControls extends StatefulWidget {
  const LinkedHistoryControls(this.controller, {super.key});
  final MessengerController controller;

  @override
  State<LinkedHistoryControls> createState() => _LinkedHistoryControlsState();
}

class _LinkedHistoryControlsState extends State<LinkedHistoryControls> {
  Object? _turn;

  @override
  void didUpdateWidget(LinkedHistoryControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.controller, oldWidget.controller)) _turn = null;
  }

  bool get _visible =>
      mounted &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      allContainingRoutesCurrent(context);

  void _close<T>(BuildContext dialog, [T? choice]) {
    if (dialog.mounted && ModalRoute.isCurrentOf(dialog) == true) {
      Navigator.pop<T>(dialog, choice);
    }
  }

  Future<void> _edit(
    MessengerController controller,
    LinkedHistoryEditor editor,
  ) async {
    if (_turn != null ||
        !_visible ||
        !identical(widget.controller, controller) ||
        !editor.current) {
      return;
    }
    final turn = Object();
    setState(() => _turn = turn);
    bool active() => identical(turn, _turn) && _visible && editor.current;
    final l = l10nOf(context);
    var days = editor.days;
    var saved = editor.savedAll;
    try {
      final source = editor.savedSource;
      final save = await showDialog<({int days, bool all, bool request})>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (_, update) => AlertDialog(
            scrollable: true,
            title: Text(l.linkedHistory),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.linkedHistoryScope),
                const SizedBox(height: 12),
                SegmentedButton<int>(
                  key: const ValueKey('linked-history-days'),
                  showSelectedIcon: false,
                  segments: [
                    for (final n in const [7, 30])
                      ButtonSegment(
                        value: n,
                        label: Text(l.uiValueDaysEE919A(n)),
                      ),
                  ],
                  selected: {days},
                  onSelectionChanged: (choice) =>
                      update(() => days = choice.single),
                ),
                SwitchListTile(
                  key: const ValueKey('linked-history-saved'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.linkedHistorySaved),
                  value: saved,
                  onChanged: (value) => update(() => saved = value),
                ),
                if (source != null)
                  TextButton(
                    key: const ValueKey('linked-history-request'),
                    onPressed: days == editor.days && saved == editor.savedAll
                        ? () => _close(dialog, (
                            days: days,
                            all: saved,
                            request: true,
                          ))
                        : null,
                    child: Text(l.savedHistoryRequest),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => _close(dialog),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                key: const ValueKey('linked-history-save'),
                onPressed: days == editor.days && saved == editor.savedAll
                    ? null
                    : () => _close(dialog, (
                        days: days,
                        all: saved,
                        request: false,
                      )),
                child: Text(l.actionSave),
              ),
            ],
          ),
        ),
      );
      if (save == null || !mounted || !active()) return;
      if (save.request) {
        final started = source?.start() == true;
        if (mounted && active()) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                started ? l.savedHistoryStarted : l.savedHistoryBusy,
              ),
            ),
          );
        }
        return;
      }
      final expands = editor.expands(save.days, save.all);
      if (expands) {
        final allowed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            scrollable: true,
            title: Text(l.linkedHistoryExpand),
            content: Text(
              [
                l.uiValueDaysEE919A(save.days),
                if (save.all) l.linkedHistorySaved,
              ].join('\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => _close(dialog),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                key: const ValueKey('linked-history-allow'),
                onPressed: () => _close(dialog, true),
                child: Text(l.uiAllow3AD0E3),
              ),
            ],
          ),
        );
        if (allowed != true || !active()) return;
      }
      try {
        await editor.save(save.days, save.all, confirmed: expands);
      } catch (_) {
        if (mounted && active()) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l.linkedHistoryFailed)));
        }
      }
    } finally {
      if (mounted && identical(turn, _turn)) setState(() => _turn = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final editor = controller.linkedHistoryEditor;
    if (editor == null) return const SizedBox.shrink();
    return TextButton.icon(
      key: const ValueKey('linked-history'),
      icon: const Icon(Icons.history),
      label: Text(l10nOf(context).linkedHistory),
      onPressed: _turn == null ? () => _edit(controller, editor) : null,
    );
  }
}
