import '../app_locales.dart';
import 'package:flutter/material.dart';

import '../messenger_controller.dart';
import '../network_errors.dart';
import '../nostr/relay.dart';
import '../nostr_carrier.dart';
import 'carrier_switch.dart';
import '../transport_models.dart';

/// The Nostr carrier in Settings: turn it on, choose the relays this device
/// reads from, and see whether each one is connected.
class NostrCarrierPanel extends StatefulWidget {
  const NostrCarrierPanel({super.key, required this.controller});

  final MessengerController controller;

  @override
  State<NostrCarrierPanel> createState() => _NostrCarrierPanelState();
}

class _NostrCarrierPanelState extends State<NostrCarrierPanel> {
  final _relays = TextEditingController();
  bool _busy = false;
  String? _error;
  Object _operation = Object();
  late Object _owner;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _owner = widget.controller.nostrSettingsOwner;
    _relays.text =
        (widget.controller.nostrCarrierConfig?.relays ?? defaultNostrRelays)
            .join('\n');
  }

  @override
  void didUpdateWidget(NostrCarrierPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_changed);
      _operation = Object();
      _owner = widget.controller.nostrSettingsOwner;
      _busy = false;
      _error = null;
      widget.controller.addListener(_changed);
      _relays.text = (widget.controller.nostrCarrierConfig?.relays ??
              defaultNostrRelays)
          .join('\n');
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _relays.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (!identical(_owner, widget.controller.nostrSettingsOwner)) {
      _owner = widget.controller.nostrSettingsOwner;
      _operation = Object();
      _busy = false;
      _error = null;
      _relays.text = (widget.controller.nostrCarrierConfig?.relays ??
              defaultNostrRelays)
          .join('\n');
    }
    setState(() {});
  }

  Future<void> _run(MessengerController controller, Object owner,
      Future<void> Function() action) async {
    if (!mounted || !identical(widget.controller, controller) ||
        !identical(controller.nostrSettingsOwner, owner)) {
      return;
    }
    final operation = _operation = Object();
    bool current() => mounted && identical(widget.controller, controller) &&
        identical(controller.nostrSettingsOwner, owner) &&
        identical(_operation, operation);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (current()) {
        setState(() => _error = describeActionError(error));
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  /// The untouched defaults let the app pick the relays that answer here;
  /// the box then shows the ones it chose.
  Future<void> _switchOn(MessengerController controller, Object owner) async {
    if (!mounted || !identical(widget.controller, controller) ||
        !identical(controller.nostrSettingsOwner, owner)) {
      return;
    }
    final originalText = _relays.text;
    final lines = _relayLines;
    final untouched =
        lines.length == defaultNostrRelays.length &&
        lines.every(defaultNostrRelays.contains);
    final applied = await controller.enableNostrCarrier(
      relays: untouched ? null : lines,
    );
    final chosen = controller.nostrCarrierConfig?.relays;
    if (applied && mounted && identical(widget.controller, controller) &&
        identical(controller.nostrSettingsOwner, owner) &&
        _relays.text == originalText && chosen != null) {
      _relays.text = chosen.join('\n');
    }
  }

  List<String> get _relayLines => _relays.text
      .split(RegExp(r'[\s,]+'))
      .where((line) => line.isNotEmpty)
      .toList();

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final owner = controller.nostrSettingsOwner;
    final config = controller.nostrCarrierConfig;
    final channel = controller.nostrChannel;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CarrierSwitch(
          switchKey: const ValueKey('nostr-carrier-switch'),
          controller: controller,
          kind: TransportKind.nostr,
          title: l10nOf(context).uiNostrRelaysBD8BAD,
          subtitle: l10nOf(context).uiCarryMessagesThroughPublicNostr729B94,
          configured: config != null,
          busy: _busy,
          run: (action) => _run(controller, owner, action),
          onSetUp: () => _switchOn(controller, owner),
          onRemove: controller.disableNostrCarrier,
        ),
        if (config != null) ...[
          for (final MapEntry(key: url, value: (state, error, reading))
              in (channel?.relayStates ?? const {}).entries)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.circle,
                size: 12,
                color: switch (state) {
                  // Connected but not (yet) served: signing in, or refused.
                  NostrRelayState.connected when !reading => Colors.amber,
                  NostrRelayState.connected => Colors.green,
                  NostrRelayState.connecting => Colors.amber,
                  NostrRelayState.disconnected => theme.colorScheme.error,
                },
              ),
              title: Text(url.toString()),
              subtitle: error == null ? null : Text(error, maxLines: 2),
            ),
        ],
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('nostr-relays-field'),
          controller: _relays,
          enabled: !_busy,
          minLines: 2,
          maxLines: maxNostrAddressRelays,
          decoration: InputDecoration(
            labelText: l10nOf(context).uiRelaysYouReadFromOne020C0A,
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            if (config != null)
              FilledButton.tonal(
                onPressed: _busy
                    ? null
                    : () => _run(controller, owner,
                        () =>
                            controller.enableNostrCarrier(relays: _relayLines),
                      ),
                child: Text(l10nOf(context).uiSaveRelays91CBA8),
              ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(
                      () => _relays.text = defaultNostrRelays.join('\n'),
                    ),
              child: Text(l10nOf(context).uiDefaultRelays5C909F),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }
}
