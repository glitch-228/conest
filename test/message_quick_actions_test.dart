import 'package:conest/src/ui/message_quick_actions.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final direction in TextDirection.values) {
    testWidgets(
      'desktop message actions follow hover and direction $direction',
      (tester) async {
        var replies = 0;
        var menus = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: direction,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 300,
                    height: 100,
                    child: MessageQuickActions(
                      background: Colors.white,
                      foreground: Colors.black,
                      replyLabel: 'Reply',
                      menuLabel: 'Message actions',
                      onReply: () => replies++,
                      onMenu: () => menus++,
                      child: const ColoredBox(
                        color: Colors.blue,
                        child: SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.byTooltip('Reply'), findsNothing);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(
          location: tester.getCenter(find.byType(MessageQuickActions)),
        );
        await tester.pump();
        expect(find.byTooltip('Reply'), findsOneWidget);
        final parent = tester.getRect(find.byType(MessageQuickActions));
        final button = tester.getRect(
          find.byKey(const ValueKey('message-quick-menu')),
        );
        if (direction == TextDirection.ltr) {
          expect(button.right, closeTo(parent.right - 8, 1));
        } else {
          expect(button.left, closeTo(parent.left + 8, 1));
        }
        await tester.tap(find.byTooltip('Reply'));
        await tester.tap(find.byTooltip('Message actions'));
        expect(replies, 1);
        expect(menus, 1);
        await mouse.moveTo(const Offset(1, 1));
        await tester.pump();
        expect(find.byTooltip('Reply'), findsNothing);
        await mouse.removePointer();
      },
    );
  }

  testWidgets('a wide bubble never gets actions painted over its content', (
    tester,
  ) async {
    final anchor = GlobalKey();
    var replies = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              height: 100,
              child: MessageQuickActions(
                background: Colors.white,
                foreground: Colors.black,
                replyLabel: 'Reply',
                menuLabel: 'Message actions',
                onReply: () => replies++,
                onMenu: () {},
                anchor: () {
                  final box =
                      anchor.currentContext!.findRenderObject()! as RenderBox;
                  return box.localToGlobal(Offset.zero) & box.size;
                },
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(key: anchor, width: 250, height: 60),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(
      location: tester.getCenter(find.byType(MessageQuickActions)),
    );
    await tester.pump();
    expect(find.byTooltip('Reply'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(replies, 1);
    await mouse.removePointer();
  });

  testWidgets('keyboard focus reveals the same actions', (tester) async {
    var replies = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageQuickActions(
            background: Colors.white,
            foreground: Colors.black,
            replyLabel: 'Reply',
            menuLabel: 'Message actions',
            onReply: () => replies++,
            onMenu: () {},
            child: const SizedBox(height: 100),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(find.byTooltip('Reply'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(replies, 1);
  });
}
