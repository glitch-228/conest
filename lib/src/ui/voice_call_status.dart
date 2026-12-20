import 'dart:async';

import 'package:flutter/material.dart';

import '../app_locales.dart';
import '../feature_models.dart';

/// Only elapsed time changes each second. Keep the controls and avatar
/// outside that rebuild and stop ticking when the call is not visible.
class VoiceCallStatus extends StatefulWidget {
  const VoiceCallStatus({
    super.key,
    required this.call,
    this.style,
    this.now = DateTime.now,
  });

  final VoiceCallSession call;
  final TextStyle? style;
  final DateTime Function() now;

  @override
  State<VoiceCallStatus> createState() => _VoiceCallStatusState();
}

class _VoiceCallStatusState extends State<VoiceCallStatus>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _visible = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    final state = binding.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _syncClock();
  }

  @override
  void didUpdateWidget(VoiceCallStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncClock();
    if (_timer != null) setState(() {});
  }

  void _syncClock() {
    if (_foreground &&
        _visible &&
        widget.call.state == VoiceCallState.connected) {
      _timer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  String _elapsed() {
    final elapsed = widget.now().difference(widget.call.startedAt);
    final seconds = elapsed.inSeconds.clamp(0, 24 * 60 * 60);
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final remainder = (seconds % 60).toString().padLeft(2, '0');
    return '$minutes:$remainder';
  }

  @override
  Widget build(BuildContext context) {
    final strings = l10nOf(context);
    final call = widget.call;
    final label = switch (call.state) {
      VoiceCallState.idle => strings.uiPreparingCallE86D6C,
      VoiceCallState.ringing =>
        call.outgoing
            ? strings.uiCallingACD4A6
            : strings.uiIncomingVoiceCallF68FD3,
      VoiceCallState.connecting => strings.uiConnectingFD3E79,
      VoiceCallState.connected => strings.voiceConnected(_elapsed()),
      VoiceCallState.reconnecting => strings.uiReconnecting8A8B95,
      VoiceCallState.ended => strings.uiCallEnded9933A4,
    };
    return Text(label, style: widget.style, textAlign: TextAlign.center);
  }
}
