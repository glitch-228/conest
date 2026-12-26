part of 'messenger_controller_test.dart';

class _XmppTestHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _XmppTestResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  int get statusCode => 200;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.empty().listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _XmppTestRequest implements HttpClientRequest {
  @override
  final HttpHeaders headers = _XmppTestHeaders();
  @override
  set followRedirects(bool value) {}
  @override
  set contentLength(int value) {}
  @override
  Future<void> addStream(Stream<List<int>> stream) async { await stream.drain<void>(); }
  @override
  Future<HttpClientResponse> close() async => _XmppTestResponse();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _XmppTestHttpClient implements HttpClient {
  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> putUrl(Uri url) async => _XmppTestRequest();
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _XmppTestHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _XmppTestHttpClient();
}

/// The XMPP carrier (M51) inside the controller.
void _xmppControllerTests() {
  group('XMPP carrier', () {
    Future<void> settle(List<MessengerController> controllers) async {
      for (var round = 0; round < 6; round++) {
        for (final controller in controllers) {
          await controller.retryUnacknowledgedMessagesNow();
          await controller.pollNow();
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    Future<MessengerController> person(
      FakeXmppServer server,
      _FakeRelayClient relay,
      String name,
      {PlatformBridge? platformBridge}
    ) async {
      final controller = await _createController(
        relayClient: relay,
        displayName: name,
        platformBridge: platformBridge,
        xmppNetwork: XmppNetwork(
          connector: server.connect,
          webSocketConnector: server.connectWebSocket,
          webSocketLookup: null,
        ),
      );
      addTearDown(controller.dispose);
      return controller;
    }

    Future<void> connected(MessengerController controller) async {
      for (
        var i = 0;
        i < 200 && controller.xmppChannel?.state != XmppCarrierState.connected;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(controller.xmppChannel?.state, XmppCarrierState.connected);
    }

    test('two contacts talk through their XMPP accounts', () async {
      final server = FakeXmppServer();
      server
        ..addAccount('alice', 'pa')
        ..addAccount('bob', 'pb');
      final relay = _FakeRelayClient();
      final alice = await person(server, relay, 'Alice');
      final bob = await person(server, relay, 'Bob');
      await _pairControllers(alice, bob);
      expect(
        await alice.enableXmppCarrier(jid: 'Alice@xmpp.test', password: 'pa'),
        'alice@xmpp.test',
      );
      await bob.enableXmppCarrier(jid: 'bob@xmpp.test', password: 'pb');
      await connected(alice);
      await connected(bob);
      for (
        var round = 0;
        round < 20 &&
            bob.contacts.single.carrierAddress(TransportKind.xmpp) == null;
        round++
      ) {
        await settle([alice, bob]);
      }
      final aliceAddress = alice.xmppChannel!.localAddress!;
      expect(aliceAddress, startsWith('alice@xmpp.test|conest-'));
      expect(
        bob.contacts.single.carrierAddress(TransportKind.xmpp),
        aliceAddress,
      );
      // The resource is the one saved with the account.
      expect(
        server.boundResources,
        contains('alice@xmpp.test/${alice.xmppCarrierConfig!.resource}'),
      );

      relay.shouldFailStore = (_, _, _, _, _) => true;
      await bob.sendMessage(contact: bob.contacts.single, body: 'by xmpp');
      final bobId = bob.identity!.deviceId;
      for (
        var round = 0;
        round < 50 && !alice.messagesFor(bobId).any((m) => m.body == 'by xmpp');
        round++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final received = alice
          .messagesFor(bobId)
          .singleWhere((m) => m.body == 'by xmpp');
      expect(received.route, MessageRoute.xmppCarrier);

      relay.shouldFailStore = null;
      await alice.disableXmppCarrier();
      expect(alice.xmppCarrierConfig, isNull);
      for (
        var round = 0;
        round < 10 &&
            bob.contacts.single.carrierAddress(TransportKind.xmpp) != null;
        round++
      ) {
        await settle([alice, bob]);
      }
      expect(bob.contacts.single.carrierAddress(TransportKind.xmpp), isNull);
    });

    test('a held XMPP setup cannot undo an explicit removal', () async {
      final server = FakeXmppServer()..captchaAnswer = 'abc';
      final alice = await person(server, _FakeRelayClient(), 'Alice');
      final asked = Completer<void>();
      final answer = Completer<String?>();
      final setup = alice.enableXmppCarrier(
        servers: ['xmpp.test'],
        captchaSolver: (_) { asked.complete(); return answer.future; },
      );
      await asked.future;
      await alice.disableXmppCarrier();
      answer.complete('abc');
      expect(await setup, isNull);
      expect(server.captchaAnswers.length, 0);
      expect(server.passwords.length, 0);
      expect(alice.xmppCarrierConfig, isNull);
      expect(alice.xmppChannel, isNull);
    });

    test('a held XMPP setup cannot cross an identity reset', () async {
      final server = FakeXmppServer()..captchaAnswer = 'abc';
      final alice = await person(server, _FakeRelayClient(), 'Alice');
      final asked = Completer<void>();
      final answer = Completer<String?>();
      final setup = alice.enableXmppCarrier(
        servers: ['xmpp.test'],
        captchaSolver: (_) { asked.complete(); return answer.future; },
      );
      await asked.future;
      await alice.resetIdentity();
      answer.complete('abc');
      expect(await setup, isNull);
      expect(server.captchaAnswers.length, 0);
      expect(server.passwords.length, 0);
      expect(alice.xmppCarrierConfig, isNull);
      expect(alice.xmppChannel, isNull);
    });

    for (final change in ['ask first', 'pause and resume', 'profile reset']) {
      test(
        'automatic XMPP checks $change before submitting the form',
        () async {
          final server = FakeXmppServer()..captchaAnswer = 'abc';
          final alice = await person(server, _FakeRelayClient(), 'Alice');
          final asked = Completer<void>();
          final answer = Completer<String?>();
          final setup = alice.enableXmppCarrier(
            servers: ['xmpp.test'],
            automaticSetup: true,
            captchaSolver: (_) {
              asked.complete();
              return answer.future;
            },
          );
          await asked.future.timeout(const Duration(seconds: 5));
          try {
            switch (change) {
              case 'ask first':
                final prefs = alice.identity!.connectivity;
                await alice.updateGlobalConnectivity(
                  prefs.copyWith(
                    transportPolicies: {
                      ...prefs.transportPolicies,
                      TransportKind.xmpp: TransportPolicy.askBeforeUse,
                    },
                  ),
                );
              case 'pause and resume':
                await alice.setCarrierPaused(TransportKind.xmpp, true);
                await alice.setCarrierPaused(TransportKind.xmpp, false);
              case 'profile reset':
                await alice.resetIdentity();
            }
          } finally {
            answer.complete('abc');
          }
          expect(await setup, isNull);
          expect(server.captchaAnswers.length, 0);
          expect(server.passwords.length, 0);
          expect(alice.xmppCarrierConfig, isNull);
          expect(alice.xmppChannel, isNull);
        },
      );
    }

    test(
      'automatic XMPP allows a fresh setup while a retired form is held',
      () async {
        final server = FakeXmppServer()..captchaAnswer = 'abc';
        final alice = await person(server, _FakeRelayClient(), 'Alice');
        final asked = Completer<void>();
        final answer = Completer<String?>();
        final first = alice.enableXmppCarrier(
          servers: ['xmpp.test'],
          automaticSetup: true,
          captchaSolver: (_) {
            asked.complete();
            return answer.future;
          },
        );
        await asked.future.timeout(const Duration(seconds: 5));
        await alice.disableXmppCarrier();
        final askedAgain = Completer<void>();
        final retryAnswer = Completer<String?>();
        final retry = alice.enableXmppCarrier(
          servers: ['xmpp.test'],
          automaticSetup: true,
          captchaSolver: (_) {
            askedAgain.complete();
            return retryAnswer.future;
          },
        );
        try {
          await Future.any([
            askedAgain.future,
            retry,
          ]).timeout(const Duration(seconds: 5));
        } finally {
          answer.complete('abc');
        }
        expect(await first, isNull);
        await expectLater(
          alice.enableXmppCarrier(servers: ['xmpp.test']),
          throwsStateError,
        );
        retryAnswer.complete('abc');
        expect(await retry, isNotNull);
        expect(server.captchaAnswers.length, 1);
        expect(server.passwords.length, 1);
      },
    );

    test(
      'guided XMPP retry can replace a removed route after user confirmation',
      () async {
        final server = FakeXmppServer()..captchaAnswer = 'abc';
        final alice = await _createController(
          relayClient: _FakeRelayClient(),
          displayName: 'Alice',
          xmppNetwork: XmppNetwork(
            connector: server.connect,
            webSocketConnector: server.connectWebSocket,
            webSocketLookup: null,
            serverList: () async => const [XmppServerEntry('xmpp.test')],
          ),
        );
        addTearDown(alice.dispose);
        final setup = ConnectionSetup.forProfile(alice);
        var prompts = 0;
        Future<void> start() async {
          setup.start(
            [TransportKind.xmpp],
            background: false,
            solve: (_) async {
              prompts++;
              return prompts == 1 ? null : 'abc';
            },
          );
          await _waitForIroh(() => !setup.busy);
        }

        await start();
        expect(setup.states[TransportKind.xmpp], SetupResult.needsInput);
        expect(server.passwords.length, 0);
        await start();
        expect(setup.states[TransportKind.xmpp], SetupResult.configured);
        expect(server.passwords.length, 1);
        await start();
        expect(prompts, 2);
        await alice.disableXmppCarrier();
        expect(alice.xmppCarrierConfig, isNull);
        // A fresh user request is required. No recreation on removal.
        expect(setup.states[TransportKind.xmpp], SetupResult.needsInput);
        setup.start(
          [TransportKind.xmpp],
          background: true,
          solve: (_) async {
            prompts++;
            return 'abc';
          },
        );
        await _waitForIroh(() => !setup.busy);
        expect(prompts, 2);
        expect(alice.xmppCarrierConfig, isNull);
        await start();
        expect(prompts, 3);
        expect(alice.xmppCarrierConfig, isNotNull);
        expect(server.passwords.length, 2);
      },
    );

    test(
      'an interrupted XMPP login stops waiting for a retired profile',
      () async {
        final server = FakeXmppServer()..addAccount('alice', 'pa');
        final started = Completer<void>();
        final released = Completer<void>();
        final alice = await _createController(
          relayClient: _FakeRelayClient(),
          displayName: 'Alice',
          xmppNetwork: XmppNetwork(
            connector: (host, port, {required tls, alpn}) async {
              if (!started.isCompleted) started.complete();
              await released.future;
              return server.connect(host, port, tls: tls, alpn: alpn);
            },
            webSocketConnector: server.connectWebSocket,
            webSocketLookup: null,
          ),
        );
        addTearDown(alice.dispose);
        final setup = alice.enableXmppCarrier(
          jid: 'alice@xmpp.test',
          password: 'pa',
        );
        await started.future.timeout(const Duration(seconds: 5));
        try {
          await alice.resetIdentity();
          expect(await setup.timeout(const Duration(seconds: 5)), isNull);
        } finally {
          released.complete();
        }
        expect(server.online, isEmpty);
        expect(alice.xmppCarrierConfig, isNull);
        expect(alice.xmppChannel, isNull);
      },
    );

    test('a queued XMPP check cannot recreate a removed account', () async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final gate = Completer<void>();
      final nostr = FakeNostrRelays()..relay(nostrRelayCandidates.first);
      final alice = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Alice',
        mailConnector: (host, port, {required bool tls}) async {
          await gate.future;
          throw const SocketException('No test route');
        },
        nostrConnector: (uri) async {
          await gate.future;
          return nostr.connect(uri);
        },
        xmppNetwork: XmppNetwork(
          connector: server.connect,
          webSocketConnector: server.connectWebSocket,
          webSocketLookup: null,
          serverList: () async => const [XmppServerEntry('xmpp.test')],
        ),
      );
      addTearDown(alice.dispose);
      await alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa');
      final setup = ConnectionSetup.forProfile(alice);
      setup.start(
        [TransportKind.nostr, TransportKind.deltaChat, TransportKind.xmpp],
        background: true,
        solve: (_) async => null,
      );
      try {
        expect(setup.states[TransportKind.xmpp], SetupResult.pending);
        await alice.disableXmppCarrier();
      } finally {
        gate.complete();
      }
      await _waitForIroh(() => !setup.busy);
      expect(setup.states[TransportKind.xmpp], SetupResult.needsInput);
      expect(alice.xmppCarrierConfig, isNull);
      expect(server.passwords.length, 1);
    });

    test('a held XMPP removal cannot erase a newer account', () async {
      final server = FakeXmppServer()
        ..addAccount('alice', 'pa')
        ..addAccount('other', 'pb');
      final alice = await person(server, _FakeRelayClient(), 'Alice');
      expect(await alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa'), 'alice@xmpp.test');
      final channel = _HeldCarrierStop();
      final carrier = CarrierTransportAdapter(kind: TransportKind.xmpp,
          sealer: alice.carrierSealer, framing: CarrierFraming.nostr)
        ..attach(channel);
      await alice.registerCarrierTransport(carrier, advertise: false);
      final removing = alice.disableXmppCarrier();
      await channel.stopEntered.future;
      final replacing = alice.enableXmppCarrier(jid: 'other@xmpp.test', password: 'pb');
      await alice.registerCarrierTransport(carrier, advertise: false);
      channel.firstStop.complete();
      await removing;
      expect(await replacing, 'other@xmpp.test');
      expect(alice.xmppCarrierConfig?.jid, 'other@xmpp.test');
    });

    test('a held XMPP save cannot detach a newer registration', () async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final vault = _DelayedVaultStore();
      final alice = await _createController(
        relayClient: _FakeRelayClient(), displayName: 'Alice', vaultStore: vault,
        xmppNetwork: XmppNetwork(connector: server.connect,
          webSocketConnector: server.connectWebSocket, webSocketLookup: null),
      );
      addTearDown(alice.dispose);
      await alice.flushPendingChanges();
      vault.writeStarted = Completer<void>();
      final release = vault.releaseWrite = Completer<void>();
      final setup = alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa');
      await vault.writeStarted!.future;
      final replacement = CarrierTransportAdapter(kind: TransportKind.xmpp,
          sealer: alice.carrierSealer, framing: CarrierFraming.nostr)
        ..attach(_FakeCarrierChannel(_FakeCarrierNetwork(), 'replacement'));
      await alice.registerCarrierTransport(replacement, advertise: false);
      release.complete();
      expect(await setup, isNull);
      expect(alice.carrierTransport(TransportKind.xmpp), same(replacement));
    });

    test('an XMPP setup still reports a vault save failure', () async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final vault = _FailingVaultStore();
      final alice = await _createController(
        relayClient: _FakeRelayClient(), displayName: 'Alice', vaultStore: vault,
        xmppNetwork: XmppNetwork(connector: server.connect,
          webSocketConnector: server.connectWebSocket, webSocketLookup: null),
      );
      addTearDown(alice.dispose);
      await alice.flushPendingChanges();
      vault.failNextSave = true;
      await expectLater(alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa'),
          throwsA(isA<FileSystemException>()));
    });

    test('only one XMPP set-up runs at a time', () async {
      final server = FakeXmppServer()..captchaAnswer = 'abc';
      final relay = _FakeRelayClient();
      final alice = await person(server, relay, 'Alice');
      final asked = Completer<void>();
      final answer = Completer<String?>();
      final first = alice.enableXmppCarrier(
        servers: ['xmpp.test'],
        captchaSolver: (_) {
          asked.complete();
          return answer.future;
        },
      );
      await asked.future;
      await expectLater(
        alice.enableXmppCarrier(servers: ['xmpp.test']),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already being set up'),
          ),
        ),
      );
      answer.complete('abc');
      await first;
      expect(alice.xmppCarrierConfig, isNotNull);
      await alice.disableXmppCarrier();
    });

    test('a mutual add works over XMPP alone', () async {
      final server = FakeXmppServer();
      final relay = _FakeRelayClient();
      final alice = await person(server, relay, 'Alice');
      final bob = await person(server, relay, 'Bob');
      // Accounts Conest creates itself.
      await alice.enableXmppCarrier(servers: ['xmpp.test']);
      await bob.enableXmppCarrier(servers: ['xmpp.test']);
      expect(alice.xmppCarrierConfig!.created, isTrue);
      await connected(alice);
      await connected(bob);
      relay.shouldFailStore = (_, _, _, _, _) => true;
      final aliceInvite = await alice.buildInvite();
      final bobInvite = await bob.buildInvite();
      // The invite carries the XMPP address as a signed hint.
      expect(
        aliceInvite.carrierHints[TransportKind.xmpp],
        alice.xmppChannel!.localAddress,
      );
      await alice.addContactFromInvite(
        alias: 'Bob',
        payload: bobInvite.encodePayload(),
        codephrase: '',
      );
      await bob.addContactFromInvite(
        alias: 'Alice',
        payload: aliceInvite.encodePayload(),
        codephrase: '',
      );
      for (
        var round = 0;
        round < 15 &&
            (alice.contacts.single.pairingState !=
                    ContactPairingState.accepted ||
                bob.contacts.single.pairingState !=
                    ContactPairingState.accepted);
        round++
      ) {
        await settle([alice, bob]);
        await alice.retryContactPairingNow(bob.identity!.deviceId);
        await bob.retryContactPairingNow(alice.identity!.deviceId);
      }
      expect(alice.contacts.single.pairingState, ContactPairingState.accepted);
      expect(bob.contacts.single.pairingState, ContactPairingState.accepted);
      // Only XMPP carried it.
      expect(
        server.received.where(
          (stanza) => stanza.child('conest', XmppNs.conestCarrier) != null,
        ),
        isNotEmpty,
      );
    });

    test('with Online off no XMPP server is contacted', () async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final relay = _FakeRelayClient();
      final alice = await person(server, relay, 'Alice');
      await alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa');
      await connected(alice);
      await alice.updateGlobalConnectivity(
        alice.identity!.connectivity.copyWith(onlineEnabled: false),
      );
      for (var i = 0; i < 50 && server.online.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(server.online, isEmpty);
      final before = server.connections.length;
      await expectLater(
        alice.enableXmppCarrier(servers: ['xmpp.test']),
        throwsStateError,
      );
      final checks = await alice.checkInternetTransports(
        xmppCandidates: ['xmpp.test'],
        nostrCandidates: const [],
        chatmailCandidates: const [],
        timeout: const Duration(milliseconds: 200),
      );
      expect(
        checks.singleWhere((check) => check.kind == TransportKind.xmpp).state,
        InternetTransportState.needsSetup,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.connections.length, before);
    });

    test('a wrong password is refused at setup', () async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final alice = await person(server, _FakeRelayClient(), 'Alice');
      await expectLater(
        alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'nope'),
        throwsStateError,
      );
      expect(alice.xmppCarrierConfig, isNull);
    });
    testWidgets('a replaced XMPP panel keeps its new password draft', (tester) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      final entered = Completer<void>();
      final release = Completer<void>();
      final alice = (await tester.runAsync(() => _createController(
        relayClient: _FakeRelayClient(), displayName: 'Alice',
        xmppNetwork: XmppNetwork(
          connector: (host, port, {required tls, alpn}) async {
            if (!entered.isCompleted) entered.complete();
            await release.future;
            throw StateError('test connection ended');
          },
          webSocketConnector: server.connectWebSocket,
          webSocketLookup: null,
        ),
      )))!;
      final bob = (await tester.runAsync(() => person(server, _FakeRelayClient(), 'Bob')))!;
      Widget panel(MessengerController controller) => MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: XmppCarrierPanel(controller: controller))),
      );
      await tester.pumpWidget(panel(alice));
      await tester.tap(find.byKey(const ValueKey('xmpp-own-account')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('xmpp-jid-field')), 'alice@xmpp.test');
      await tester.enterText(find.byKey(const ValueKey('xmpp-password-field')), 'pa');
      await tester.tap(find.byKey(const ValueKey('xmpp-carrier-switch')));
      await tester.pump();
      await tester.runAsync(() => entered.future);
      await tester.pumpWidget(panel(bob));
      await tester.tap(find.byKey(const ValueKey('xmpp-own-account')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('xmpp-password-field')), 'new-draft');
      await tester.runAsync(alice.disableXmppCarrier);
      release.complete();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 46));
      await tester.pump(const Duration(seconds: 60));
      final field = tester.widget<TextField>(find.byKey(const ValueKey('xmpp-password-field')));
      expect(field.controller!.text, 'new-draft');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async { alice.dispose(); });
      await tester.pump(const Duration(seconds: 5));
    });
    testWidgets('Settings shows the XMPP account and its state', (
      tester,
    ) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa');
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice');
        await alice.enableXmppCarrier(jid: 'alice@xmpp.test', password: 'pa');
        await connected(alice);
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: XmppCarrierPanel(controller: alice),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('alice@xmpp.test'), findsOneWidget);
      expect(find.textContaining('Your own account'), findsOneWidget);
      // Changing the account offers the user's own account, filled in.
      await tester.tap(find.byKey(const ValueKey('xmpp-change-account')));
      await tester.pump();
      expect(find.byKey(const ValueKey('xmpp-jid-field')), findsOneWidget);
      expect(find.byKey(const ValueKey('xmpp-server-field')), findsNothing);
      await tester.runAsync(alice.disableXmppCarrier);
    });
    test('XMPP chats run beside Conest and alone in XMPP-only mode', () async {
      final server = FakeXmppServer()
        ..addAccount('alice', 'pa')
        ..addAccount('bob', 'pb');
      final alice = await person(server, _FakeRelayClient(), 'Alice');
      await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
      expect(alice.xmppClientConfig!.jid, 'alice@xmpp.test');
      for (
        var i = 0;
        i < 200 && !(alice.xmppChatClient?.connected ?? false);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(alice.xmppChatClient!.connected, isTrue);
      // Bob writes from another client.
      server.inject(
        XmppElement(
          'message',
          attributes: {
            'from': 'bob@xmpp.test/x',
            'to': 'alice@xmpp.test/${alice.xmppClientConfig!.resource}',
            'type': 'chat',
            'id': 'b1',
          },
          children: [XmppElement('body', text: 'hi Alice')],
        ),
      );
      for (
        var i = 0;
        i < 100 && alice.xmppChats.chats['bob@xmpp.test'] == null;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(alice.xmppChats.chats['bob@xmpp.test']!.request, isTrue);
      expect(
        networkChatSources(
          alice,
          ConestPalette(brightness: Brightness.dark),
        ).singleWhere((source) => source.id == 'xmpp').chats().single.title,
        'bob@xmpp.test',
      );

      // XMPP only: Conest sleeps, the chats go on.
      await alice.setAppMode(AppMode.xmppOnly);
      expect(alice.conestActive, isFalse);
      expect(alice.xmppChatClient, isNotNull);
      await alice.setAppMode(AppMode.conest);
      expect(alice.conestActive, isTrue);

      // Online off: the chats disconnect.
      await alice.updateGlobalConnectivity(
        alice.identity!.connectivity.copyWith(onlineEnabled: false),
      );
      expect(alice.xmppChatClient, isNull);
      for (var i = 0; i < 50 && server.online.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(server.online, isEmpty);
      // The chats are kept.
      expect(alice.xmppChats.chats, contains('bob@xmpp.test'));
    });

    testWidgets('an XMPP chat sends, and a request waits for accepting', (
      tester,
    ) async {
      final server = FakeXmppServer()
        ..addAccount('alice', 'pa')
        ..addAccount('bob', 'pb');
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice');
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (
          var i = 0;
          i < 200 && !(alice.xmppChatClient?.connected ?? false);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        server.inject(
          XmppElement(
            'message',
            attributes: {
              'from': 'bob@xmpp.test/x',
              'to': 'alice@xmpp.test/${alice.xmppClientConfig!.resource}',
              'type': 'chat',
              'id': 'b1',
            },
            children: [XmppElement('body', text: 'hi Alice')],
          ),
        );
        for (
          var i = 0;
          i < 100 && alice.xmppChats.chats['bob@xmpp.test'] == null;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: XmppChatScreen(controller: alice, jid: 'bob@xmpp.test'),
        ),
      );
      await tester.pump();
      expect(find.text('hi Alice'), findsOneWidget);
      expect(find.byKey(const ValueKey('xmpp-request-banner')), findsOneWidget);
      // No composer before accepting.
      expect(find.byKey(const ValueKey('xmpp-composer')), findsNothing);
      expect(find.textContaining('encrypted if the contact'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('xmpp-request-accept')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('xmpp-composer')),
        'hey',
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('xmpp-send')));
        for (
          var i = 0;
          i < 100 && !server.received.any((e) => e.childText('body') == 'hey');
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pump();
      expect(server.received.any((e) => e.childText('body') == 'hey'), isTrue);
      expect(
        find.descendant(of: find.byType(ListView), matching: find.text('hey')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(alice.disableXmppChats);
      await tester.pump(const Duration(seconds: 1));
    });
    testWidgets('XMPP read follows visible current chat and retires on replacement', (tester) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa')..addAccount('bob', 'pb');
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice');
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (var i = 0; i < 200 && !(alice.xmppChatClient?.connected ?? false); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(alice.xmppChatClient!.connected, isTrue);
        alice.xmppChatClient!.startChat('bob@xmpp.test');
      });
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Navigator(onGenerateRoute: (_) => MaterialPageRoute<void>(
          builder: (_) => XmppChatScreen(controller: alice, jid: 'bob@xmpp.test'),
        )),
      ));
      await tester.pumpAndSettle();
      Future<void> inject(int from, int through) async {
        final received = Completer<void>();
        final previous = alice.xmppChats.chats['bob@xmpp.test']!.messages.length;
        void listener() {
          if ((alice.xmppChats.chats['bob@xmpp.test']?.messages.length ?? 0) >= previous + through - from + 1 && !received.isCompleted) received.complete();
        }
        alice.addListener(listener);
        try {
          await tester.runAsync(() async {
            for (var id = from; id <= through; id++) {
              server.inject(XmppElement('message', attributes: {
                'from': 'bob@xmpp.test/x', 'to': 'alice@xmpp.test',
                'type': 'chat', 'id': 'covered-$id',
              }, children: [XmppElement('body', text: 'message $id')]));
            }
            await Future<void>.delayed(Duration.zero);
          });
          await tester.pump(const Duration(seconds: 1));
          await tester.runAsync(() => received.future.timeout(const Duration(seconds: 5)));
          await tester.pumpAndSettle();
        } finally {
          alice.removeListener(listener);
        }
      }
      int unread() => alice.xmppChats.chats['bob@xmpp.test']!.unread;
      int markers() => server.received.where((e) => e.child('displayed', XmppNs.markers) != null).length;
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Cover'))));
      await tester.pumpAndSettle();
      await inject(1, 1);
      expect(unread(), 1);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(unread(), 0);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      final initialMarkers = markers();
      expect(initialMarkers, 1);
      alice.notifyListeners();
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(markers(), initialMarkers);
      navigator.currentState!.push(DialogRoute<void>(context: navigator.currentContext!, builder: (_) => const AlertDialog(content: Text('Dialog'))));
      await tester.pumpAndSettle();
      await inject(2, 2);
      expect(unread(), 1);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(unread(), 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await inject(3, 3);
      expect(unread(), 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(unread(), 0);
      await inject(4, 23);
      expect(unread(), 0);
      final scroll = tester.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)));
      scroll.position.jumpTo(300);
      await tester.pumpAndSettle();
      await inject(24, 24);
      expect(unread(), 1);
      scroll.position.jumpTo(0);
      await tester.pumpAndSettle();
      expect(unread(), 0);
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Cover again'))));
      await tester.pumpAndSettle();
      final oldClient = alice.xmppChatClient;
      await tester.runAsync(() async {
        await alice.disableXmppChats();
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (var i = 0; i < 200 && !(alice.xmppChatClient?.connected ?? false); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      expect(identical(oldClient, alice.xmppChatClient), isFalse);
      await inject(25, 25);
      expect(unread(), 1);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(unread(), 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(alice.disableXmppChats);
    });
    testWidgets('a reused XMPP screen does not carry a private draft to another chat', (tester) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa')..addAccount('bob', 'pb')..addAccount('carol', 'pc');
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice');
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (var i = 0; i < 200 && !(alice.xmppChatClient?.connected ?? false); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        alice.xmppChatClient!.startChat('bob@xmpp.test');
        alice.xmppChatClient!.startChat('carol@xmpp.test');
      });
      final chat = ValueNotifier<String>('bob@xmpp.test');
      addTearDown(chat.dispose);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ValueListenableBuilder<String>(valueListenable: chat,
          builder: (_, jid, _) => XmppChatScreen(controller: alice, jid: jid)),
      ));
      await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), 'private for Bob');
      chat.value = 'carol@xmpp.test';
      await tester.pump();
      expect(find.text('private for Bob'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), 'for Carol');
      expect(find.text('for Carol'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(alice.disableXmppChats);
      await tester.pump(const Duration(seconds: 1));
    });
    testWidgets('a held XMPP picker cannot send to a replacement chat', (tester) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa')..addAccount('bob', 'pb')..addAccount('carol', 'pc');
      final bridge = _RecordingPlatformBridge();
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice', platformBridge: bridge);
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (var i = 0; i < 200 && !(alice.xmppChatClient?.canSendFiles ?? false); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        alice.xmppChatClient!.startChat('bob@xmpp.test');
        alice.xmppChatClient!.startChat('carol@xmpp.test');
      });
      expect(alice.xmppChatClient!.canSendFiles, isTrue);
      final pending = Completer<Object?>();
      const channel = MethodChannel('miguelruivo.flutter.plugins.filepicker');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) => pending.future);
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      final chat = ValueNotifier<String>('bob@xmpp.test');
      addTearDown(chat.dispose);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ValueListenableBuilder<String>(valueListenable: chat,
          builder: (_, jid, _) => XmppChatScreen(controller: alice, jid: jid)),
      ));
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pump();
      expect(tester.widget<IconButton>(find.byKey(const ValueKey('xmpp-send'))).onPressed, isNull);
      chat.value = 'carol@xmpp.test';
      await tester.pump();
      pending.complete([{'name': 'example.txt', 'path': '/tmp/nonexistent-xmpp-picker-example.txt', 'size': 1}]);
      for (var i = 0; i < 50 && find.byType(SnackBar).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(server.uploads, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
      final directory = Directory.systemTemp.createTempSync('xmpp-picker-test-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final file = File('${directory.path}/example.txt');
      file.writeAsStringSync('synthetic');
      final oldHttp = HttpOverrides.current;
      HttpOverrides.global = _XmppTestHttpOverrides();
      addTearDown(() => HttpOverrides.global = oldHttp);
      final allowed = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) => allowed.future);
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pump();
      allowed.complete([{'name': 'example.txt', 'path': file.path, 'size': 9}]);
      for (var i = 0; i < 100 && server.uploads.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(server.uploads.length, 1);
      for (var i = 0; i < 100 && tester.widget<IconButton>(find.byKey(const ValueKey('xmpp-send'))).onPressed == null; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(alice.xmppChats.chats['carol@xmpp.test']!.messages.any((m) => m.outgoing && m.fileUrl != null), isTrue);
      final chip = tester.widget<ActionChip>(find.byType(ActionChip).first);
      chip.onPressed!();
      expect(bridge.opened.length, 1);
      chat.value = 'bob@xmpp.test';
      await tester.pump();
      chip.onPressed!();
      expect(bridge.opened.length, 1);
      chat.value = 'carol@xmpp.test';
      await tester.pump();
      final fileMessage = alice.xmppChats.chats['carol@xmpp.test']!.messages.firstWhere((m) => m.fileUrl != null);
      await tester.runAsync(() => alice.xmppChatClient!.retract('carol@xmpp.test', fileMessage.id));
      chip.onPressed!();
      expect(bridge.opened.length, 1);
      final damaged = File('${directory.path}/damaged.jpg');
      damaged.writeAsBytesSync([0xff, 0xd8, 0xff, 0xe1]);
      final consent = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) => consent.future);
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pump();
      consent.complete([{'name': 'damaged.jpg', 'path': damaged.path, 'size': 4}]);
      for (var i = 0; i < 100 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(AlertDialog), findsOneWidget);
      chat.value = 'bob@xmpp.test';
      await tester.pump();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();
      expect(server.uploads.length, 1);
      final next = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) => next.future);
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pump();
      next.complete([{'name': 'example.txt', 'path': '/tmp/nonexistent-xmpp-picker-example.txt', 'size': 1}]);
      for (var i = 0; i < 50 && find.byType(SnackBar).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('nonexistent-xmpp-picker-example'), findsNothing);
      final cancelled = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (_) => cancelled.future);
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pump();
      cancelled.complete(null);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(find.byKey(const ValueKey('xmpp-send'))).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(alice.disableXmppChats);
      await tester.pump(const Duration(seconds: 1));
    });
    testWidgets('a held XMPP send preserves newer and replacement drafts', (tester) async {
      final server = FakeXmppServer()..addAccount('alice', 'pa')..addAccount('bob', 'pb')..addAccount('carol', 'pc');
      late MessengerController alice;
      await tester.runAsync(() async {
        alice = await person(server, _FakeRelayClient(), 'Alice');
        await alice.enableXmppChats(jid: 'alice@xmpp.test', password: 'pa');
        for (var i = 0; i < 200 && !(alice.xmppChatClient?.connected ?? false); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        alice.xmppChatClient!.startChat('bob@xmpp.test');
        alice.xmppChatClient!.setEncryption('bob@xmpp.test', XmppChatEncryption.off);
        alice.xmppChatClient!.startChat('carol@xmpp.test');
      });
      final chat = ValueNotifier<String>('bob@xmpp.test');
      addTearDown(chat.dispose);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ValueListenableBuilder<String>(valueListenable: chat,
          builder: (_, jid, _) => XmppChatScreen(controller: alice, jid: jid)),
      ));
      Future<void> startHeld(String text) async {
        server.answerAcks = false;
        final entered = Completer<void>();
        server.onReceived = (stanza) {
          if (stanza.childText('body') == text && !entered.isCompleted) entered.complete();
        };
        await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), text);
        await tester.tap(find.byKey(const ValueKey('xmpp-send')));
        await tester.pump();
        for (var i = 0; i < 100 && !entered.isCompleted; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(entered.isCompleted, isTrue);
        server.onReceived = null;
        expect(alice.xmppChats.chats['bob@xmpp.test']!.messages.any((m) => m.outgoing && m.text == text), isTrue);
      }
      Future<void> acknowledge() async {
        server.answerAcks = true;
        await tester.runAsync(() async {
          await alice.xmppChatClient!.session.send(XmppElement('presence'));
          await Future<void>.delayed(Duration.zero);
        });
        await tester.pumpAndSettle();
      }
      await startHeld('first message');
      await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), 'newer draft');
      await acknowledge();
      expect(find.text('newer draft'), findsOneWidget);
      await tester.longPress(find.text('first message').first);
      await tester.pumpAndSettle();
      chat.value = 'carol@xmpp.test';
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('xmpp-message-edit')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('xmpp-composer'))).controller!.text, isEmpty);
      chat.value = 'bob@xmpp.test';
      await tester.pump();
      await tester.longPress(find.text('first message').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('xmpp-message-edit')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), 'corrected message');
      await tester.tap(find.byKey(const ValueKey('xmpp-send')));
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 20));
        final field = tester.widget<TextField>(find.byKey(const ValueKey('xmpp-composer')));
        if (field.controller!.text.isEmpty) break;
      }
      expect(tester.widget<TextField>(find.byKey(const ValueKey('xmpp-composer'))).controller!.text, isEmpty);
      await startHeld('second message');
      chat.value = 'carol@xmpp.test';
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('xmpp-composer')), 'Carol draft');
      await acknowledge();
      expect(find.text('Carol draft'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(alice.disableXmppChats);
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
