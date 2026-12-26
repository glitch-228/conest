import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'transport.dart';
import 'transport_models.dart';

const List<int> _irohAttachmentRangeMagic = <int>[0x43, 0x49, 0x32, 0x00];
const int _irohAttachmentRangeHeaderBytes = 4 + 1 + 2 + 8 + 4 + 32;
const int _maxIrohAttachmentRangeBytes = 5 * 1024 * 1024;
// Signed direct hints can become unusable immediately after a network
// handoff. Do not let one such hint consume the whole route deadline before
// endpoint discovery gets a chance to select a current direct or relay path.
const Duration _irohDirectHintAttemptTimeout = Duration(seconds: 12);

class IrohAttachmentRangeFrame {
  const IrohAttachmentRangeFrame({
    required this.attachmentId,
    required this.offset,
    required this.bytes,
    required this.sha256,
  });

  final String attachmentId;
  final int offset;
  final Uint8List bytes;
  final Uint8List sha256;
}

/// Returns `null` for an ordinary Conest JSON envelope and throws for a frame
/// that claims to be a binary attachment range but is malformed.
IrohAttachmentRangeFrame? decodeIrohAttachmentRangeFrame(Uint8List frame) {
  if (frame.length < 4 ||
      frame[0] != _irohAttachmentRangeMagic[0] ||
      frame[1] != _irohAttachmentRangeMagic[1] ||
      frame[2] != _irohAttachmentRangeMagic[2] ||
      frame[3] != _irohAttachmentRangeMagic[3]) {
    return null;
  }
  if (frame.length < _irohAttachmentRangeHeaderBytes ||
      frame.length > _maxIrohAttachmentRangeBytes) {
    throw const FormatException('Invalid Iroh attachment range length.');
  }
  final data = ByteData.sublistView(frame);
  if (data.getUint8(4) != 1) {
    throw const FormatException('Unsupported Iroh attachment range version.');
  }
  final idLength = data.getUint16(5, Endian.big);
  final offset = data.getUint64(7, Endian.big);
  final bytesLength = data.getUint32(15, Endian.big);
  final expectedLength =
      _irohAttachmentRangeHeaderBytes + idLength + bytesLength;
  if (idLength <= 0 ||
      idLength > 160 ||
      bytesLength <= 0 ||
      expectedLength != frame.length) {
    throw const FormatException('Invalid Iroh attachment range geometry.');
  }
  final idStart = _irohAttachmentRangeHeaderBytes;
  final attachmentId = utf8.decode(
    Uint8List.sublistView(frame, idStart, idStart + idLength),
  );
  if (attachmentId.isEmpty ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(attachmentId)) {
    throw const FormatException('Invalid Iroh attachment range identifier.');
  }
  return IrohAttachmentRangeFrame(
    attachmentId: attachmentId,
    offset: offset,
    // Keep the worker's digest independent of the full binary range.
    sha256: frame.sublist(19, 51),
    bytes: Uint8List.sublistView(frame, idStart + idLength),
  );
}

Uint8List _encodeIrohAttachmentRangeFrame(AttachmentRange range) {
  final id = utf8.encode(range.attachmentId);
  final hash = base64Decode(range.sha256Base64);
  final totalLength =
      _irohAttachmentRangeHeaderBytes + id.length + range.bytes.length;
  if (id.isEmpty ||
      id.length > 160 ||
      range.offset < 0 ||
      range.bytes.isEmpty ||
      hash.length != 32 ||
      totalLength > _maxIrohAttachmentRangeBytes) {
    throw const FormatException('Invalid Iroh attachment range.');
  }
  final frame = Uint8List(totalLength);
  frame.setRange(0, 4, _irohAttachmentRangeMagic);
  final data = ByteData.sublistView(frame);
  data.setUint8(4, 1);
  data.setUint16(5, id.length, Endian.big);
  data.setUint64(7, range.offset, Endian.big);
  data.setUint32(15, range.bytes.length, Endian.big);
  frame.setRange(19, 51, hash);
  frame.setRange(51, 51 + id.length, id);
  frame.setRange(51 + id.length, totalLength, range.bytes);
  return frame;
}

