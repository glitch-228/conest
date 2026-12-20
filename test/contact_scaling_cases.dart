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

class _ListTheme extends ConestThemeController {
  _ListTheme(this.shell) : super.memory();

  @override
  final ConestShell shell;
}

void _registerContactScaling() {
  test(
    'Chat list follows messages, read marks, filters and reachability',
    () async {
      final relay = _FakeRelayClient();
      var now = DateTime.now().toUtc();
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        nowProvider: () => now,
      );
      final bob = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        nowProvider: () => now,
      );
      addTearDown(alice.dispose);
      addTearDown(bob.dispose);
      await _pairControllers(alice, bob);
      final id = bob.identity!.deviceId;
      expect(ChatListIndex(alice).summary(id).last, isNull);
      now = now.add(const Duration(seconds: 1));
      await bob.sendMessage(contact: bob.contacts.single, body: 'First note');
      await alice.pollNow();
      final first = ChatListIndex(alice);
      expect(first.summary(id).unread, 1);
      expect(first.summary(id).last?.body, 'First note');
      expect(first.summary(id, group: true).last, isNull);
      expect(first.reachability(id), alice.reachabilityStateFor(id));
      expect(first.reachability(id), isNot(ContactReachabilityState.unknown));
      await alice.markConversationRead(id);
      expect(ChatListIndex(alice).summary(id).unread, 0);
      now = now.add(const Duration(seconds: 1));
      await bob.sendMessage(contact: bob.contacts.single, body: 'Second note');
      await alice.pollNow();
      await alice.updateConversationPreferences(
        ConversationKind.direct,
        id,
        pinned: true,
        archived: true,
        muted: true,
      );
      final next = ChatListIndex(alice).summary(id, query: 'first');
      expect(next.last?.body, 'Second note');
      expect(next.match?.body, 'First note');
      expect(next.unread, alice.unreadCountFor(id));
      expect(next.archived, isTrue);
      expect(next.pinned, isTrue);
      expect(next.muted, isTrue);
      now = now.add(const Duration(days: 2));
      expect(
        ChatListIndex(alice).reachability(id),
        ContactReachabilityState.unknown,
      );
    },
  );

  test(
    'Chat list separates matching group and direct IDs and uses first records',
    () async {
      final vault = _MemoryVaultStore();
      final now = DateTime.utc(2026, 1, 1);
      ConversationRecord chat(ConversationKind kind, String draft) =>
          ConversationRecord(
            id: 'same',
            peerDeviceId: 'same',
            kind: kind,
            messages: const [],
            draft: draft,
          );
      vault._snapshot = vault._snapshot.copyWith(
        conversations: [
          chat(ConversationKind.group, 'group'),
          chat(ConversationKind.direct, 'direct'),
          chat(ConversationKind.group, 'ignored'),
          chat(ConversationKind.direct, 'ignored'),
        ],
        reachabilityRecords: [
          ContactReachabilityRecord(deviceId: 'same', lastAnySignalAt: now),
          const ContactReachabilityRecord(deviceId: 'same'),
        ],
      );
      final controller = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Owner',
        createIdentity: false,
        vaultStore: vault,
        nowProvider: () => now,
      );
      addTearDown(controller.dispose);
      final index = ChatListIndex(controller);
      expect(index.summary('same').draft, 'direct');
      expect(index.summary('same', group: true).draft, 'group');
      expect(index.reachability('same'), ContactReachabilityState.seenRecently);
    },
  );

  const heartbeats = bool.fromEnvironment('CONTACT_HEARTBEATS');
  const profile = bool.fromEnvironment('CONTACT_SCALING');
  void registerFrame(int n, {required bool garrison}) {
    final shell = garrison ? 'Garrison' : 'Courier';
    testWidgets('$shell first frame limits contact scans n=$n', (tester) async {
      tester.view.physicalSize = Size(garrison ? 540 : 390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final theme = garrison
          ? _ListTheme(ConestShell.garrison)
          : app.ConestThemeController.memory();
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
      final contacts = _ReadCountList(
        List.generate(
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
      final records = _ReadCountList([
        ...List.generate(
          n,
          (i) => ContactReachabilityRecord(
            deviceId: 'd$i',
            lastAnySignalAt: now,
            lastHeartbeatAttemptAt: heartbeats
                ? null
                : now.subtract(const Duration(seconds: 1)),
          ),
        ),
        if (!profile) ContactReachabilityRecord(deviceId: 'd${n - 1}'),
      ]);
      final groups = List.generate(
        garrison ? 24 : 0,
        (i) => GroupRecord(
          groupId: 'g$i',
          title: 'Team $i',
          ownerDeviceId: vault._snapshot.identity!.deviceId,
          adminDeviceIds: const [],
          memberDeviceIds: const ['d0'],
          removedDeviceIds: const [],
          membershipVersion: 1,
          createdAt: now,
          updatedAt: now,
        ),
      );
      for (final group in groups) {
        conversations.items.add(
          ConversationRecord(
            id: group.groupId,
            kind: ConversationKind.group,
            peerDeviceId: group.groupId,
            messages: [
              ChatMessage(
                id: 'msg-${group.groupId}',
                conversationId: group.groupId,
                senderDeviceId: 'd0',
                recipientDeviceId: group.groupId,
                body: 'Team message',
                outbound: false,
                state: DeliveryState.delivered,
                createdAt: now,
              ),
            ],
          ),
        );
      }
      final base = vault._snapshot.copyWith(
        groups: groups,
        contacts: profile ? contacts.items : contacts,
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
        // Count only the first HomeScreen build. A change to how the list
        // is stored may legitimately reduce these reads further.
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
        // Join the automatic startup poll so its deferred work cannot
        // inflate the next trial's controller initialization.
        await tester.runAsync(controller.pollNow);
        final poll = clock.elapsedMicroseconds;
        if (!profile) {
          records.reads = 0;
          await tester.runAsync(controller.pollNow);
          debugPrint('no-due poll reachability reads n=$n: ${records.reads}');
          expect(records.reads, greaterThanOrEqualTo(n));
          expect(records.reads, lessThanOrEqualTo(20 * n));
          expect(
            controller.reachabilityRecordFor('d${n - 1}')?.lastHeartbeatAttemptAt,
            now.subtract(const Duration(seconds: 1)),
          );
        }
        if (profile) {
          debugPrint('sample $n $trial $init $frame $reads $statusReads $poll');
        }
        expect(find.text('Peer 0'), findsOneWidget);
        expect(find.text('Preview 0'), findsOneWidget);
        if (!profile && garrison) {
          expect(controller.unreadGroupCountFor('g0'), 1);
          expect(ChatListIndex(controller).unreadGroupCount('g0'), 1);
          expect(statusReads, 0);
          // Keep the original frame benchmark above. Exercise the header
          // at a phone width with the larger text used in simple mode.
          tester.view.physicalSize = const Size(360, 740);
          tester.platformDispatcher.textScaleFactorTestValue = 1.15;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pump();
          expect(find.text('Direct messages'), findsOneWidget);
          for (final icon in [
            Icons.center_focus_strong,
            Icons.qr_code_2,
            Icons.settings_outlined,
          ]) {
            expect(find.byIcon(icon).hitTestable(), findsOneWidget);
          }
          await tester.tap(find.byTooltip('Team 0'));
          await tester.pump();
          expect(find.text('Team 0'), findsOneWidget);
          expect(find.text('Preview 0'), findsNothing);
          await tester.tap(find.byTooltip('Direct messages'));
          await tester.pump();
          expect(find.text('Preview 0'), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        if (!profile && !garrison) {
          final signature = _ListTheme(ConestShell.signature);
          addTearDown(signature.dispose);
          contacts.reads = 0;
          await tester.pumpWidget(
            MaterialApp(
              home: app.HomeScreen(
                controller: controller,
                updateService: updates,
                buildInfo: _createBuildInfo(),
                themeController: signature,
                palette: app.ConestPalette(),
              ),
            ),
          );
          expect(contacts.reads, lessThanOrEqualTo(12 * n));
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('d0')),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Peer 0'), findsOneWidget);
          expect(find.text('Preview 0'), findsOneWidget);
          await tester.runAsync(
            () => controller.deleteMessage(
              contact: contacts.first,
              messageId: 'm0',
            ),
          );
          await tester.pump();
          expect(find.text('Peer 0'), findsOneWidget);
          expect(find.text('Preview 0'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        }
        await tester.runAsync(() async {
          controller.dispose();
          await vault.closeGroupHistory();
        });
        await tester.pump(const Duration(milliseconds: 100));
        if (!profile) {
          expect(reads, lessThanOrEqualTo(12 * n));
          expect(statusReads, lessThanOrEqualTo(4 * n));
        }
      }
    });
  }

  for (final n
      in profile
          ? [
              10,
              100,
              500,
              if (!heartbeats) ...[1000, 2000],
            ]
          : [100]) {
    registerFrame(n, garrison: false);
    registerFrame(n, garrison: true);
  }
}
