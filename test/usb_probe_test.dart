import 'dart:convert';
import 'dart:io';
import 'package:conest/src/lan_direct.dart';
import 'package:conest/src/models.dart';
import 'package:conest/src/usb_probe_session.dart';
import 'package:flutter_test/flutter_test.dart';

class _Device implements NetworkInterface {
  _Device(this.index, this.addresses);
  @override
  final int index;
  @override
  final List<InternetAddress> addresses;
  @override
  String get name => 'fixture';
}

void main() {
  const request = {
    'run': '0123456789abcdef0123456789abcdef',
    'local': '192.168.42.1',
    'remote': '192.168.42.2',
    'index': 3,
  };
  final phone = UsbProbeConfig.parse(request, ProbeSide.android);
  final pc = UsbProbeConfig.parse({
    ...request,
    'local': request['remote'],
    'remote': request['local'],
  }, ProbeSide.windows);
  test(
    'only the exact local USB interface and private endpoints are eligible',
    () {
      for (final value in [
        'hostname',
        '127.0.0.1',
        '8.8.8.8',
        '192.168.42.1',
        'fe80::a',
        '192.168.42.3 ',
      ]) {
        expect(
          () => UsbProbeConfig.parse({
            ...request,
            'remote': value,
          }, ProbeSide.android),
          throwsFormatException,
        );
      }
      expect(
        () => UsbProbeConfig.parse({
          ...request,
          'proxy': 'other',
        }, ProbeSide.android),
        throwsFormatException,
      );
      expect(
        phone.matches([
          _Device(3, [phone.local]),
        ]),
        isTrue,
      );
      expect(
        phone.matches([
          _Device(4, [phone.local]),
        ]),
        isFalse,
      );
      expect(
        phone.matches([
          _Device(3, [phone.local]),
          _Device(5, [phone.local]),
        ]),
        isFalse,
      );
      expect(
        phone.matches([
          _Device(3, [phone.local, phone.remote]),
        ]),
        isFalse,
      );
      expect(phone.matches([]), isFalse);
    },
  );

  test(
    'one authenticated text each way, no duplicate, wrong order or foreign descriptor',
    () async {
      final a = await UsbProbeSession.create(phone);
      final b = await UsbProbeSession.create(pc);
      final descriptor = b.descriptor(22222);
      expect(descriptor.keys, unorderedEquals(['run', 'side', 'key', 'port']));
      for (final invalid in [
        {'side': 'android'},
        {'run': 'other'},
        {'port': 80},
        {'key': 'wrong'},
        {'message': 'other'},
      ]) {
        expect(
          () => a.acceptPeer({...descriptor, ...invalid}),
          throwsFormatException,
        );
      }
      expect(a.acceptPeer(descriptor), 22222);
      expect(() => a.acceptPeer(descriptor), throwsFormatException);
      expect(a.outgoing, throwsStateError);
      expect(b.acceptPeer(a.descriptor(33333)), 33333);
      final first = await b.outgoing();
      expect(b.outgoing, throwsStateError);
      expect(first.kind, 'direct_message');
      expect(first.protocolVersion, 2);
      expect(jsonEncode(first.toJson()), isNot(contains('Conest USB smoke')));
      await a.verify(RelayEnvelope.fromJson(first.toJson()));
      await expectLater(a.verify(first), throwsFormatException);
      final reply = await a.outgoing();
      expect(a.outgoing, throwsStateError);
      await b.verify(RelayEnvelope.fromJson(reply.toJson()));
      await expectLater(b.verify(reply), throwsFormatException);
    },
  );

  test(
    'changed header or damaged ciphertext never authorizes a reply',
    () async {
      final a = await UsbProbeSession.create(phone);
      final b = await UsbProbeSession.create(pc);
      a.acceptPeer(b.descriptor(22222));
      b.acceptPeer(a.descriptor(33333));
      final first = await b.outgoing();
      await expectLater(
        a.verify(
          RelayEnvelope.fromJson({
            ...first.toJson(),
            'kind': 'attachment_chunk',
          }),
        ),
        throwsFormatException,
      );
      await expectLater(
        a.verify(
          RelayEnvelope.fromJson({
            ...first.toJson(),
            'ciphertextBase64': 'AA==',
          }),
        ),
        throwsA(anything),
      );
      expect(a.outgoing, throwsStateError);
    },
  );

  test(
    'retired interface, unexpected path or port fail before socket handoff',
    () async {
      final binding = LanProbeBinding(
        local: phone.local,
        remote: phone.remote,
        interfaceCurrent: () async => false,
      );
      final channel = HttpLanDirectChannel.isolatedProbe(binding);
      final a = await UsbProbeSession.create(phone);
      final b = await UsbProbeSession.create(pc);
      b.acceptPeer(a.descriptor(33333));
      final envelope = await b.outgoing();
      expect(await channel.start(), isNull);
      binding.setPeerPort(22222);
      expect(() => binding.setPeerPort(22222), throwsStateError);
      expect(
        await channel.probeReachable(host: phone.remote.address, port: 22222),
        isFalse,
      );
      expect(
        await channel.putEnvelope(
          host: phone.remote.address,
          port: 22223,
          envelope: envelope,
        ),
        isFalse,
      );
      expect(
        await channel.putEnvelope(
          host: phone.local.address,
          port: 22222,
          envelope: envelope,
        ),
        isFalse,
      );
      expect(binding.sentFrom, isNull);
      await channel.stop();
      expect(await channel.start(), isNull);
    },
  );
}