class IrohBridgeStatus {
  const IrohBridgeStatus({
    required this.endpointId,
    required this.directAddresses,
    required this.relayEnabled,
    this.relayUrl,
  });

  final String endpointId;
  final List<String> directAddresses;
  final String? relayUrl;
  final bool relayEnabled;
}

class IrohBridgeReceipt {
  const IrohBridgeReceipt({
    required this.endpointId,
    required this.relayed,
    required this.accepted,
  });

  final String endpointId;
  final bool relayed;
  final bool accepted;
}

class IrohBridgeInbound {
  const IrohBridgeInbound({
    required this.senderEndpointId,
    required this.bytes,
    required this.relayed,
  });

  final String senderEndpointId;
  final Uint8List bytes;
  final bool relayed;
}

class IrohBridgeDatagram {
  const IrohBridgeDatagram({
    required this.senderEndpointId,
    required this.bytes,
    required this.relayed,
  });

  final String senderEndpointId;
  final Uint8List bytes;
  final bool relayed;
}

class IrohMediaDatagram {
  const IrohMediaDatagram({
    required this.senderEndpointId,
    required this.bytes,
    required this.path,
    required this.receivedAt,
  });

  final String senderEndpointId;
  final Uint8List bytes;
  final TransportPathKind path;
  final DateTime receivedAt;
}

/// Narrow seam around generated flutter_rust_bridge bindings. Keeping this
/// interface hand-written makes routing and identity tests deterministic and
/// isolates generated-code churn from the rest of the application.
abstract interface class NativeIrohBridge {
  Future<IrohBridgeStatus> start({
    required Uint8List secretKeySeed,
    required bool relayEnabled,
    required List<String> relayUrls,
  });
  Future<IrohBridgeReceipt> sendEnvelope({
    required String remoteEndpointId,
    required Uint8List bytes,
    required bool allowRelay,
    List<String> directAddresses = const <String>[],
  });
  Stream<IrohBridgeInbound> get inbound;
  Future<void> close();
}

/// Optional media extension. Existing bridges remain valid for messaging and
/// attachments; native builds that expose Iroh datagrams can opt in without
/// changing the reliable envelope contract.
/// A bridge that can tell Iroh the network changed. Older native builds
/// lack it; the adapter then only forgets its own dial failures.
abstract interface class NativeIrohNetworkAware {
  Future<void> networkChanged();
}

/// A bridge whose polling of the native endpoint can be kept quick (a call
/// is on: media may arrive any moment) instead of slowing down when idle.
abstract interface class IrohPollHold {
  set holdActive(bool value);
}

abstract interface class NativeIrohDatagramBridge implements NativeIrohBridge {
  Future<IrohBridgeReceipt> sendDatagram({
    required String remoteEndpointId,
    required Uint8List bytes,
    required bool allowRelay,
  });
  Stream<IrohBridgeDatagram> get datagrams;
}

abstract interface class IrohCallMediaAdapter implements TransportAdapter {
  Stream<IrohMediaDatagram> get inboundCallDatagrams;
  Future<DeliveryReceipt> sendCallDatagram({
    required TransportPeer peer,
    required Uint8List bytes,
    bool Function()? stillWanted,
  });
}

class IrohTransportAdapter implements IrohCallMediaAdapter {
  IrohTransportAdapter({
    required NativeIrohBridge bridge,
    required Uint8List secretKeySeed,
    required bool relayEnabled,
    this.relayUrls = const [],
    this.expectedEndpointId,
  }) : _bridge = bridge,
       _secretKeySeed = Uint8List.fromList(secretKeySeed),
       _relayEnabled = relayEnabled;

  final NativeIrohBridge _bridge;

