import 'package:conest/src/conest_theme.dart';
import 'package:conest/src/matrix_service.dart';
import 'package:conest/src/ui/matrix_room_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_matrix_native.dart';

class _ReadNative extends FakeMatrixNative {
  _ReadNative() : super(FakeMatrixHub());
  final receipts = <String>[];

  @override
  Future<Map<String, dynamic>> request(
    String op, [
    Map<String, Object?> parameters = const {},
    Duration timeout = const Duration(minutes: 2),
  ]) async {
    if (op == 'read_receipt') receipts.add(parameters['eventId'] as String);
    return super.request(op, parameters, timeout);
  }
}

Map<String, dynamic> _message(int n) => {
  'event_id': '\$event$n',
  'type': 'm.room.message',
  'sender': '@bob:x',
  'origin_server_ts': n,
  'content': {'msgtype': 'm.text', 'body': 'Message $n'},
};

void main() {
  testWidgets('covered Matrix room does not mark new events until visible', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: MatrixRoomScreen(
          client: client,
          roomId: '!r:x',
          palette: ConestPalette(),
        ),
      ),
    );
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(1)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, contains(r'$event1'));
    native.receipts.clear();
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Cover')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(2)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event2']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Matrix history scroll does not mark a newer offscreen event', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MatrixRoomScreen(
          client: client,
          roomId: '!r:x',
          palette: ConestPalette(),
        ),
      ),
    );
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [for (var i = 1; i <= 30; i++) _message(i)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, contains(r'$event30'));
    native.receipts.clear();
    final scroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    scroll.position.jumpTo(500);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(31)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event31']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('inactive Matrix room marks only after app resumes', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MatrixRoomScreen(
          client: client,
          roomId: '!r:x',
          palette: ConestPalette(),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(1)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event1']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('a root route covering nested Matrix navigation blocks reads', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    final root = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => MatrixRoomScreen(
              client: client,
              roomId: '!r:x',
              palette: ConestPalette(),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(1)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event1']);
    native.receipts.clear();
    root.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Root cover')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(2)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    root.currentState!.pop();
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event2']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a root dialog covering nested Matrix navigation blocks reads', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    final root = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => MatrixRoomScreen(
              client: client,
              roomId: '!r:x',
              palette: ConestPalette(),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(1)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event1']);
    native.receipts.clear();
    root.currentState!.push(
      DialogRoute<void>(
        context: root.currentContext!,
        builder: (_) => const AlertDialog(content: Text('Root dialog')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [_message(2)],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    root.currentState!.pop();
    await tester.pumpAndSettle();
    expect(native.receipts, [r'$event2']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a root dialog covering three-level Matrix navigation blocks reads',
    (tester) async {
      final native = _ReadNative()
        ..rooms = [
          {'roomId': '!r:x', 'name': 'Room'},
        ];
      late MatrixClientService client;
      await tester.runAsync(() async {
        client = MatrixClientService(
          api: native,
          store: () async => (path: '/store', passphrase: 'p'),
          onSession: (_) async {},
        );
        await client.signInWithPassword(
          homeserver: 'https://x',
          user: 'alice',
          password: 'p',
        );
        await client.refreshRooms();
      });
      addTearDown(client.dispose);
      final root = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: root,
          home: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Navigator(
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => MatrixRoomScreen(
                    client: client,
                    roomId: '!r:x',
                    palette: ConestPalette(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        native.emit({
          'type': 'timeline',
          'roomId': '!r:x',
          'events': [_message(1)],
        });
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
      expect(native.receipts, [r'$event1']);
      native.receipts.clear();
      root.currentState!.push(
        DialogRoute<void>(
          context: root.currentContext!,
          builder: (_) => const AlertDialog(content: Text('Root dialog')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        native.emit({
          'type': 'timeline',
          'roomId': '!r:x',
          'events': [_message(2)],
        });
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
      expect(native.receipts, isEmpty);
      root.currentState!.pop();
      await tester.pumpAndSettle();
      expect(native.receipts, [r'$event2']);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('a row taller than the viewport is not guessed read', (
    tester,
  ) async {
    final native = _ReadNative()
      ..rooms = [
        {'roomId': '!r:x', 'name': 'Room'},
      ];
    late MatrixClientService client;
    await tester.runAsync(() async {
      client = MatrixClientService(
        api: native,
        store: () async => (path: '/store', passphrase: 'p'),
        onSession: (_) async {},
      );
      await client.signInWithPassword(
        homeserver: 'https://x',
        user: 'alice',
        password: 'p',
      );
      await client.refreshRooms();
    });
    addTearDown(client.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MatrixRoomScreen(
          client: client,
          roomId: '!r:x',
          palette: ConestPalette(),
        ),
      ),
    );
    final tall = _message(1);
    tall['content'] = {
      'msgtype': 'm.text',
      'body': List.filled(200, 'A long line').join('\n'),
    };
    await tester.runAsync(() async {
      native.emit({
        'type': 'timeline',
        'roomId': '!r:x',
        'events': [tall],
      });
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(native.receipts, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
