import 'dart:async';
import 'package:conest/src/email/smtp.dart';
import 'package:conest/src/email_carrier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fake_mail_server.dart';

void main() {
  test(
    'SMTP connection already in flight rechecks suspension immediately before AUTH',
    () async {
      final server = await FakeMailServer.start(requireEncryption: false);
      addTearDown(server.close);
      final entered = Completer<void>(), release = Completer<void>();
      var connects = 0;
      final channel = EmailCarrierChannel(
        config: EmailCarrierConfig.chatmail('chat.test'),
        connector: (host, port, {required bool tls}) async {
          if (port == 465 && ++connects == 1) {
            entered.complete();
            await release.future;
          }
          return server.connect(host, port, tls: tls);
        },
        sendSpacing: Duration.zero,
        onFrame: (_, _) {},
      );
      channel.start();
      addTearDown(channel.stop);
      final blocked = expectLater(
        channel.sendMail(['one@chat.test'], 'body'),
        throwsA(isA<SmtpException>()),
      );
      await entered.future;
      server.smtpRefusals['AUTH'] = 535;
      await expectLater(
        channel.sendMail(['two@chat.test'], 'body'),
        throwsA(isA<SmtpException>()),
      );
      expect(server.smtpAuthAttempts, 1);
      server.smtpRefusals.clear();
      release.complete();
      await blocked;
      expect(server.smtpAuthAttempts, 1);
    },
  );
  test(
    'SMTP auth suspension covers Delta and Conest carrier sends until explicit retry',
    () async {
      final server = await FakeMailServer.start(requireEncryption: false);
      addTearDown(server.close);
      final config = EmailCarrierConfig.chatmail('chat.test');
      final channel = EmailCarrierChannel(
        config: config,
        connector: server.connect,
        sendSpacing: Duration.zero,
        onFrame: (_, _) {},
      );
      addTearDown(channel.stop);
      channel.start();
      server.smtpRefusals['AUTH'] = 535;
      await expectLater(
        channel.sendMail(['peer@chat.test'], 'body'),
        throwsA(isA<SmtpException>()),
      );
      expect(server.smtpAuthAttempts, 1);
      expect(channel.config.smtpAuthSuspended, isTrue);
      await expectLater(
        channel.sendMail(['peer@chat.test'], 'body'),
        throwsA(isA<SmtpException>()),
      );
      final peer = EmailAddress(
        mail: 'peer@chat.test',
        mailboxKey: EmailCarrierConfig.newMailboxKey(),
      );
      await expectLater(
        channel.sendFrame(peer.encode(), EmailCarrierConfig.newMailboxKey()),
        throwsA(isA<SmtpException>()),
      );
      expect(server.smtpAuthAttempts, 1);
      server.smtpRefusals.clear();
      channel.resumeSmtpAuthentication();
      await channel.sendMail(['peer@chat.test'], 'body');
      expect(server.smtpAuthAttempts, 2);
    },
  );

  test(
    'SMTP error preserves recipient and DATA stage for correct splitting',
    () async {
      final server = await FakeMailServer.start(requireEncryption: false);
      addTearDown(server.close);
      Future<void> send() => SmtpSender.send(
        host: 'chat.test',
        port: 465,
        user: 'sender@chat.test',
        password: 'pw',
        from: 'sender@chat.test',
        to: 'one@chat.test',
        moreRecipients: ['two@chat.test'],
        message: 'body',
        connector: server.connect,
      );
      server.smtpRefusals['DATA'] = 554;
      await expectLater(
        send(),
        throwsA(
          isA<SmtpException>()
              .having((e) => e.stage, 'stage', SmtpStage.data)
              .having((e) => e.permanentFailure, 'permanent', true)
              .having((e) => e.recipient, 'recipient unspecified', isNull),
        ),
      );
      server.smtpRefusals.clear();
      server.recipientRefusals['two@chat.test'] = 552;
      await expectLater(
        send(),
        throwsA(
          isA<SmtpException>()
              .having((e) => e.recipient, 'recipient', 'two@chat.test')
              .having((e) => e.permanentRecipientFailure, 'permanent', true),
        ),
      );
    },
  );
}
