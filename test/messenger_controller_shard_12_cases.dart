part of 'messenger_controller_test.dart';

void registerMessengerControllerShard12() {
  test('a group message its author could not hand on still reaches a '
      'member through the slow catch-up', () async {
    final network = _InProcessIrohNetwork();
    final relay = _FakeRelayClient();
    var carolNow = DateTime.now().toUtc();
    Future<MessengerController> device(
      String name, {
      DateTime Function()? now,
    }) async {
      final controller = await _createController(
        relayClient: relay,
        displayName: name,
        transportRegistryFactory: network.registry,
        nowProvider: now,
        // Battery saver (the tests' default) skips the slow catch-up.
        energyPolicy: EnergyPolicy.fixed(EnergyMode.limited),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    final alice = await device('Alice');
    final bob = await device('Bob');
    final carol = await device('Carol', now: () => carolNow);
    await _pairControllers(alice, bob);
    await _pairControllers(alice, carol);
    await _pairControllers(bob, carol);
    final group = await alice.createGroup(
      title: 'Slow',
      members: alice.contacts,
    );
    Future<void> settle(bool Function() ready, String reason) async {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!ready() && DateTime.now().isBefore(deadline)) {
        await Future.wait([bob.pollNow(), carol.pollNow(), alice.pollNow()]);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue, reason: reason);
    }

    await settle(
      () => bob.visibleGroups.isNotEmpty && carol.visibleGroups.isNotEmpty,
      'the group did not reach everyone',
    );
    // Carol's catch-up clock starts.
    await carol.pollNow();
    relay.shouldFailStore = (_, _, _, _, _) => true;
    final aliceIroh = alice.identity!.irohEndpointId!;
    final carolIroh = carol.identity!.irohEndpointId!;
    final bobIroh = bob.identity!.irohEndpointId!;
    network.blockedPairs
      ..add((aliceIroh, carolIroh))
      ..add((carolIroh, aliceIroh));
    await alice.sendGroupMessage(groupId: group.groupId, body: 'gone quiet');
    // Alice is no longer driven (her app is in the background), so her
    // retries never ask anyone; Bob pulls her signed event.
    final bobDeadline = DateTime.now().add(const Duration(seconds: 20));
    bool bobHasSigned() => bob
        .messagesForGroup(group.groupId)
        .any(
          (m) =>
              m.body == 'gone quiet' && m.verifiedGroupHistoryEventId != null,
        );
    while (!bobHasSigned() && DateTime.now().isBefore(bobDeadline)) {
      await Future.wait([bob.pollNow(), carol.pollNow()]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(bobHasSigned(), isTrue, reason: 'Bob did not get the signed event');
    // Then Alice is gone before she could ask anyone.
    network.blockedPairs
      ..add((aliceIroh, bobIroh))
      ..add((bobIroh, aliceIroh));
    for (var i = 0; i < 20; i++) {
      await Future.wait([bob.pollNow(), carol.pollNow()]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      carol.messagesForGroup(group.groupId).any((m) => m.body == 'gone quiet'),
      isFalse,
    );
    carolNow = carolNow.add(const Duration(minutes: 21));
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    bool reached() => carol
        .messagesForGroup(group.groupId)
        .any((m) => m.body == 'gone quiet');
    while (!reached() && DateTime.now().isBefore(deadline)) {
      await Future.wait([bob.pollNow(), carol.pollNow()]);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(reached(), isTrue, reason: 'the slow catch-up did not bring it');
  });

  test(
    'when every member is reached, a group message causes no notices',
    () async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      final devices = <MessengerController>[];
      for (final name in ['Alice', 'Bob', 'Carol', 'Dan', 'Eve']) {
        final controller = await _createController(
          relayClient: relay,
          displayName: name,
          transportRegistryFactory: network.registry,
        );
        addTearDown(controller.dispose);
        devices.add(controller);
      }
      final alice = devices.first;
      for (final other in devices.skip(1)) {
        await _pairControllers(alice, other);
      }
      final group = await alice.createGroup(
        title: 'Quiet',
        members: alice.contacts,
      );
      Future<void> settle(bool Function() ready) async {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (!ready() && DateTime.now().isBefore(deadline)) {
          await Future.wait([for (final d in devices) d.pollNow()]);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(ready(), isTrue);
      }

      await settle(
        () => devices.skip(1).every((d) => d.visibleGroups.isNotEmpty),
      );
      for (var i = 0; i < 40; i++) {
        await Future.wait([for (final d in devices) d.pollNow()]);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      // Counted from before the first message (notices to a member are
      // spaced 20 s apart, so the second alone could hide them).
      final before = [for (final d in devices) d.groupNoticesSent];
      await alice.sendGroupMessage(groupId: group.groupId, body: 'warm up');
      await settle(
        () => devices
            .skip(1)
            .every(
              (d) => d
                  .messagesForGroup(group.groupId)
                  .any((m) => m.body == 'warm up'),
            ),
      );
      await alice.sendGroupMessage(groupId: group.groupId, body: 'hello all');
      await settle(
        () => devices
            .skip(1)
            .every(
              (d) => d
                  .messagesForGroup(group.groupId)
                  .any((m) => m.body == 'hello all'),
            ),
      );
      for (var i = 0; i < 40; i++) {
        await Future.wait([for (final d in devices) d.pollNow()]);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      final sent = [
        for (var i = 0; i < devices.length; i++)
          devices[i].groupNoticesSent - before[i],
      ];
      expect(sent.reduce((a, b) => a + b), 0, reason: 'notices: $sent');
    },
  );

  test('a group message reaches a member its author cannot reach, through '
      'a member who can', () async {
    final network = _InProcessIrohNetwork();
    final relay = _FakeRelayClient();
    Future<MessengerController> device(String name) async {
      final controller = await _createController(
        relayClient: relay,
        displayName: name,
        transportRegistryFactory: network.registry,
      );
      addTearDown(controller.dispose);
      return controller;
    }

    final alice = await device('Alice');
    final bob = await device('Bob');
    final carol = await device('Carol');
    await _pairControllers(alice, bob);
    await _pairControllers(alice, carol);
    final group = await alice.createGroup(
      title: 'Relay',
      members: alice.contacts,
    );
    await _waitForIroh(() {
      unawaited(bob.pollNow());
      unawaited(carol.pollNow());
      return bob.visibleGroups.isNotEmpty && carol.visibleGroups.isNotEmpty;
    });
    // Everyone's history is in step before the link between Alice and
    // Carol goes (no relays either).
    await alice.sendGroupMessage(groupId: group.groupId, body: 'warm up');
    await _waitForIroh(() {
      unawaited(bob.pollNow());
      unawaited(carol.pollNow());
      return [bob, carol].every(
        (d) =>
            d.messagesForGroup(group.groupId).any((m) => m.body == 'warm up'),
      );
    });
    relay.shouldFailStore = (_, _, _, _, _) => true;
    final aliceIroh = alice.identity!.irohEndpointId!;
    final carolIroh = carol.identity!.irohEndpointId!;
    network.blockedPairs
      ..add((aliceIroh, carolIroh))
      ..add((carolIroh, aliceIroh));

    await alice.sendGroupMessage(groupId: group.groupId, body: 'via Bob');
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    bool reached() =>
        carol.messagesForGroup(group.groupId).any((m) => m.body == 'via Bob');
    while (!reached() && DateTime.now().isBefore(deadline)) {
      await Future.wait([alice.pollNow(), bob.pollNow(), carol.pollNow()]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(reached(), isTrue, reason: 'Carol never got Alice\'s message');
    // Once Carol holds what Bob holds, his announcement makes her pull
    // nothing; one newer event than hers does.
    final bobHeads = await bob.groupHeadsForTesting(group.groupId);
    final deadline2 = DateTime.now().add(const Duration(seconds: 10));
    while (await carol.groupAnnouncementHasNewerForTesting(
          group.groupId,
          bobHeads,
        ) &&
        DateTime.now().isBefore(deadline2)) {
      await Future.wait([bob.pollNow(), carol.pollNow()]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(
      await carol.groupAnnouncementHasNewerForTesting(group.groupId, bobHeads),
      isFalse,
    );
    final aliceId = alice.identity!.deviceId;
    expect(
      await carol.groupAnnouncementHasNewerForTesting(group.groupId, {
        ...bobHeads,
        aliceId: (bobHeads[aliceId] ?? 0) + 1,
      }),
      isTrue,
    );
    expect(
      await carol.groupAnnouncementHasNewerForTesting(group.groupId, 'junk'),
      isTrue,
    );
    expect(
      carol
          .messagesForGroup(group.groupId)
          .where((m) => m.body == 'via Bob')
          .single
          .senderDeviceId,
      alice.identity!.deviceId,
    );
  });

  testWidgets('a send that finds no route goes into the error history, '
      'shown in its screen', (tester) async {
    final relay = _FakeRelayClient();
    final (alice, bob) = (await tester.runAsync(() async {
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        keepErrorHistory: true,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
      );
      await _pairControllers(alice, bob);
      return (alice, bob);
    }))!;
    addTearDown(alice.dispose);
    addTearDown(bob.dispose);
    expect(alice.errorHistoryEnabled, isTrue);
    expect(bob.errorHistoryEnabled, isFalse);
    relay.shouldFailStore = (_, _, _, _, _) => true;
    await tester.runAsync(
      () => alice
          .sendMessage(contact: alice.contacts.single, body: 'lost')
          .catchError((Object _) {}),
    );
    expect(
      alice.errorHistoryEntries.any(
        (entry) => entry.kind == 'send' && entry.text.contains('Bob'),
      ),
      isTrue,
    );
    await tester.pumpWidget(
      MaterialApp(home: ErrorHistoryScreen(controller: alice)),
    );
    expect(find.textContaining('found no route'), findsWidgets);
    await tester.enterText(
      find.byKey(const ValueKey('error-history-filter')),
      'nothing like this',
    );
    await tester.pump();
    expect(find.text('Nothing recorded.'), findsOneWidget);
  });

  testWidgets('the problem report built from a controller holds no message '
      'text, names, addresses or keys', (tester) async {
    final relay = _FakeRelayClient();
    final (alice, bob) = (await tester.runAsync(() async {
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        keepErrorHistory: true,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob Zebrowski',
      );
      await _pairControllers(alice, bob);
      return (alice, bob);
    }))!;
    addTearDown(alice.dispose);
    addTearDown(bob.dispose);
    relay.shouldFailStore = (_, _, _, _, _) => true;
    await tester.runAsync(
      () => alice
          .sendMessage(
            contact: alice.contacts.single,
            body: 'ZXQ-private-message-7391',
          )
          .catchError((Object _) {}),
    );
    // An error that carries the source of what it could not parse, and one
    // that carries an address.
    alice.recordError(
      'receive',
      'Dropped message: '
          '${const FormatException('Unexpected character', '{"text":"ZXQ-source-text-4417"}', 3)}',
    );
    alice.recordError(
      'carrier',
      'Route failed: ${const SocketException('Connection refused', address: null)} '
          'to 203.0.113.77:4433',
    );
    // The error history above is stamped by the real clock, so the report
    // is built at the real time too (a fixed date expires).
    final reportTime = DateTime.now().toUtc();
    final crashes = CrashCatcher(now: () => reportTime);
    crashes.record(
      'zone',
      'Bad state while sending to Bob Zebrowski',
      StackTrace.fromString('#0 main (package:conest/main.dart:1)'),
      context: 'file /home/anna/Documents/ZXQ-private-message-7391.txt',
    );
    final inputs = collectProblemReportInputs(
      buildInfo: ConestBuildInfo(
        appName: 'Conest',
        packageName: 'dev.conest.conest',
        version: '0.4.3',
        buildNumber: '306201',
        channel: UpdateChannel.canary,
        isDebugBuild: false,
        buildTag: 'v0.4.3-canary.20261103.1',
      ),
      updateChannel: 'canary',
      crashes: crashes,
      controller: alice,
      now: reportTime,
    );
    final report = await tester.runAsync(
      () => buildProblemReportOffMain(inputs),
    );
    final me = alice.identity!;
    final peer = alice.contacts.single;
    for (final secret in [
      'ZXQ-private-message-7391',
      'ZXQ-source-text-4417',
      'Zebrowski',
      'anna',
      '203.0.113.77',
      me.privateKeyBase64,
      me.accountId,
      me.deviceId,
      peer.deviceId,
      peer.accountId,
    ]) {
      expect(report, isNot(contains(secret)), reason: secret);
    }
    // And it is still a useful report.
    expect(report, contains('Channel: canary'));
    expect(report, contains('found no route'));
    expect(report, contains('Dropped message: FormatException'));
    expect(report, contains('Bad state while sending to [name]'));
    expect(report, contains('localRelay: '));
  });

  test(
    'a full transport test knows each route in both directions',
    () async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      var bobLater = Duration.zero;
      Future<MessengerController> device(
        String name, {
        DateTime Function()? now,
      }) async {
        final controller = await _createController(
          relayClient: relay,
          displayName: name,
          transportRegistryFactory: network.registry,
          nowProvider: now,
          debugBuildId: 'test@abc',
          keepErrorHistory: true,
        );
        addTearDown(controller.dispose);
        return controller;
      }

      final alice = await device('Alice');
      final bob = await device(
        'Bob',
        now: () => DateTime.now().toUtc().add(bobLater),
      );
      await _pairControllers(alice, bob);
      var polling = true;
      addTearDown(() => polling = false);
      unawaited(() async {
        while (polling) {
          await Future.wait([
            alice.pollNow(),
            bob.pollNow(),
          ]).catchError((_) => const <void>[]);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }());
      final report = await alice.runTransportExchangeTest(
        alice.contacts.single,
        remoteTimeout: const Duration(seconds: 30),
      );
      expect(report.remote, isNotNull, reason: report.remoteError);
      expect(report.directions['irohDirect'], RouteDirections.twoWay);
      expect(report.local.inventory, isNotEmpty);
      expect(report.remote!.inventory, isNotEmpty);
      expect(alice.errorHistoryEntries.any((e) => e.kind == 'test'), isTrue);

      // Alice's Iroh no longer reaches Bob; his still reaches her.
      network.blockedPairs.add((
        alice.identity!.irohEndpointId!,
        bob.identity!.irohEndpointId!,
      ));
      // Bob answers one test a minute.
      bobLater = const Duration(minutes: 2);
      final oneWay = await alice.runTransportExchangeTest(
        alice.contacts.single,
        remoteTimeout: const Duration(seconds: 30),
      );
      expect(oneWay.remote, isNotNull, reason: oneWay.remoteError);
      expect(oneWay.directions['irohDirect'], isNot(RouteDirections.twoWay));
      expect(oneWay.remote!.results['irohDirect']?.roundTripMs, isNotNull);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'debug Nostr route tracing is explicit and closes on success or exception',
    () async {
      expect(
        DebugRunRequest.fromArgs(const [
          '--debug-run=none',
        ])!.nostrRouteDiagnostics,
        isFalse,
      );
      expect(
        DebugRunRequest.fromArgs(const [
          '--debug-run=none',
          '--debug-nostr-route-diagnostics',
        ])!.nostrRouteDiagnostics,
        isTrue,
      );
      final controller = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'unused',
        createIdentity: false,
        debugBuildId: 'debug-nostr-route-fixture',
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) controller.dispose();
      });
      final root = _tempDirRemovedAfterTest('nostr_diagnostic_run_');
      final path = '${root.path}/report.json';
      await runDebugRequest(
        controller,
        const DebugRunRequest(what: 'none', wait: Duration.zero),
        defaultReportPath: () async {
          expect(controller.activeNostrRouteDiagnosticsForTesting, isNull);
          return path;
        },
      );
      expect(
        jsonDecode(File(path).readAsStringSync()),
        isNot(contains('nostrRoutes')),
      );
      var closed = () => false;
      await runDebugRequest(
        controller,
        const DebugRunRequest(
          what: 'none',
          wait: Duration.zero,
          nostrRouteDiagnostics: true,
        ),
        defaultReportPath: () async {
          final trace = controller.activeNostrRouteDiagnosticsForTesting!;
          closed = () => trace.closed;
          return path;
        },
      );
      expect(
        (jsonDecode(File(path).readAsStringSync()) as Map)['nostrRoutes'],
        isA<Map>(),
      );
      expect(closed(), isTrue);
      expect(controller.activeNostrRouteDiagnosticsForTesting, isNull);
      await expectLater(
        runDebugRequest(
          controller,
          const DebugRunRequest(what: 'none', nostrRouteDiagnostics: true),
          defaultReportPath: () async {
            final trace = controller.activeNostrRouteDiagnosticsForTesting!;
            closed = () => trace.closed;
            throw StateError('private path');
          },
        ),
        throwsStateError,
      );
      expect(closed(), isTrue);
      expect(controller.activeNostrRouteDiagnosticsForTesting, isNull);
      final old = controller.beginNostrRouteDiagnostics()!;
      final current = controller.beginNostrRouteDiagnostics()!;
      expect(old.closed, isTrue);
      controller.endNostrRouteDiagnostics(old);
      expect(controller.activeNostrRouteDiagnosticsForTesting, same(current));
      controller.endNostrRouteDiagnostics(current);
      final duringDispose = controller.beginNostrRouteDiagnostics()!;
      controller.dispose();
      disposed = true;
      expect(duringDispose.closed, isTrue);
      expect(controller.activeNostrRouteDiagnosticsForTesting, isNull);
      expect(controller.beginNostrRouteDiagnostics(), isNull);
    },
  );

  test('a non-debug channel ignores an explicit Nostr trace request', () async {
    final controller = await _createController(
      relayClient: _FakeRelayClient(),
      displayName: 'unused',
      createIdentity: false,
    );
    addTearDown(controller.dispose);
    final root = _tempDirRemovedAfterTest('nostr_diagnostic_disabled_');
    final path = '${root.path}/report.json';
    await runDebugRequest(
      controller,
      const DebugRunRequest(
        what: 'none',
        wait: Duration.zero,
        nostrRouteDiagnostics: true,
      ),
      defaultReportPath: () async => path,
    );
    expect(controller.beginNostrRouteDiagnostics(), isNull);
    expect(
      jsonDecode(File(path).readAsStringSync()),
      isNot(contains('nostrRoutes')),
    );
  });

  test(
    'a debug build started for tests runs them and writes a report',
    () async {
      expect(DebugRunRequest.fromArgs(const ['--other']), isNull);
      expect(DebugRunRequest.fromArgs(const ['--debug-run=nonsense']), isNull);
      final parsed = DebugRunRequest.fromArgs(const [
        '--debug-run=routes',
        '--debug-report=/tmp/x.json',
        '--debug-wait=0',
        '--debug-exit',
      ])!;
      expect(parsed.reportPath, '/tmp/x.json');
      expect(parsed.exitAfter, isTrue);
      expect(parsed.wait, Duration.zero);
      expect(DebugRunRequest.fromExtra('routes')?.what, 'routes');
      expect(DebugRunRequest.fromExtra('rm -rf'), isNull);

      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      Future<MessengerController> device(String name) async {
        final controller = await _createController(
          relayClient: relay,
          displayName: name,
          transportRegistryFactory: network.registry,
          debugBuildId: 'test@abc',
          keepErrorHistory: true,
        );
        addTearDown(controller.dispose);
        return controller;
      }

      final alice = await device('Alice');
      final bob = await device('Bob');
      await _pairControllers(alice, bob);
      var polling = true;
      addTearDown(() => polling = false);
      unawaited(() async {
        while (polling) {
          await Future.wait([
            alice.pollNow(),
            bob.pollNow(),
          ]).catchError((_) => const <void>[]);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }());
      final root = Directory.systemTemp.createTempSync('conest_debug_run_');
      addTearDown(() => root.deleteSync(recursive: true));
      final path = await runDebugRequest(
        alice,
        const DebugRunRequest(what: 'routes', wait: Duration.zero),
        defaultReportPath: () async => '${root.path}/report.json',
      );
      final report = jsonDecode(File(path).readAsStringSync()) as Map;
      expect(report['build'], 'test@abc');
      expect(report, isNot(contains('idle')));
      expect(report['activity'], isNot(contains('idle')));
      final performance = report['performance'] as Map;
      expect(performance['frameCapture'], contains('registered'));
      expect(performance['frames'], contains('frames'));
      final contacts = report['contacts'] as List;
      expect(contacts.single['contact'], 'Bob');
      expect(
        (contacts.single['report'] as Map)['directions'],
        containsPair('irohDirect', 'twoWay'),
      );
      expect(report['errorHistory'], isA<String>());
    },
  );

  test('a requested idle interval has its own activity sample', () async {
    final controller = await _createController(
      relayClient: _FakeRelayClient(),
      displayName: 'unused',
      createIdentity: false,
      debugBuildId: 'test@abc',
    );
    addTearDown(controller.dispose);
    final root = _tempDirRemovedAfterTest('idle_report_');
    final path = await runDebugRequest(
      controller,
      const DebugRunRequest(
        what: 'none',
        wait: Duration.zero,
        idle: Duration(seconds: 1),
      ),
      defaultReportPath: () async => '${root.path}/report.json',
    );
    final report = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(report['idle'], containsPair('seconds', 1));
    final idle = (report['activity'] as Map)['idle'] as Map;
    expect(idle['seconds'], greaterThanOrEqualTo(1));
    expect(idle, contains('timerWakeups'));
  });

  test(
    'a lab run that is not finished by its deadline still writes a report',
    () async {
      // Nostr only in the lab: the phone's run never ended and no report
      // came ("Timed out waiting for the Android report").
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        debugBuildId: 'test@abc',
      );
      addTearDown(alice.dispose);
      final root = Directory.systemTemp.createTempSync('conest_debug_dead_');
      addTearDown(() => root.deleteSync(recursive: true));
      final path = '${root.path}/report.json';
      final run = runDebugRequest(
        alice,
        const DebugRunRequest(
          what: 'none',
          serve: Duration(seconds: 4),
          wait: Duration.zero,
          deadline: Duration(milliseconds: 500),
        ),
        defaultReportPath: () async => path,
      );
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final partial = jsonDecode(File(path).readAsStringSync()) as Map;
      expect(partial['deadlineReached'], isTrue);
      expect(partial['frameCapture'], contains('registered'));
      expect(partial['build'], 'test@abc');
      await run;
      final done = jsonDecode(File(path).readAsStringSync()) as Map;
      expect(done.containsKey('deadlineReached'), isFalse);
      expect(
        DebugRunRequest.fromArgs([
          '--debug-run=none',
          '--debug-deadline=120',
        ])!.deadline,
        const Duration(seconds: 120),
      );
    },
  );

  test('lab devices set themselves up, pair, and report messages', () async {
    final parsed = DebugRunRequest.fromExtra(
      'args:--debug-run=messages --debug-name=phone --debug-approve '
      '--debug-serve=5 --debug-group=lab-all --debug-relay=1.2.3.4:7667 '
      '--debug-accept-invite=AAA --debug-accept-invite=BBB '
      '--debug-no-reserve --debug-linger=90 '
      '--debug-carriers=nostr,bogus,tor,email '
      '--debug-reticulum=node.example:4242 '
      '--debug-chatmail=chat.example '
      '--debug-matrix=http://10.0.0.2:8008,lab-a,secret '
      '--debug-only-transport=conestRelay --debug-expect-group=lab-all',
    )!;
    expect(parsed.expectGroup, 'lab-all');
    expect(parsed.onlyTransport, TransportKind.conestRelay);
    // Unknown carriers are left out.
    expect(parsed.carriers, ['nostr', 'tor', 'email']);
    expect(parsed.reticulum, 'node.example:4242');
    expect(parsed.chatmail, 'chat.example');
    expect(parsed.matrix, 'http://10.0.0.2:8008,lab-a,secret');
    expect(parsed.noReserve, isTrue);
    expect(parsed.linger, const Duration(seconds: 90));
    expect(parsed.what, 'messages');
    expect(parsed.name, 'phone');
    expect(parsed.approve, isTrue);
    expect(parsed.serve, const Duration(seconds: 5));
    expect(parsed.group, 'lab-all');
    expect(parsed.relay, '1.2.3.4:7667');
    expect(parsed.invites, ['AAA', 'BBB']);
    // Groups made by the lab are lab-* only.
    expect(
      DebugRunRequest.fromArgs(const [
        '--debug-run=none',
        '--debug-group=Family',
      ])!.group,
      isNull,
    );

    final network = _InProcessIrohNetwork();
    final relay = _FakeRelayClient();
    Future<MessengerController> device() async {
      final controller = await _createController(
        relayClient: relay,
        displayName: 'unused',
        createIdentity: false,
        transportRegistryFactory: network.registry,
        debugBuildId: 'test@abc',
      );
      addTearDown(controller.dispose);
      return controller;
    }

    final phone = await device();
    final laptop = await device();
    var polling = true;
    addTearDown(() => polling = false);
    unawaited(() async {
      while (polling) {
        await Future.wait([
          if (phone.hasIdentity) phone.pollNow(),
          if (laptop.hasIdentity) laptop.pollNow(),
        ]).catchError((_) => const <void>[]);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }());
    final root = Directory.systemTemp.createTempSync('conest_lab_');
    addTearDown(() => root.deleteSync(recursive: true));
    // The phone waits for the others, approving them.
    final phoneRun = runDebugRequest(
      phone,
      const DebugRunRequest(
        what: 'none',
        name: 'phone',
        approve: true,
        // Ends as soon as the laptop paired, not after 30 s.
        serve: Duration(seconds: 30),
        expectContacts: 1,
        // The laptop makes the group; the phone waits to be in it.
        expectGroup: 'lab-all',
        wait: Duration.zero,
        // Paired and talked to with every other transport off.
        onlyTransport: TransportKind.conestRelay,
        relay: 'relay.example:7667',
      ),
      defaultReportPath: () async => '${root.path}/phone.json',
    );
    final inviteFile = File('${root.path}/phone.json.invite');
    for (var i = 0; i < 100 && !inviteFile.existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final started = DateTime.now();
    final laptopPath = await runDebugRequest(
      laptop,
      DebugRunRequest(
        what: 'messages',
        name: 'laptop',
        invites: [inviteFile.readAsStringSync()],
        serve: const Duration(seconds: 30),
        expectContacts: 1,
        group: 'lab-all',
        // Each message waits up to this long for its receipt.
        wait: const Duration(seconds: 3),
        onlyTransport: TransportKind.conestRelay,
        relay: 'relay.example:7667',
      ),
      defaultReportPath: () async => '${root.path}/laptop.json',
    );
    final phoneReport =
        jsonDecode(File(await phoneRun).readAsStringSync()) as Map;
    expect(
      (phoneReport['steps'] as List).firstWhere(
        (step) => step['step'] == 'joined lab-all',
      )['ok'],
      isTrue,
    );
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 25)),
      reason: 'no fixed waits once paired',
    );
    expect(phone.identity!.displayName, 'phone');
    for (final device in [phone, laptop]) {
      final connectivity = device.identity!.connectivity;
      expect(connectivity.lanEnabled, isFalse);
      expect(
        connectivity.policyFor(TransportKind.iroh),
        TransportPolicy.disabled,
      );
      expect(
        connectivity.policyFor(TransportKind.conestRelay),
        TransportPolicy.automatic,
      );
    }
    final report = jsonDecode(File(laptopPath).readAsStringSync()) as Map;
    expect(laptop.contacts.single.canSendOutbound, isTrue);
    // How long pairing and each message took.
    expect((report['pairedAfterMs'] as Map).values.single, isA<int>());
    final timed = [
      for (final step in report['steps'] as List)
        if ((step['step'] as String).startsWith('message ')) step['result'],
    ];
    expect(timed, hasLength(3));
    expect(timed, everyElement(isA<int>()));
    final chats = report['chats'] as List;
    final direct = chats.firstWhere((chat) => chat['contact'] != null) as Map;
    expect(direct['messages'] as List, hasLength(3));
    final group = chats.firstWhere((chat) => chat['group'] == 'lab-all') as Map;
    expect(group['messages'] as List, hasLength(3));
    expect(
      phone
          .messagesFor(laptop.identity!.deviceId)
          .where((message) => message.body.startsWith('lab ')),
      hasLength(3),
    );
  });

  test('lab phase lines parse', () {
    expect(
      LabPhase.parse('p1 messages conestRelay')?.only,
      TransportKind.conestRelay,
    );
    final all = LabPhase.parse('  p2   burst  ')!;
    expect((all.id, all.kind, all.only), ('p2', 'burst', null));
    expect(LabPhase.parse('p3 calls all')?.only, isNull);
    expect(LabPhase.parse('p4 stop')?.kind, 'stop');
    for (final bad in [
      '',
      'p1',
      'p1 nonsense',
      'p1 messages pigeon',
      'p1 serve',
      'p1 none',
      'bad/id messages',
      'p1 messages lan extra',
    ]) {
      expect(LabPhase.parse(bad), isNull, reason: bad);
    }
  });

  test(
    'serving lab devices pair once and switch transports per phase',
    () async {
      final network = _InProcessIrohNetwork();
      final relay = _FakeRelayClient();
      Future<MessengerController> device() async {
        final controller = await _createController(
          relayClient: relay,
          displayName: 'unused',
          createIdentity: false,
          transportRegistryFactory: network.registry,
          debugBuildId: 'test@abc',
        );
        addTearDown(controller.dispose);
        return controller;
      }

      final phone = await device();
      final laptop = await device();
      var polling = true;
      addTearDown(() => polling = false);
      unawaited(() async {
        while (polling) {
          await Future.wait([
            if (phone.hasIdentity) phone.pollNow(),
            if (laptop.hasIdentity) laptop.pollNow(),
          ]).catchError((_) => const <void>[]);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }());
      final root = Directory.systemTemp.createTempSync('conest_serve_');
      addTearDown(() => root.deleteSync(recursive: true));
      final phoneRun = runDebugRequest(
        phone,
        const DebugRunRequest(
          what: 'serve',
          name: 'phone',
          approve: true,
          serve: Duration(seconds: 30),
          expectContacts: 1,
          expectGroup: 'lab-all',
          wait: Duration(seconds: 3),
          linger: Duration(seconds: 20),
          relay: 'relay.example:7667',
        ),
        defaultReportPath: () async => '${root.path}/phone.json',
      );
      final inviteFile = File('${root.path}/phone.json.invite');
      for (var i = 0; i < 100 && !inviteFile.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final laptopRun = runDebugRequest(
        laptop,
        DebugRunRequest(
          what: 'serve',
          name: 'laptop',
          invites: [inviteFile.readAsStringSync()],
          approve: true,
          serve: const Duration(seconds: 30),
          expectContacts: 1,
          group: 'lab-all',
          wait: const Duration(seconds: 3),
          linger: const Duration(seconds: 20),
          relay: 'relay.example:7667',
        ),
        defaultReportPath: () async => '${root.path}/laptop.json',
      );
      // The lab: one line at a time to both, waiting for both reports.
      Future<List<Map>> phase(String line) async {
        final id = line.split(' ').first;
        for (final name in ['phone', 'laptop']) {
          File(
            '${root.path}/$name.json.cmd',
          ).writeAsStringSync('$line\n', mode: FileMode.append);
        }
        final reports = <Map>[];
        if (line.endsWith(' stop')) return reports;
        for (final name in ['phone', 'laptop']) {
          final file = File('${root.path}/$name.json.$id.json');
          for (var i = 0; i < 1200 && !file.existsSync(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          reports.add(jsonDecode(file.readAsStringSync()) as Map);
        }
        return reports;
      }

      List<Map> outbound(Map report) => [
        for (final chat in report['chats'] as List)
          if (chat['contact'] != null)
            for (final message in chat['messages'] as List)
              if (message['outbound'] == true) message as Map,
      ];

      final [phoneOne, laptopOne] = await phase('p1 messages conestRelay');
      final identities = {phone.identity!.deviceId, laptop.identity!.deviceId};
      for (final report in [phoneOne, laptopOne]) {
        expect(report['phase'], 'p1');
        expect(report['onlyTransport'], 'conestRelay');
        final sent = outbound(report);
        expect(sent, hasLength(3));
        expect(
          sent.map((message) => message['route']),
          everyElement('conestRelay'),
          reason: 'everything else is off in this phase',
        );
      }
      expect(phone.identity!.connectivity.lanEnabled, isFalse);
      final [phoneTwo, laptopTwo] = await phase('p2 messages all');
      // Still the same two devices: paired once, not again per phase.
      expect({phone.identity!.deviceId, laptop.identity!.deviceId}, identities);
      for (final report in [phoneTwo, laptopTwo]) {
        expect(report['onlyTransport'], isNull);
        // This phase's messages only, not the first phase's again.
        expect(outbound(report), hasLength(3));
        expect(
          outbound(report).map((message) => message['route']),
          isNot(everyElement('conestRelay')),
        );
      }
      for (final controller in [phone, laptop]) {
        final connectivity = controller.identity!.connectivity;
        expect(connectivity.lanEnabled, isTrue);
        expect(
          connectivity.policyFor(TransportKind.iroh),
          isNot(TransportPolicy.disabled),
        );
        expect(controller.contacts, hasLength(1));
      }
      await phase('p3 messages conestRelay');
      // A line not finished yet (no newline) waits.
      for (final name in ['phone', 'laptop']) {
        File(
          '${root.path}/$name.json.cmd',
        ).writeAsStringSync('p4 stop', mode: FileMode.append);
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(File('${root.path}/phone.json').existsSync(), isFalse);
      for (final name in ['phone', 'laptop']) {
        File(
          '${root.path}/$name.json.cmd',
        ).writeAsStringSync('\n', mode: FileMode.append);
      }
      final whole = jsonDecode(File(await phoneRun).readAsStringSync()) as Map;
      await laptopRun;
      expect(whole['kind'], 'serve');
      expect(
        [
          for (final step in whole['steps'] as List)
            if ((step['step'] as String).startsWith('phase ')) step['step'],
        ],
        [
          'phase p1 on conestRelay',
          'phase p2 on all',
          'phase p3 on conestRelay',
        ],
      );
      expect(File('${root.path}/phone.json.p4.json').existsSync(), isFalse);
      // Every transport back on at the end, after a one-transport phase.
      for (final controller in [phone, laptop]) {
        expect(controller.identity!.connectivity.lanEnabled, isTrue);
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
