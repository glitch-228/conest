// Alternate entry point for the isolated debug artifact only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'src/lan_direct.dart';
import 'src/usb_probe_session.dart';
import 'src/usb_probe_output.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const head = String.fromEnvironment('CONEST_USB_HEAD');
  runApp(
    const ColoredBox(
      color: Color(0xff183c40),
      child: Center(
        child: Text('Conest USB probe $head', textDirection: TextDirection.ltr),
      ),
    ),
  );
  if (!const bool.fromEnvironment('CONEST_USB_PROBE')) return;
  if (!Platform.isAndroid && !Platform.isWindows) return;
  try {
    final base = Platform.isAndroid
        ? await const MethodChannel(
            'conest/usb-probe',
          ).invokeMethod<String>('root')
        : File(Platform.resolvedExecutable).parent.path;
    if (base == null) return;
    final root = Directory(p.join(base, 'usb-probe'));
    if (await FileSystemEntity.type(root.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final files = _Control(root);
    final config = UsbProbeConfig.parse(
      await files.read('request'),
      Platform.isAndroid ? ProbeSide.android : ProbeSide.windows,
    );
    // The operator owns a new private directory per run. Never resume stale work.
    await files.claim();
    try {
      final result = await _run(config, files);
      await files.publish('result', result);
    } catch (_) {
      await files.publish('result', {
        'run': config.run,
        'side': config.side.name,
        'ok': false,
      });
    }
  } catch (_) {
    // No control input, no probe. Do not log paths, identifiers or payloads.
  }
}

final class _Control {
  _Control(this.root);
  final Directory root;
  File _file(String name) => File(p.join(root.path, '$name.json'));

  Future<void> claim() async {
    for (final name in ['ready', 'peer', 'armed', 'result']) {
      if (await FileSystemEntity.type(_file(name).path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw StateError('Not a new probe');
      }
    }
    await _file('started').create(exclusive: true);
  }

  Future<Map<String, dynamic>> read(String name) async {
    final file = _file(name);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('No probe input');
    }
    final handle = await file.open();
    try {
      final bytes = await handle.read(1025);
      if (bytes.length > 1024 || bytes.length != await handle.length()) {
        throw const FormatException('Invalid control length');
      }
      return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    } finally {
      await handle.close();
    }
  }

  Future<void> publish(String name, Map<String, Object> fields) async {
    await publishProbeControl(root, name, utf8.encode(jsonEncode(fields)));
  }
}

Future<Map<String, Object>> _run(UsbProbeConfig config, _Control files) async {
  var active = true;
  Future<bool> current() async {
    if (!active) return false;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLinkLocal: true,
    );
    return active && config.matches(interfaces);
  }

  final scope = LanProbeBinding(
    local: config.local,
    remote: config.remote,
    interfaceCurrent: current,
  );
  final channel = HttpLanDirectChannel.isolatedProbe(scope);
  final session = await UsbProbeSession.create(config);
  final received = Completer<bool>();
  channel.onEnvelope = (envelope) async {
    if (!active || received.isCompleted) return;
    try {
      if (!await current()) throw StateError('Interface changed');
      await session.verify(envelope);
      final verified = await current();
      if (!received.isCompleted) received.complete(verified);
    } catch (_) {
      if (!received.isCompleted) received.complete(false);
    }
  };
  final control = Completer<bool>();
  final watcher = files.root
      .watch(events: FileSystemEvent.create | FileSystemEvent.move)
      .listen(
        (event) {
          if (control.isCompleted) return;
          final target = event is FileSystemMoveEvent
              ? event.destination
              : event.path;
          if (target != null && p.basename(target) == 'peer.json') {
            control.complete(true);
          }
        },
        onError: (Object error) {
          if (!control.isCompleted) control.complete(false);
        },
      );
  Future<Map<String, Object>> exchange() async {
    final port = await channel.start();
    if (port == null || !active) throw StateError('Listener unavailable');
    await files.publish('ready', session.descriptor(port));
    if (!await control.future || !active) throw StateError('Missing peer');
    final peerPort = session.acceptPeer(await files.read('peer'));
    scope.setPeerPort(peerPort);
    if (!await current()) throw StateError('Interface changed');
    if (config.side == ProbeSide.android) {
      await files.publish('armed', {
        'run': config.run,
        'side': config.side.name,
      });
      if (!await received.future) throw StateError('Missing request');
    }
    final envelope = await session.outgoing();
    if (!await current()) throw StateError('Interface changed');
    final accepted = await channel.putEnvelope(
      host: config.remote.address,
      port: peerPort,
      envelope: envelope,
    );
    if (!accepted ||
        !await received.future ||
        !await current() ||
        channel.acceptedEnvelopeCount != 1 ||
        scope.sentFrom == null ||
        scope.receivedFrom == null) {
      throw StateError('Incomplete probe');
    }
    return {
      'run': config.run,
      'side': config.side.name,
      'ok': true,
      'sentFrom': scope.sentFrom!,
      'receivedFrom': scope.receivedFrom!,
      'sent': 1,
      'verified': 1,
      'accepted': channel.acceptedEnvelopeCount,
      'interfaceCurrent': true,
    };
  }

  try {
    return await exchange().timeout(const Duration(seconds: 120));
  } finally {
    active = false;
    if (!control.isCompleted) control.complete(false);
    if (!received.isCompleted) received.complete(false);
    await channel.stop();
    await watcher.cancel();
  }
}
