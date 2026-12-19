part of 'messenger_controller_test.dart';

class _ReadCountList<T> extends ListBase<T> {
  _ReadCountList(this.items);
  final List<T> items;
  int reads = 0;
  @override
  int get length => items.length;
  @override
  set length(int value) => items.length = value;
  @override
  T operator [](int index) {
    reads++;
    return items[index];
  }

  @override
  void operator []=(int index, T value) => items[index] = value;
}

void _registerContactScaling() {
  const heartbeats = bool.fromEnvironment('CONTACT_HEARTBEATS');
  const profile = bool.fromEnvironment('CONTACT_SCALING');
  for (final n
      in profile
          ? [
              10,
              100,
              500,
              if (!heartbeats) ...[1000, 2000],
            ]
          : [100]) {
    testWidgets('Courier first frame limits contact scans n=$n', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final theme = app.ConestThemeController.memory();
      final updates = _createUpdateService();
      addTearDown(theme.dispose);
      addTearDown(updates.dispose);
      final now = DateTime.utc(2026, 1, 1);
      final relay = _FakeRelayClient();
      late _MemoryVaultStore vault;
      await tester.runAsync(() async {
        vault = _MemoryVaultStore();
        final owner = await _createController(
          relayClient: relay,
          displayName: 'Owner',
          vaultStore: vault,
          nowProvider: () => now,
        );
        await owner.flushPendingChanges();
        owner.dispose();
      });
      final contacts = List.generate(
        n,
        (i) => ContactRecord(
          accountId: 'a$i',
          deviceId: 'd$i',
          alias: 'Peer $i',
          displayName: 'Peer $i',
          bio: '',
          relayCapable: false,
          publicKeyBase64: _bobInvite().publicKeyBase64,
          routeHints: const [],
          safetyNumber: '',
          trustedAt: now,
        ),
      );
      final conversations = _ReadCountList(
        List.generate(
          n,
          (i) => ConversationRecord(
            id: 'c$i',
            kind: ConversationKind.direct,
            peerDeviceId: 'd$i',
            messages: [
              ChatMessage(
                id: 'm$i',
                conversationId: 'c$i',
                senderDeviceId: 'd$i',
                recipientDeviceId: vault._snapshot.identity!.deviceId,
                body: 'Preview $i',
                outbound: false,
                state: DeliveryState.delivered,
                createdAt: now.subtract(Duration(seconds: i)),
              ),
            ],
          ),
        ),
      );
      final records = _ReadCountList(
        List.generate(
          n,
          (i) => ContactReachabilityRecord(
            deviceId: 'd$i',
            lastAnySignalAt: now,
            lastHeartbeatAttemptAt: heartbeats ? null : now,
          ),
        ),
      );
      final base = vault._snapshot.copyWith(
        contacts: contacts,
        conversations: conversations,
        reachabilityRecords: records,
      );
      for (
        var trial = 0;
        trial < (profile ? (heartbeats ? 4 : 12) : 1);
        trial++
      ) {
        vault._snapshot = base;
        late MessengerController controller;
        final clock = Stopwatch()..start();
        await tester.runAsync(() async {
          controller = await _createController(
            relayClient: relay,
            displayName: 'Owner',
            vaultStore: vault,
            createIdentity: false,
            nowProvider: () => now,
          );
        });
        final init = clock.elapsedMicroseconds;
        expect(
          controller.statusMessage,
          isNot(startsWith('Vault unlock failed')),
        );
        conversations.reads = records.reads = 0;
        clock.reset();
        await tester.pumpWidget(
          MaterialApp(
            home: app.HomeScreen(
              controller: controller,
              updateService: updates,
              buildInfo: _createBuildInfo(),
              themeController: theme,
              palette: app.ConestPalette(),
            ),
          ),
        );
        final frame = clock.elapsedMicroseconds;
        final reads = conversations.reads;
        final statusReads = records.reads;
        clock.reset();
        await tester.runAsync(controller.pollNow);
        final poll = clock.elapsedMicroseconds;
        if (profile)
          debugPrint('sample $n $trial $init $frame $reads $statusReads $poll');
        expect(find.text('Peer 0'), findsOneWidget);
        expect(find.text('Preview 0'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        await tester.pump(const Duration(milliseconds: 100));
        if (!profile) {
          expect(reads, inInclusiveRange(n, 12 * n));
          expect(statusReads, inInclusiveRange(n, 4 * n));
        }
      }
    });
  }
}
