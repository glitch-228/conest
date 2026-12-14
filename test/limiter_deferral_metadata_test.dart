import 'dart:async';
import 'dart:typed_data';

import 'package:conest/src/limits/network_limiter.dart';
import 'package:conest/src/transport.dart';
import 'package:conest/src/transport_models.dart';
import 'package:flutter_test/flutter_test.dart';

class _ServerWait implements Exception, ServerSlowDown {
  @override
  Duration get slowDownFor => const Duration(seconds: 7);
}

class _RefusingAdapter implements TransportAdapter {
  _RefusingAdapter(this.kind, this.error);
  @override
  final TransportKind kind;
  final Object error;
  @override
  TransportCapabilities get capabilities => const TransportCapabilities(
    requiresPeerOnline: false,
    supportsStoreForward: true,
    duplex: true,
    requiresUserAction: false,
    supportsAttachmentStreaming: false,
    reportsPath: true,
  );
  @override
  Stream<TransportInboundEnvelope> get inboundEnvelopes => const Stream.empty();
  @override
  Stream<RouteCandidate> get pathChanges => const Stream.empty();
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> cancel(String operationId) async {}
  @override
  Future<List<RouteCandidate>> discoverRoutes(TransportPeer peer) async => [
    RouteCandidate(
      transport: kind,
      path: TransportPathKind.storeForward,
      routeId: kind.name,
      label: kind.label,
      trust: TransportTrustState.pinnedTransport,
    ),
  ];
  @override
  Future<DeliveryReceipt> sendEnvelope({
    required TransportPeer peer,
    required RouteCandidate route,
    required TransportEnvelope envelope,
  }) async => throw error;
  @override
  Future<DeliveryReceipt> sendAttachmentRange({
    required TransportPeer peer,
    required RouteCandidate route,
    required AttachmentRange range,
  }) => throw UnimplementedError();
}

void main() {
  const local = LimiterRefused(
    LimiterRefusal.wouldWait,
    retryIn: Duration(seconds: 3),
  );
  final scenarios = <String, (List<Object>, bool?)>{
    'all local refusals prove zero sends': ([local, local], false),
    'server slow-down may have sent': ([_ServerWait()], true),
    'local plus server slow-down may have sent': ([local, _ServerWait()], true),
    'local plus unknown failure has no zero-send proof': (
      [local, StateError('failed')],
      null,
    ),
    'local plus timeout has no zero-send proof': (
      [local, TimeoutException('expired')],
      null,
    ),
  };
  for (final entry in scenarios.entries) {
    test(entry.key, () async {
      final (errors, attempted) = entry.value;
      final registry = TransportRegistry([
        for (var i = 0; i < errors.length; i++)
          _RefusingAdapter(
            i == 0 ? TransportKind.nostr : TransportKind.tor,
            errors[i],
          ),
      ]);
      await expectLater(
        registry.deliverEnvelope(
          peer: const TransportPeer(
            deviceId: 'peer',
            transportIdentity: 'identity',
          ),
          envelope: TransportEnvelope(
            id: 'message',
            recipientDeviceId: 'peer',
            bytes: Uint8List.fromList([1]),
            createdAt: DateTime.utc(2026, 12, 14),
          ),
          policies: const {
            TransportKind.nostr: TransportPolicy.automatic,
            TransportKind.tor: TransportPolicy.automatic,
          },
        ),
        attempted == null
            ? throwsStateError
            : throwsA(
                isA<LimiterRefused>().having(
                  (error) => error.sendAttempted,
                  'sendAttempted',
                  attempted,
                ),
              ),
      );
    });
  }
}
