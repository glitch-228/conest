import 'dart:convert';
import 'package:conest/src/email/mail_socket.dart';
import 'package:conest/src/email/smtp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/fake_mail_server.dart';

void main() {
  test(
    'strict SMTP refuses AUTH, RCPT and DATA without accepting mail',
    () async {
      final server = await FakeMailServer.start(requireEncryption: false);
      addTearDown(server.close);
      Future<void> send() => SmtpSender.send(
        host: 'chat.test',
        port: 465,
        user: 'a@chat.test',
        password: 'pw',
        from: 'a@chat.test',
        to: 'b@chat.test',
        message: 'test',
        connector: server.connect,
      );
      for (final (phase, code) in [
        ('AUTH', 535),
        ('RCPT', 501),
        ('DATA', 554),
      ]) {
        server.smtpRefusals[phase] = code;
        await expectLater(
          send(),
          throwsA(
            isA<SmtpException>().having((e) => e.code, 'phase error', code),
          ),
        );
        expect(server.smtpAccepted, 0);
        server.smtpRefusals.clear();
      }
      await send();
      expect(server.smtpAuthAttempts, 4);
      expect(server.smtpDataAttempts, 2);
      expect(server.smtpAccepted, 1);
      expect(server.mailboxes['b@chat.test'], hasLength(1));
    },
  );

  test('strict IMAP honors UID range upper bounds and UIDNEXT', () async {
    final server = await FakeMailServer.start(requireEncryption: false);
    addTearDown(server.close);
    for (var i = 0; i < 5; i++) {
      server.deliver('a@chat.test', 'body $i');
    }
    final socket = await server.connect('chat.test', 993, tls: false);
    final reader = MailLineReader(socket.input);
    addTearDown(() async {
      await reader.cancel();
      await socket.close();
    });
    await reader.readLine();
    Future<List<String>> command(String tag, String value) async {
      socket.write(latin1.encode('$tag $value\r\n'));
      final lines = <String>[];
      while (true) {
        final line = await reader.readLine();
        lines.add(line);
        if (line.startsWith('$tag ')) return lines;
      }
    }

    await command('a', 'LOGIN "a@chat.test" "pw"');
    final selected = await command('b', 'SELECT INBOX');
    expect(selected, contains('* OK [UIDNEXT 6] ok'));
    expect(await command('c', 'UID SEARCH UID 2:3'), contains('* SEARCH 2 3'));
    expect(server.uidSearchRanges, [(2, 3)]);
  });
}
