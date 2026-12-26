import 'dart:async';

import 'package:conest/src/xmpp/xmpp_chat_client.dart';
import 'package:conest/src/xmpp/xmpp_chats.dart';
import 'package:conest/src/xmpp/xmpp_session.dart';
import 'package:conest/src/xmpp/xmpp_xml.dart';
import 'package:flutter_test/flutter_test.dart';

const _peer = 'peer@example.test';

class _Session implements XmppSession {
  late void Function(XmppElement) receive;
  final sent = <XmppElement>[];
  final pending = Completer<void>();

  @override
  String get jid => 'me@example.test';

  @override
  String newId() => 'reaction';

  @override
  void addListener({
    void Function(XmppElement stanza)? onStanza,
    void Function(bool resumed)? onConnected,
  }) {
    receive = onStanza!;
  }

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
        from: _peer,
        text: 'hello',
        at: DateTime.utc(2026),
        outgoing: false,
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

  void incoming(XmppElement child) {
    session.receive(
      XmppElement(
        'message',
        attributes: {'type': 'chat', 'from': _peer},
        children: [child],
      ),
    );
  }

  void retract() {
    incoming(
      XmppElement('retract', xmlns: XmppNs.retract, attributes: {'id': 'm'}),
    );
    expect(current().retracted, isTrue);
  }

  void react() {
    incoming(
      XmppElement(
        'reactions',
        xmlns: XmppNs.reactions,
        attributes: {'id': 'm'},
        children: [XmppElement('reaction', text: '👍')],
      ),
    );
  }

  test('a stale action sends nothing after retraction', () async {
    retract();
    session.pending.complete();
    await client.react(_peer, 'm', {'👍'});
    expect(session.sent, isEmpty);
    expect(current().reactions, isEmpty);
  });

  test('a pending send cannot restore reactions after retraction', () async {
    final sending = client.react(_peer, 'm', {'👍'});
    expect(session.sent, hasLength(1));
    retract();
    session.pending.complete();
    await sending;
    expect(current().reactions, isEmpty);
    expect(chats.chats[_peer]!.unread, 1);
  });

  test('ignore incoming reactions after retraction', () {
    retract();
    react();
    expect(current().reactions, isEmpty);
  });

  test(
    'an identical replacement does not inherit a pending reaction',
    () async {
      final pending = client.react(_peer, 'm', {'👍'});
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
      expect(current().reactions, isEmpty);
    },
  );

  test(
    'a recreated chat retaining its row does not inherit a reaction',
    () async {
      final pending = client.react(_peer, 'm', {'👍'});
      final row = current();
      chats = const XmppChats().withChat(XmppChat(jid: _peer, messages: [row]));
      session.pending.complete();
      await pending;
      expect(current().reactions, isEmpty);
    },
  );

  test(
    'a newer own reaction is not overwritten by an older completion',
    () async {
      final pending = client.react(_peer, 'm', {'👍'});
      chats = chats.updateMessage(
        _peer,
        (m) => m.id == 'm',
        (m) => m.copyWith(
          reactions: {
            '❤': {session.jid},
          },
        ),
      );
      session.pending.complete();
      await pending;
      expect(current().reactions, {
        '❤': {session.jid},
      });
    },
  );

  test(
    'caller mutation cannot change the pending reaction selection',
    () async {
      final emoji = {'👍'};
      final pending = client.react(_peer, 'm', emoji);
      emoji
        ..clear()
        ..add('❤');
      session.pending.complete();
      await pending;
      expect(current().reactions, {
        '👍': {session.jid},
      });
    },
  );

  test('another participant reaction survives a pending local send', () async {
    final pending = client.react(_peer, 'm', {'👍'});
    chats = chats.updateMessage(
      _peer,
      (m) => m.id == 'm',
      (m) => m.copyWith(
        reactions: {
          '❤': {_peer},
        },
      ),
    );
    session.pending.complete();
    await pending;
    expect(current().reactions, {
      '❤': {_peer},
      '👍': {session.jid},
    });
  });

  test('wire and local reaction sets share the same limit', () async {
    final emoji = {for (var i = 0; i < 20; i++) 'emoji$i'};
    session.pending.complete();
    await client.react(_peer, 'm', emoji);
    expect(current().reactions.keys, emoji.take(16));
    expect(
      session.sent.single.child('reactions', XmppNs.reactions)!.children.length,
      16,
    );
  });

  test('a stopped client cannot patch a replacement session', () async {
    final pending = client.react(_peer, 'm', {'👍'});
    await client.stop();
    client.start();
    session.pending.complete();
    await pending;
    expect(current().reactions, isEmpty);
  });

  test('live reactions from both participants preserve unread state', () async {
    react();
    expect(current().reactions['👍'], {_peer});
    session.pending.complete();
    await client.react(_peer, 'm', {'👍'});
    expect(current().reactions['👍'], {_peer, session.jid});
    expect(chats.chats[_peer]!.unread, 1);
  });
}
