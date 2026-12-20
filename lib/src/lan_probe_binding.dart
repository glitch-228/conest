part of 'lan_direct.dart';

/// Explicitly isolated smoke test. Never installed on an ordinary channel.
/// The operator separately checks physical topology and OS route selection.
final class LanProbeBinding {
  LanProbeBinding({
    required this.local,
    required this.remote,
    required this.interfaceCurrent,
  }) {
    if (local == remote ||
        local.type != InternetAddressType.IPv4 ||
        remote.type != InternetAddressType.IPv4 ||
        !isValidLanDirectHost(local.address) ||
        !isValidLanDirectHost(remote.address)) {
      throw ArgumentError('Expected two distinct private IPv4 addresses');
    }
  }

  final InternetAddress local;
  final InternetAddress remote;
  final Future<bool> Function() interfaceCurrent;
  int? _remotePort;
  bool _closed = false;
  bool _attempted = false;
  bool _connecting = false;
  int? _sentFrom;
  int? _receivedFrom;
  int? get sentFrom => _sentFrom;
  int? get receivedFrom => _receivedFrom;

  void setPeerPort(int port) {
    if (_closed || _remotePort != null || !isValidPeerEndpointPort(port)) {
      throw StateError('Invalid probe peer');
    }
    _remotePort = port;
  }

  Future<bool> _live() async =>
      !_closed && await interfaceCurrent() && !_closed;

  bool _accept(HttpRequest request, int? localPort) {
    final connection = request.connectionInfo;
    if (_closed ||
        _receivedFrom != null ||
        connection == null ||
        connection.remoteAddress != remote ||
        connection.localPort != localPort ||
        request.method != 'PUT' ||
        request.uri.path != '/v1/chunk' ||
        request.contentLength < 1 ||
        request.contentLength > 4096) {
      return false;
    }
    _receivedFrom = connection.remotePort;
    return true;
  }

  bool _reserve(String host, int port, String path) {
    if (_closed ||
        _attempted ||
        host != remote.address ||
        port != _remotePort ||
        path != '/v1/chunk') {
      return false;
    }
    _attempted = true;
    return true;
  }

  Future<ConnectionTask<Socket>> _connect(
    Uri uri,
    String? proxyHost,
    int? proxyPort,
  ) async {
    if (_connecting ||
        !_attempted ||
        proxyHost != null ||
        proxyPort != null ||
        uri.host != remote.address ||
        uri.port != _remotePort) {
      throw StateError('Unexpected probe connection');
    }
    _connecting = true;
    if (!await _live()) throw StateError('USB interface changed');
    final task = await Socket.startConnect(
      remote,
      uri.port,
      sourceAddress: local,
    );
    if (_closed) {
      task.cancel();
      throw StateError('Probe closed');
    }
    return ConnectionTask.fromSocket(
      task.socket.then((socket) {
        // Dart initializes a connecting socket’s address from the destination.
        // Bind the source above and verify it at the peer in _accept.
        if (_closed ||
            socket.remoteAddress != remote ||
            socket.remotePort != _remotePort) {
          socket.destroy();
          throw StateError('Probe endpoint mismatch');
        }
        _sentFrom = socket.port;
        return socket;
      }),
      task.cancel,
    );
  }
}
