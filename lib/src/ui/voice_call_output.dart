import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../feature_models.dart';
import '../voice_call_service.dart';

/// The output selector controls shared hardware. An old dialog must never
/// route the audio of a later call, even with the same contact.
class VoiceCallOutputButton extends StatefulWidget {
  const VoiceCallOutputButton({
    super.key,
    required this.call,
    required this.service,
    required this.currentService,
    required this.report,
  });

  final VoiceCallSession call;
  final VoiceCallService? service;
  final VoiceCallService? Function() currentService;
  final ValueChanged<String> report;

  @override
  State<VoiceCallOutputButton> createState() => _VoiceCallOutputButtonState();
}

class _VoiceCallOutputButtonState extends State<VoiceCallOutputButton> {
  Object? _turn;
  DialogRoute<String>? _dialog;

  bool _sameCall(VoiceCallSession call, VoiceCallSession? other) =>
      other != null &&
      other.callId == call.callId &&
      other.peerDeviceId == call.peerDeviceId &&
      other.startedAt == call.startedAt &&
      other.outgoing == call.outgoing;

  @override
  void didUpdateWidget(VoiceCallOutputButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.service, oldWidget.service) ||
        !_sameCall(widget.call, oldWidget.call)) {
      _retire();
    }
  }

  void _retire() {
    _turn = null;
    final dialog = _dialog;
    _dialog = null;
    if (dialog == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  @override
  void dispose() {
    _retire();
    super.dispose();
  }

  Future<void> _choose() async {
    final service = widget.service;
    if (service == null || _turn != null) return;
    final call = widget.call;
    final route = ModalRoute.of(context);
    final turn = Object();
    bool current() {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!mounted ||
          (lifecycle != null && lifecycle != AppLifecycleState.resumed) ||
          !identical(turn, _turn) ||
          route?.isCurrent != true ||
          !identical(service, widget.currentService()) ||
          service.recoveryMutePending) {
        return false;
      }
      final live = service.active;
      return _sameCall(call, live) &&
          (live!.state == VoiceCallState.connected ||
              live.state == VoiceCallState.reconnecting);
    }

    _turn = turn;
    try {
      if (!current()) return;
      final devices = await service.availableOutputDevices();
      if (!mounted || !current()) return;
      if (devices.isEmpty) {
        widget.report('No audio output devices were found.');
        return;
      }
      final dialog = DialogRoute<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10nOf(context).uiCallAudioOutput0C276F),
          content: SizedBox(
            width: 440,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final device in devices)
                  ListTile(
                    title: Text(device),
                    onTap: () => Navigator.of(context).pop(device),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10nOf(context).actionCancel),
            ),
          ],
        ),
      );
      _dialog = dialog;
      final selected = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(dialog);
      if (selected == null || !current()) return;
      await service.selectOutputDevice(selected);
      if (current()) widget.report('Call audio routed to $selected.');
    } catch (error) {
      if (current()) {
        widget.report('Could not change call audio output: $error');
      }
    } finally {
      if (identical(turn, _turn)) {
        _turn = null;
        _dialog = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: _choose,
    icon: const Icon(Icons.speaker_outlined),
    label: Text(l10nOf(context).uiAudioOutput2B89CC),
  );
}
