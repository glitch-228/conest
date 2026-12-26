import 'dart:async';

import 'package:conest/src/network_monitor.dart';
import 'package:conest/src/platform_bridge.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const free = (metered: false, roaming: false);
  const metered = (metered: true, roaming: false);
  const roaming = (metered: true, roaming: true);
  const wifi = ['wifi'];

  test(
    'shared Android channel handles free, metered and unknown costs',
    () async {
      const channel = MethodChannel('test/system');
      final bridge = PlatformBridge(channel: channel);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final cost in [free, metered, roaming, null]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'isActiveNetworkMetered');
          return cost == null
              ? null
              : {'metered': cost.metered, 'roaming': cost.roaming};
        });
        expect(await bridge.isActiveNetworkMetered(), cost ?? metered);
      }
      messenger.setMockMethodCallHandler(channel, null);
    },
  );

  late StreamController<List<String>> stream;
  late Completer<List<String>> snapshot;
  late List<Completer<({bool metered, bool roaming})>> costs;
  late List<String> primed, changes, initial;
  late NetworkMonitor monitor;
  void activate() => monitor.activate(
    initial: (label) async => initial.add(label),
    changed: changes.add,
  );
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  group('Android network labels', () {
    setUp(() {
      stream = StreamController(sync: true);
      snapshot = Completer();
      costs = [];
      primed = [];
      changes = [];
      initial = [];
      monitor = NetworkMonitor(
        events: stream.stream,
        snapshot: () => snapshot.future,
        prime: primed.add,
        cost: () {
          costs.add(Completer());
          return costs.last.future;
        },
      );
    });
    tearDown(() async {
      await monitor.dispose();
      await stream.close();
    });

    test(
      'same Wi-Fi becomes metered, then unmetered without route churn',
      () async {
        expect(primed.single, 'metered');
        snapshot.complete(wifi);
        await settle();
        expect(primed.last, 'metered');
        costs.last.complete(metered);
        await settle();
        activate();
        expect(initial, ['wifi,metered']);
        for (final value in [metered, free, free, metered]) {
          stream.add(wifi);
          costs.last.complete(value);
          await settle();
        }
        expect(changes, ['wifi', 'wifi,metered']);
      },
    );

    test(
      'a late initial result and stale free reply cannot override roaming',
      () async {
        activate();
        stream.add(wifi);
        stream.add(['mobile']);
        snapshot.complete(wifi);
        costs.last.complete(roaming);
        await settle();
        costs.first.complete(free);
        await settle();
        expect(costs.length, 2);
        expect(primed.last, 'mobile,roaming');
        expect(changes, ['mobile,roaming']);
      },
    );

    test('initialization cannot restore stale Wi-Fi during a switch', () async {
      stream.add(wifi);
      costs.last.complete(free);
      await settle();
      stream.add(['mobile']);
      activate();
      expect(initial, isEmpty);
      expect(primed.last, 'metered');
      costs.last.complete(free);
      await settle();
      expect(changes, ['mobile']);
    });

    test(
      'failed checks remain metered, offline skips checks, dispose detaches',
      () async {
        activate();
        stream.add(['ethernet']);
        costs.last.completeError(MissingPluginException());
        await settle();
        stream.add(['none']);
        expect(costs.length, 1);
        stream.add(wifi);
        await monitor.dispose();
        expect(stream.hasListener, isFalse);
        costs.last.complete(free);
        await settle();
        expect(changes, ['ethernet,metered', 'none']);
      },
    );
  });
}
