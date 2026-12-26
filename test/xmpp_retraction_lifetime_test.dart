import 'dart:async';

import 'package:conest/src/xmpp/xmpp_chat_client.dart';
import 'package:conest/src/xmpp/xmpp_chats.dart';
import 'package:conest/src/xmpp/xmpp_session.dart';
import 'package:conest/src/xmpp/xmpp_xml.dart';
import 'package:flutter_test/flutter_test.dart';

const _peer = 'peer@example.test';

class _Session implements XmppSession {
  final started = Completer<void>();
  final sent = <XmppElement>[];
  final pending = Completer<void>();

  @override
  String get jid => 'me@example.test';

  @override
  String newId() => 'correction';

  @override
  void addListener({
    void Function(XmppElement stanza)? onStanza,
    void Function(bool resumed)? onConnected,
  }) {}

  @override
  void start() {}

  @override
  void removeListener({
    void Function(XmppElement stanza)? onStanza,
    void Function(bool resumed)? onConnected,
  }) {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> send(XmppElement stanza) {
    sent.add(stanza);
    started.complete();
    return pending.future;
  }

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected session call: ${invocation.memberName}');
}

void main() {
  late _Session session;
  late XmppChats chats;
  late XmppChatClient client;
  XmppChatMessage current() => chats.chats[_peer]!.messages.single;

  setUp(() {
    session = _Session();
    chats = const XmppChats().addMessage(
      _peer,
      XmppChatMessage(
        id: 'm',
        from: session.jid,
        text: 'hello',
        at: DateTime.utc(2026),
        outgoing: true,
      ),
    );
    client = XmppChatClient(
      session: session,
      ownsSession: true,
      chats: () => chats,
      save: (next) => chats = next,
      sendReadMarkers: () => fail('Unexpected read marker'),
      log: (line) => fail(line),
    )..start();
  });

  test('a removed target is not retracted after preparation', () async {
    final pending = client.retract(_peer, 'm');
    chats = chats.withoutChat(_peer);
    session.pending.complete();
    await expectLater(pending, throwsStateError);
    expect(session.sent, isEmpty);
    expect(chats.chats, isEmpty);
  });

  test('a policy change blocks a prepared plaintext retraction', () async {
    final pending = client.retract(_peer, 'm');
    final chat = chats.chats[_peer]!;
    chats = chats.withChat(chat.copyWith(encryption: XmppChatEncryption.on));
    session.pending.complete();
    await expectLater(pending, throwsStateError);
    expect(session.sent, isEmpty);
    expect(current().retracted, isFalse);
  });

  test(
    'an identical replacement is not retracted on late completion',
    () async {
      final pending = client.retract(_peer, 'm');
      await session.started.future;
      chats = chats.updateMessage(
        _peer,
        (m) => m.id == 'm',
        (m) => XmppChatMessage(
          id: m.id,
          from: m.from,
          text: m.text,
          at: m.at,
          outgoing: m.outgoing,
        ),
      );
      session.pending.complete();
      await pending;
      expect(current().retracted, isFalse);
      expect(current().text, 'hello');
    },
  );

  test(
    'a recreated chat retaining the row does not inherit retraction',
    () async {
      final pending = client.retract(_peer, 'm');
      await session.started.future;
      final row = current();
      chats = const XmppChats().withChat(XmppChat(jid: _peer, messages: [row]));
      session.pending.complete();
      await pending;
      expect(current().retracted, isFalse);
    },
  );

  test('a metadata receipt does not block a live retraction', () async {
    final pending = client.retract(_peer, 'm');
    await session.started.future;
    chats = chats.updateMessage(
      _peer,
      (m) => m.id == 'm',
      (m) => m.copyWith(state: XmppMessageState.delivered),
    );
    session.pending.complete();
    await pending;
    expect(current().retracted, isTrue);
    expect(current().state, XmppMessageState.delivered);
  });

  test('stop and restart does not patch the replacement session', () async {
    final pending = client.retract(_peer, 'm');
    await session.started.future;
    await client.stop();
    client.start();
    session.pending.complete();
    await pending;
    expect(current().retracted, isFalse);
  });
}
