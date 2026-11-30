import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'borrowed_relay_stub.dart';
import 'borrowed_tls_site.dart';

/// The benchmark peer lives off the client isolate. Its TLS, record parsing
/// and echo crypto still run, but cannot contribute to the client's loop stall.
class StealthEchoPeer {
  StealthEchoPeer._(
    this._isolate,
    this._events,
    this._errors,
    this._stopped,
    this._commands,
    this.port,
    this.identityPublic,
  );

  final Isolate _isolate;
  final ReceivePort _events;
  final ReceivePort _errors;
  final Completer<void> _stopped;
  final SendPort _commands;
  final int port;
  final List<int>? identityPublic;

  static Future<StealthEchoPeer> start(String layer) async {
    final events = ReceivePort();
    final errors = ReceivePort();
    final ready = Completer<List<Object?>>();
    final stopped = Completer<void>();
    final zone = Zone.current;
    events.listen((dynamic message) {
      final values = message as List<Object?>;
      if (values.first == 'ready') {
        ready.complete(values);
      } else if (values.first == 'closed') {
        stopped.complete();
      }
    });
    errors.listen((dynamic message) {
      final values = message as List<dynamic>;
      final error = StateError('echo peer: ${values[0]}');
      final stack = StackTrace.fromString(values[1] as String);
      if (!ready.isCompleted) {
        ready.completeError(error, stack);
      } else {
        zone.handleUncaughtError(error, stack);
      }
    });
    final isolate = await Isolate.spawn(_runEchoPeer, (
      events.sendPort,
      layer,
    ), onError: errors.sendPort);
    try {
      final message = await ready.future.timeout(const Duration(seconds: 10));
      return StealthEchoPeer._(
        isolate,
        events,
        errors,
        stopped,
        message[1] as SendPort,
        message[2] as int,
        (message[3] as List<dynamic>?)?.cast<int>(),
      );
    } on Object {
      isolate.kill(priority: Isolate.immediate);
      events.close();
      errors.close();
      rethrow;
    }
  }

  Future<void> close() async {
    _commands.send('close');
    try {
      await _stopped.future.timeout(const Duration(seconds: 5));
    } finally {
      _isolate.kill(priority: Isolate.immediate);
      _events.close();
      _errors.close();
    }
  }
}

Future<void> _runEchoPeer((SendPort, String) arguments) async {
  final (parent, layer) = arguments;
  final commands = ReceivePort();
  final Future<void> Function() close;
  final int port;
  List<int>? identity;
  SecurityContext context() => SecurityContext()
    ..useCertificateChain('test/fixtures/relay_v2/tls/cert.pem')
    ..usePrivateKey('test/fixtures/relay_v2/tls/key.pem');
  switch (layer) {
    case 'plain':
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((client) {
        client.setOption(SocketOption.tcpNoDelay, true);
        client.listen(client.add, onDone: client.destroy);
      });
      port = server.port;
      close = () async {
        await server.close();
      };
    case 'wss':
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context(),
      );
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen(socket.add, onDone: socket.close);
      });
      port = server.port;
      close = () async {
        await server.close(force: true);
      };
    case 'borrowed':
      final site = await SecureServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
        context(),
      );
      site.listen(
        (socket) => socket.listen((_) {}),
        onError: handleBorrowedSiteAcceptError,
      );
      final relay = await BorrowedRelayStub.start(
        siteHost: '127.0.0.1',
        sitePort: site.port,
        seed: List<int>.generate(32, (i) => i + 1),
      );
      port = relay.port;
      identity = relay.identityPublic;
      close = () async {
        await relay.close();
        await site.close();
      };
    default:
      throw ArgumentError.value(layer, 'layer');
  }
  parent.send(['ready', commands.sendPort, port, identity]);
  await commands.first;
  commands.close();
  await close();
  Isolate.exit(parent, ['closed']);
}
