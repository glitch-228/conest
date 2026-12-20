import 'package:conest/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final at = DateTime.utc(2026);
  final trace = RouteTrace(
    route: MessageRoute.lanDirect,
    mark: MessageRouteMark.sent,
    at: at,
  );
  final empty = ChatMessage(
    id: 'm',
    conversationId: 'chat',
    senderDeviceId: 'one',
    recipientDeviceId: 'two',
    body: 'hello',
    outbound: true,
    state: DeliveryState.pending,
    createdAt: at,
  );

  test('Decoded empty metadata shares typed immutable defaults', () {
    final restored = ChatMessage.fromJson(empty.toJson());
    expect(restored.toJson(), empty.toJson());
    expect(restored.routeTrace, same(empty.routeTrace));
    expect(restored.recipientReadAt, same(empty.recipientReadAt));
    expect(restored.recipientStates, same(empty.recipientStates));
    expect(restored.reactions, same(empty.reactions));
    expect(restored.reactionClocks, same(empty.reactionClocks));
    expect(restored.pollClosedCheckpoint, same(empty.pollClosedCheckpoint));
    expect(() => restored.routeTrace.add(trace), throwsUnsupportedError);
    expect(() => restored.recipientReadAt['k'] = at, throwsUnsupportedError);
    expect(
      () => restored.recipientStates['k'] = DeliveryState.read,
      throwsUnsupportedError,
    );
    expect(() => restored.reactions['k'] = {'x'}, throwsUnsupportedError);
    expect(() => restored.reactionClocks['k'] = at, throwsUnsupportedError);
    expect(
      () => restored.pollClosedCheckpoint['k'] = 'v',
      throwsUnsupportedError,
    );
  });

  test('Metadata retains no mutable collections from its caller', () {
    final traces = <RouteTrace>[];
    final stamps = <String, DateTime>{};
    final states = <String, DeliveryState>{};
    final emoji = {'x'};
    final reactions = <String, Set<String>>{};
    final checkpoint = <String, String>{};
    ChatMessage copy() => empty.copyWith(
      routeTrace: traces,
      recipientReadAt: stamps,
      recipientStates: states,
      reactions: reactions,
      reactionClocks: stamps,
      pollClosedCheckpoint: checkpoint,
    );
    final before = copy();
    traces.add(trace);
    stamps['k'] = at;
    states['k'] = DeliveryState.read;
    reactions['k'] = emoji;
    checkpoint['k'] = 'v';
    expect(before.toJson(), empty.toJson());
    final after = copy();
    traces.clear();
    stamps.clear();
    states.clear();
    emoji.clear();
    reactions.clear();
    checkpoint.clear();
    expect(after.routeTrace, [trace]);
    expect(after.recipientReadAt, {'k': at});
    expect(after.recipientStates, {'k': DeliveryState.read});
    expect(after.reactions, {
      'k': {'x'},
    });
    expect(after.reactionClocks, {'k': at});
    expect(after.pollClosedCheckpoint, {'k': 'v'});
    expect(() => after.reactions['k']!.clear(), throwsUnsupportedError);
  });
}
