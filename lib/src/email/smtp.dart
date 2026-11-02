import 'dart:convert';

import 'mail_socket.dart';

enum SmtpStage { greeting, hello, authentication, sender, recipient, data }

/// An SMTP server refused a command.
class SmtpException implements Exception {
  const SmtpException(this.code, this.message, {this.recipient, this.stage});
  final int code;
  final String message;

  /// Set only for a refused RCPT command, never AUTH or the message body.
  final String? recipient;
  final SmtpStage? stage;
  bool get authenticationFailure =>
      const {530, 534, 535, 538}.contains(code) ||
      (stage == SmtpStage.authentication && code >= 500 && code < 600);
  bool get permanentFailure => code >= 500 && code < 600 && !authenticationFailure;
  bool get permanentRecipientFailure =>
      recipient != null && permanentFailure;

  /// 4xx replies may succeed later.
  bool get temporary => code >= 400 && code < 500;

  @override
  String toString() => 'SMTP $code: $message';
}

/// Sends one message per connection: EHLO, AUTH PLAIN, MAIL, RCPT, DATA.
abstract final class SmtpSender {
  static Future<void> send({
    required String host,
    required int port,
    required String user,
    required String password,
    required String from,
    required String to,
    String? message,

    /// Makes the message after the login and the recipients are accepted:
    /// what is to be sealed waits for the connection, not the other way.
    Future<String> Function()? buildMessage,
    List<String> moreRecipients = const [],
    bool tls = true,
    MailConnector? connector,
    void Function()? beforeAuthenticate,
    void Function()? beforeSend,
  }) async {
    final socket = await (connector ?? connectMailSocket)(host, port, tls: tls);
    final reader = MailLineReader(socket.input);
    Future<(int, String)> reply() async {
      final lines = <String>[];
      while (true) {
        final line = await reader.readLine();
        if (line.length < 3) throw SmtpException(0, line);
        lines.add(line.length > 4 ? line.substring(4) : '');
        if (line.length == 3 || line[3] != '-') {
          return (int.tryParse(line.substring(0, 3)) ?? 0, lines.join(' '));
        }
      }
    }

    Future<String> expect(int code, [String? command, SmtpStage? stage]) async {
      if (command != null) socket.write(latin1.encode('$command\r\n'));
      final (got, text) = await reply();
      if (got ~/ 100 != code ~/ 100) {
        throw SmtpException(got,
          stage == SmtpStage.authentication ? 'Email authentication failed.' : text,
          stage: stage);
      }
      return text;
    }

    try {
      await expect(220);
      // An address literal: servers that require a fully qualified name
      // (chatmail on port 443) refuse a bare "localhost", and the
      // device's own name is nobody's business.
      await expect(250, 'EHLO [127.0.0.1]');
      beforeAuthenticate?.call();
      await expect(
        235,
        'AUTH PLAIN ${base64Encode(utf8.encode('\u0000$user\u0000$password'))}',
        SmtpStage.authentication,
      );
      await expect(250, 'MAIL FROM:<$from>', SmtpStage.sender);
      for (final recipient in {to, ...moreRecipients}) {
        try {
          await expect(250, 'RCPT TO:<$recipient>', SmtpStage.recipient);
        } on SmtpException catch (error) {
          throw SmtpException(error.code, error.message,
              recipient: recipient, stage: error.stage);
        }
      }
      await expect(354, 'DATA', SmtpStage.data);
      beforeSend?.call();
      final text = message ?? await buildMessage!();
      beforeSend?.call();
      final body = text
          .replaceAll('\r\n', '\n')
          .split('\n')
          .map((line) => line.startsWith('.') ? '.$line' : line)
          .join('\r\n');
      socket.write(latin1.encode('$body\r\n.\r\n'));
      await expect(250, null, SmtpStage.data);
      socket.write(latin1.encode('QUIT\r\n'));
    } finally {
      await reader.cancel();
      await socket.close();
    }
  }
}
