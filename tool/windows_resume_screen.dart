// Isolated CI target for the actual Windows runner. This does not initialize
// the production application, a profile, an account, or a network client.
import 'dart:async';
import 'dart:io';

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
  final _tray = DesktopTray();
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

  @override
  void initState() {
    super.initState();
    unawaited(_tray.attachWindow(scheduleFrame: () {
      _requested++;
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
    // Re-register without requesting a frame. Only real frames produce acks.
    WidgetsBinding.instance.addPostFrameCallback(_frameDone);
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