  /// Keeps the bridge polling quickly while a call is on.
  void holdFastPolling(bool hold) {
    if (_bridge case final IrohPollHold bridge) bridge.holdActive = hold;
  }

  final Uint8List _secretKeySeed;
  final bool _relayEnabled;
  final List<String> relayUrls;
  final String? expectedEndpointId;
  final StreamController<RouteCandidate> _pathChanges =
      StreamController<RouteCandidate>.broadcast();
  final StreamController<TransportInboundEnvelope> _inbound =
      StreamController<TransportInboundEnvelope>.broadcast();
  final StreamController<IrohMediaDatagram> _callDatagrams =
      StreamController<IrohMediaDatagram>.broadcast();
  StreamSubscription<IrohBridgeInbound>? _inboundSubscription;
  StreamSubscription<IrohBridgeDatagram>? _datagramSubscription;
  IrohBridgeStatus? _status;
  final Map<String, TransportPathKind> _lastPathByEndpoint = {};

  /// After a network change: Iroh re-probes its paths instead of reusing
  /// connections bound to the old interface.
  Future<void> networkChanged() async {
    if (_bridge case final NativeIrohNetworkAware aware) {
      await aware.networkChanged();
    }
  }

  IrohBridgeStatus? get status => _status;

  @override
  TransportKind get kind => TransportKind.iroh;

  @override
  TransportCapabilities get capabilities => const TransportCapabilities(
    requiresPeerOnline: true,
    supportsStoreForward: false,
    duplex: true,
    requiresUserAction: false,
    supportsAttachmentStreaming: true,
    reportsPath: true,
  );

  @override
  Stream<RouteCandidate> get pathChanges => _pathChanges.stream;

  @override
  Stream<TransportInboundEnvelope> get inboundEnvelopes => _inbound.stream;

  @override
  Stream<IrohMediaDatagram> get inboundCallDatagrams => _callDatagrams.stream;

  @override
  Future<void> start() async {
    if (_status != null) return;
    final status = await _bridge.start(
      secretKeySeed: _secretKeySeed,
      relayEnabled: _relayEnabled,
      relayUrls: relayUrls,
    );
    if (expectedEndpointId != null && status.endpointId != expectedEndpointId) {
      await _bridge.close();
      throw StateError(
        'Native Iroh endpoint identity does not match the pinned installation key.',
      );
    }
    _status = status;
    _inboundSubscription = _bridge.inbound.listen((event) {
      final path = event.relayed
          ? TransportPathKind.relayed
          : TransportPathKind.direct;
      _lastPathByEndpoint[event.senderEndpointId] = path;
      _inbound.add(
        TransportInboundEnvelope(
          transport: TransportKind.iroh,
          path: path,
          senderTransportIdentity: event.senderEndpointId,
          bytes: event.bytes,
          receivedAt: DateTime.now().toUtc(),
        ),
      );
    });
    if (_bridge case final NativeIrohDatagramBridge datagramBridge) {
      _datagramSubscription = datagramBridge.datagrams.listen((event) {
        _callDatagrams.add(
          IrohMediaDatagram(
            senderEndpointId: event.senderEndpointId,
            bytes: event.bytes,
            path: event.relayed
                ? TransportPathKind.relayed
                : TransportPathKind.direct,
            receivedAt: DateTime.now().toUtc(),
          ),
        );
      });
    }
  }

  @override
  Future<void> stop() async {
    await _inboundSubscription?.cancel();
    _inboundSubscription = null;
    await _datagramSubscription?.cancel();
    _datagramSubscription = null;
    if (_status != null) await _bridge.close();
    _status = null;
  }

  Future<void> _datagramTail = Future<void>.value();
  int _datagramsQueued = 0;
  static const int _maxQueuedDatagrams = 16;

