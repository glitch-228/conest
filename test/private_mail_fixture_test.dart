import 'dart:typed_data';

import 'package:conest/src/email/mail_socket.dart';
import 'package:conest/src/email_carrier.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_mail_server.dart';

void main() {
  test(
    'preprovisioned synthetic mail stays on the exact injected route',
    () async {
      final server = await FakeMailServer.start(preprovisionedOnly: true);
      final channels = <EmailCarrierChannel>[];
      addTearDown(() async {
        for (final channel in channels) {
          await channel.stop();
        }
        await server.close();
      });
      server.passwords.addAll({
        'alice@fixture.invalid': 'a',
        'bob@fixture.invalid': 'b',
      });

      final requests = <(String, int, bool)>[];
      Future<MailSocket> connect(String host, int port, {required bool tls}) {
        requests.add((host, port, tls));
        if (host != 'mail.fixture.invalid' ||
            !tls ||
            (port != 993 && port != 465)) {
          throw StateError('route rejected');
        }
        return server.connect(host, port, tls: tls);
      }

      EmailCarrierConfig account(
        String name,
        String password, {
        String host = 'mail.fixture.invalid',
        bool chatmail = false,
      }) => EmailCarrierConfig(
        mail: '$name@fixture.invalid',
        password: password,
        imapHost: host,
        imapPort: 993,
        smtpHost: host,
        smtpPort: 465,
        mailboxKey: Uint8List(32),
        chatmail: chatmail,
        serverPicked: false,
      );

      await expectLater(
        EmailCarrierChannel.checkLogin(
          account('unknown', 'x'),
          connector: connect,
        ),
        throwsA(anything),
      );
      expect(server.passwords, hasLength(2));
      await expectLater(
        EmailCarrierChannel.checkLogin(
          account('alice', 'a', host: 'public.invalid', chatmail: true),
          connector: connect,
        ),
        throwsStateError,
      );
      expect(
        () => connect('mail.fixture.invalid', 443, tls: true),
        throwsStateError,
      );
      expect(
        () => connect('mail.fixture.invalid', 993, tls: false),
        throwsStateError,
      );

      final received = <Uint8List>[];
      EmailCarrierChannel channel(
        EmailCarrierConfig config,
        void Function(String, Uint8List) onFrame,
      ) {
        final result = EmailCarrierChannel(
          config: config,
          connector: connect,
          onFrame: onFrame,
          pollInterval: const Duration(milliseconds: 100),
        );
        channels.add(result);
        result.start();
        return result;
      }

      final alice = channel(account('alice', 'a'), (_, _) {});
      final bob = channel(
        account('bob', 'b'),
        (_, frame) => received.add(frame),
      );
      Future<void> waitFor(bool Function() condition) async {
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!condition()) {
          if (DateTime.now().isAfter(deadline)) fail('fixture timed out');
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      await waitFor(() => bob.state == EmailCarrierState.connected);
      final unknown = channel(account('unknown', 'x'), (_, _) {});
      await expectLater(
        alice.sendFrame(unknown.localAddress!, Uint8List.fromList([1])),
        throwsA(anything),
      );
      await alice.sendFrame(bob.localAddress!, Uint8List.fromList([1, 2, 3]));
      await waitFor(() => received.isNotEmpty);
      expect(received.single, [1, 2, 3]);
      expect(server.passwords, hasLength(2));
      expect(requests.where((r) => r.$1 == 'public.invalid'), hasLength(1));
      expect(requests.where((r) => r.$2 == 443), hasLength(1));
    },
  );
}
