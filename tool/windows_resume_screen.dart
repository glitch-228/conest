// Isolated CI target for the actual Windows runner. This does not initialize
// the production application, a profile, an account, or a network client.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:conest/src/desktop_tray.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final path = Platform.environment['CONEST_RESUME_SMOKE_ACK'];
  if (!Platform.isWindows || path == null || path.isEmpty) {
    throw StateError('This target is only for the isolated Windows smoke.');
  }
  runApp(_Smoke(path));
}

class _Smoke extends StatefulWidget {
  const _Smoke(this.path);
  final String path;

  @override
  State<_Smoke> createState() => _SmokeState();
}

class _SmokeState extends State<_Smoke> {
  late final DesktopTray _tray;
  final _focus = FocusNode();
  final _exerciseTray = Platform.environment['CONEST_RESUME_TRAY_SMOKE'] == '1';
  var _attached = false;
  // 0 is not requested, 1 means no icon, 2 means the shell accepted it.
  var _trayState = 0;
  var _requested = 0;
  var _frame = 0;
  var _key = 0;
  var _writing = false;
  var _pending = false;
  var _lastFrameValue = '';
  var _generation = -1;
  var _lastTicket = -1;
  var _ticketLifecycle = 'unknown';
  var _redraws = 0;
  var _stageWriting = false;
  var _stagePending = false;

  @override
  void initState() {
    super.initState();
    final messenger = _ObservedMessenger(
      ServicesBinding.instance.defaultBinaryMessenger,
      onGeneration: (value) {
        _generation = value;
        _publishStages();
      },
      onRedraw: (value) {
        _redraws++;
        _lastTicket = value;
        _ticketLifecycle = WidgetsBinding.instance.lifecycleState?.name ?? 'unknown';
        _publishStages();
      },
    );
    _tray = DesktopTray(window: MethodChannel(
      'dev.conest.conest/window', const StandardMethodCodec(), messenger,
    ));
    unawaited(_tray.attachWindow(scheduleFrame: () {
      _requested++;
      _publishStages();
      WidgetsBinding.instance.platformDispatcher.scheduleFrame();
    }).then((_) async {
      var state = 0;
      if (_exerciseTray) {
        final added = await _tray.start(
          (tooltip: 'Conest smoke', show: 'Show', quit: 'Quit'),
          onQuit: () {},
        );
        state = added ? 2 : 1;
      }
      if (mounted) setState(() { _attached = true; _trayState = state; });
    }));
    WidgetsBinding.instance.addPostFrameCallback(_frameDone);
  }

  void _frameDone(Duration _) {
    if (!mounted) return;
    _frame++;
    _lastFrameValue = '$_frame $_key ${_attached ? 1 : 0} $_requested'
        '${_exerciseTray ? ' $_trayState' : ''}\n';
    _publish();
    _publishStages();
    // Re-register without requesting a frame. Only real frames produce acks.
    WidgetsBinding.instance.addPostFrameCallback(_frameDone);
  }

  void _publishStages() {
    if (_stageWriting) {
      _stagePending = true;
      return;
    }
    _stageWriting = true;
    final lifecycle = WidgetsBinding.instance.lifecycleState?.name ?? 'unknown';
    final value = 'generation=$_generation redraws=$_redraws ticket=$_lastTicket '
        'ticketLifecycle=$_ticketLifecycle lifecycle=$lifecycle '
        'requests=$_requested frames=$_frame\n';
    unawaited(File('${widget.path}.stages').writeAsString(value, flush: true)
        .whenComplete(() {
      _stageWriting = false;
      if (_stagePending && mounted) {
        _stagePending = false;
        _publishStages();
      }
    }));
  }

  void _publish() {
    if (_writing) {
      _pending = true;
      return;
    }
    _writing = true;
    final value = _lastFrameValue;
    unawaited(File(widget.path).writeAsString(value, flush: true).whenComplete(() {
      _writing = false;
      if (_pending && mounted) {
        _pending = false;
        _publish();
      }
    }));
  }

  @override
  void dispose() {
    _tray.detachWindow();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: KeyboardListener(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.f9) {
          setState(() => _key++);
        }
      },
      child: ColoredBox(
        color: _key.isEven ? const Color(0xff174a79) : const Color(0xffac591c),
        child: Center(child: Text('Windows resume smoke $_key')),
      ),
    ),
  );
}

// Test-only observation of the exact shared DesktopTray channel. Messages and
// replies are passed through unchanged; this never sends a redraw itself.
class _ObservedMessenger extends BinaryMessenger {
  _ObservedMessenger(this._inner, {required this.onGeneration, required this.onRedraw});
  final BinaryMessenger _inner;
  final void Function(int) onGeneration;
  final void Function(int) onRedraw;
  static const _channel = 'dev.conest.conest/window';
  static const _codec = StandardMethodCodec();

  @override
  Future<ByteData?>? send(String channel, ByteData? message) {
    final result = _inner.send(channel, message);
    if (channel != _channel || message == null || result == null) return result;
    final call = _codec.decodeMethodCall(message);
    if (call.method != 'listenForRedraw' || call.arguments != true) return result;
    return result.then((reply) {
      if (reply != null) {
        try {
          final value = _codec.decodeEnvelope(reply);
          if (value is int) onGeneration(value);
        } catch (_) {}
      }
      return reply;
    });
  }

  @override
  void setMessageHandler(String channel, MessageHandler? handler) {
    if (channel != _channel || handler == null) {
      _inner.setMessageHandler(channel, handler);
      return;
    }
    _inner.setMessageHandler(channel, (message) {
      if (message != null) {
        final call = _codec.decodeMethodCall(message);
        if (call.method == 'redraw' && call.arguments is int) {
          onRedraw(call.arguments as int);
        }
      }
      return handler(message);
    });
  }

  @override
  Future<void> handlePlatformMessage(
    String channel, ByteData? data, ui.PlatformMessageResponseCallback? callback,
  ) {
    // The deprecated forwarding method is not used by this test target; it
    // completes the BinaryMessenger interface without changing delegation.
    // ignore: deprecated_member_use
    return _inner.handlePlatformMessage(channel, data, callback);
  }
}