  /// The native media worker takes one datagram at a time and refuses an
  /// overlapping one. A group call sends one frame to every member in the
  /// same instant, so without this queue every member after the first lost
  /// every frame. At most [_maxQueuedDatagrams] wait; the rest are dropped.
  Future<T> _serializeDatagram<T>(
    Future<T> Function() job,
    bool Function()? stillWanted,
  ) {
    if (_datagramsQueued >= _maxQueuedDatagrams) {
      return Future<T>.error(StateError('Iroh media sends backed up.'));
    }
    _datagramsQueued++;
    final queuedAt = Stopwatch()..start();
    final result = _datagramTail
        .then((_) {
          // A mute or hangup can overtake a packet waiting its turn.
          if (stillWanted?.call() == false) {
            throw const TransportSendCancelled('Call frame retired.');
          }
          // Late audio is worse than lost audio.
          if (queuedAt.elapsed > maxDatagramQueueWait) {
            throw StateError('expired frame');
          }
          return job();
        })
        .whenComplete(() {
          _datagramsQueued--;
        });
    _datagramTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// How long a call datagram may wait for the media worker before it is
  /// dropped unsent.
  static const Duration maxDatagramQueueWait = Duration(milliseconds: 50);

  @override
  Future<DeliveryReceipt> sendCallDatagram({
    required TransportPeer peer,
    required Uint8List bytes,
    bool Function()? stillWanted,
  }) => _serializeDatagram(
    () => _sendCallDatagramNow(peer, bytes),
    stillWanted,
  );

  Future<DeliveryReceipt> _sendCallDatagramNow(
    TransportPeer peer,
    Uint8List bytes,
  ) async {
    final endpoint = peer.transportIdentity;
    final bridge = _bridge;
    if (_status == null ||
        endpoint == null ||
        endpoint.isEmpty ||
        !peer.identityPinned) {
      throw StateError('Iroh call requires the pinned endpoint identity.');
    }
    if (bridge is! NativeIrohDatagramBridge) {
      throw StateError('Native Iroh datagrams are unavailable.');
    }
    final receipt = await bridge.sendDatagram(
      remoteEndpointId: endpoint,
      bytes: bytes,
      allowRelay: peer.allowRelay,
    );
    if (receipt.endpointId != endpoint) {
      throw StateError('Iroh endpoint identity changed during call media.');
    }
    final path = receipt.relayed
        ? TransportPathKind.relayed
        : TransportPathKind.direct;
    if (path == TransportPathKind.relayed && (!peer.allowRelay || !_relayEnabled)) {
      throw StateError('Iroh call relay fallback is disabled.');
    }
    final candidate = RouteCandidate(
      transport: TransportKind.iroh,
      path: path,
      routeId: 'iroh:$endpoint',
      label: path == TransportPathKind.relayed ? 'Iroh relay' : 'Direct online',
      trust: TransportTrustState.pinnedTransport,
      detail: endpoint,
    );
    _lastPathByEndpoint[endpoint] = path;
    _pathChanges.add(candidate);
    return DeliveryReceipt(
      state: receipt.accepted
          ? DeliveryReceiptState.deliveredToPeer
          : DeliveryReceiptState.failed,
      route: candidate,
      at: DateTime.now().toUtc(),
      detail: 'Unreliable Iroh media datagram queued.',
    );
  }

  @override
  Future<List<RouteCandidate>> discoverRoutes(TransportPeer peer) async {
    if (_status == null ||
        !peer.identityPinned ||
        peer.transportIdentity?.isNotEmpty != true) {
      return const [];
    }
    final endpoint = peer.transportIdentity!;
    // A previous relay receipt is a hint, not proof that a direct route is
    // unavailable now. Let native policy enforce direct-only sends so a peer
    // can recover after LAN/NAT changes or after relay use is switched off.
    final lastPath = !_relayEnabled || !peer.allowRelay
        ? TransportPathKind.direct
        : _lastPathByEndpoint[endpoint] ?? TransportPathKind.direct;
    return [
      RouteCandidate(
        transport: TransportKind.iroh,
        path: lastPath,
        routeId: 'iroh:$endpoint',
        label: lastPath == TransportPathKind.relayed
            ? 'Iroh relay'
            : 'Direct online',
        trust: TransportTrustState.pinnedTransport,
        detail: endpoint,
      ),
    ];
  }

  @override
  Future<DeliveryReceipt> sendEnvelope({
    required TransportPeer peer,
    required RouteCandidate route,
    required TransportEnvelope envelope,
    bool Function()? mayRetry,
  }) async {
    final endpoint = peer.transportIdentity;
    if (!peer.identityPinned || endpoint == null || endpoint.isEmpty) {
      throw StateError('Iroh transport identity is not pinned.');
    }
    IrohBridgeReceipt result;
    // No wait for a turn here: sealed (if it is not yet) right before the
    // send.
    final wire = await envelope.sealedBytes();
    envelope.beforeHandoff?.call();
    try {
      final hintedAttempt = _bridge.sendEnvelope(
        remoteEndpointId: endpoint,
        bytes: wire,
        allowRelay: peer.allowRelay,
        directAddresses: peer.directAddresses,
      );
      result = await (peer.directAddresses.isEmpty
          ? hintedAttempt
          : hintedAttempt.timeout(_irohDirectHintAttemptTimeout));
    } catch (error) {
      if (mayRetry != null && !mayRetry()) rethrow;
      envelope.beforeHandoff?.call();
      // A network handoff can leave signed direct hints stale, and endpoint
      // discovery itself can briefly race a relay/NAT update. Retry once
      // without hints so built-in discovery/relay fallback can select the
      // current path even when the first attempt had no hints. Envelope IDs
      // and attachment offsets are idempotent, so a late first attempt cannot
      // duplicate user-visible data.
      try {
        result = await _bridge.sendEnvelope(
          remoteEndpointId: endpoint,
          bytes: wire,
          allowRelay: peer.allowRelay,
          directAddresses: const <String>[],
        );
      } catch (_) {
        Error.throwWithStackTrace(error, StackTrace.current);
      }
    }
    if (result.endpointId != endpoint) {
      throw StateError('Iroh peer identity changed during delivery.');
    }
    final path = result.relayed
        ? TransportPathKind.relayed
        : TransportPathKind.direct;
    if (path == TransportPathKind.relayed &&
        (!_relayEnabled || !peer.allowRelay)) {
      throw StateError('Iroh relay use is disabled for this contact.');
    }
    _lastPathByEndpoint[endpoint] = path;
    final actualRoute = RouteCandidate(
      transport: TransportKind.iroh,
      path: path,
      routeId: 'iroh:$endpoint',
      label: path == TransportPathKind.relayed ? 'Iroh relay' : 'Direct online',
      trust: TransportTrustState.pinnedTransport,
      detail: endpoint,
    );
    _pathChanges.add(actualRoute);
    return DeliveryReceipt(
      state: result.accepted
          ? DeliveryReceiptState.deliveredToPeer
          : DeliveryReceiptState.failed,
      route: actualRoute,
      at: DateTime.now().toUtc(),
      detail: result.accepted ? 'Peer acknowledged Iroh stream.' : 'Rejected.',
    );
  }

  @override
  Future<DeliveryReceipt> sendAttachmentRange({
    required TransportPeer peer,
    required RouteCandidate route,
    required AttachmentRange range,
  }) {
    final operation = TransportEnvelope(
      id: '${range.attachmentId}:${range.offset}',
      beforeHandoff: range.beforeHandoff,
      recipientDeviceId: peer.deviceId,
      bytes: _encodeIrohAttachmentRangeFrame(range),
      createdAt: DateTime.now().toUtc(),
    );
    return sendEnvelope(
      peer: peer,
      route: route,
      envelope: operation,
      mayRetry: range.mayRetry,
    );
  }

  @override
  Future<void> cancel(String operationId) async {
    // QUIC stream cancellation is scoped to an in-flight generated bridge
    // call. The controller stops issuing ranges; already-acknowledged ranges
    // remain valid and resume safely on another transport.
  }
}
