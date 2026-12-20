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

class _ForwardPickerController extends Fake implements MessengerController {
  _ForwardPickerController(this.entries, {this.rooms = const [], this.saved});
  final List<ContactRecord> entries;
  final List<GroupRecord> rooms;
  final ContactRecord? saved;
  @override
  List<ContactRecord> get contacts => entries;
  @override
  List<GroupRecord> get visibleGroups => rooms;
  @override
  ContactRecord? get savedMessagesContact => saved;
  @override
  bool isActiveInGroup(GroupRecord group) => true;
}

void _registerContactScaling() {
  testWidgets('forward picker preserves Saved contact and group order', (tester) async {
    final now = DateTime.utc(2026, 1, 1);
    ContactRecord contact(String id, String alias) => ContactRecord(
      accountId: id, deviceId: id, alias: alias, displayName: alias, bio: '',
      relayCapable: false, publicKeyBase64: _bobInvite().publicKeyBase64,
      routeHints: const [], safetyNumber: '', trustedAt: now,
      pairingState: ContactPairingState.accepted);
    final saved = contact('self', 'Saved');
    final peer = contact('peer', 'Peer');
    final group = GroupRecord(groupId: 'group', title: 'Group', ownerDeviceId: 'self',
      adminDeviceIds: const [], memberDeviceIds: const ['self', 'peer'],
      removedDeviceIds: const [], membershipVersion: 1, createdAt: now, updatedAt: now);
    final controller = _ForwardPickerController([peer], rooms: [group], saved: saved);
    Object? selected;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async { selected = await app.pickForwardDestinationForTesting(context, controller, app.ConestPalette()); }, child: const Text('Open picker'))))));
    await tester.tap(find.text('Open picker'));
    await tester.pump(const Duration(seconds: 1));
    final savedY = tester.getTopLeft(find.byKey(const ValueKey('forward-to-saved'))).dy;
    final peerY = tester.getTopLeft(find.widgetWithText(ListTile, 'Peer')).dy;
    final groupY = tester.getTopLeft(find.widgetWithText(ListTile, 'Group')).dy;
    expect(savedY, lessThan(peerY));
    expect(peerY, lessThan(groupY));
    await tester.tap(find.widgetWithText(ListTile, 'Group'));
    await tester.pump(const Duration(seconds: 1));
    expect(selected, same(group));
    await tester.tap(find.text('Open picker'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const ValueKey('forward-to-saved')));
    await tester.pump(const Duration(seconds: 1));
    expect(selected, same(saved));
  });
  testWidgets('forward picker keeps large contact lists lazy and searchable', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.utc(2026, 1, 1);
    const n = 300;
    final contacts = [for (var i = 0; i < n; i++) ContactRecord(
      accountId: 'a$i', deviceId: 'd$i', alias: 'Peer ${i.toString().padLeft(3, '0')}',
      displayName: 'Peer $i', bio: '', relayCapable: false,
      publicKeyBase64: _bobInvite().publicKeyBase64, routeHints: const [],
      safetyNumber: '', trustedAt: now, pairingState: ContactPairingState.accepted,
    )];
    final controller = _ForwardPickerController(contacts);
    Object? selected;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
      TextButton(onPressed: () async { selected = await app.pickForwardDestinationForTesting(context, controller, app.ConestPalette()); }, child: const Text('Open picker'))))));
    await tester.tap(find.text('Open picker'));
    await tester.pump(const Duration(seconds: 1));
    final dialog = find.byType(AlertDialog).last;
    final list = tester.widget<ListView>(find.descendant(of: dialog, matching: find.byType(ListView)));
    final delegate = list.childrenDelegate;
    expect(delegate, isA<SliverChildBuilderDelegate>());
    expect(find.descendant(of: dialog, matching: find.text('Peer 000')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('Peer 299')), findsNothing);
    final search = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(search, 'Peer 299');
    await tester.pump(const Duration(seconds: 1));
    final target = find.descendant(of: dialog, matching: find.widgetWithText(ListTile, 'Peer 299'));
    expect(target, findsOneWidget);
    await tester.tap(target);
    await tester.pump(const Duration(seconds: 1));
    expect((selected as ContactRecord).deviceId, 'd299');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
  test('History digest selects newest rows before deduplicating IDs', () async {
    final vault = _MemoryVaultStore();
    final relay = _FakeRelayClient();
    var now = DateTime.utc(2026, 12, 1);
    final owner = await _createController(
      relayClient: relay,
      displayName: 'Owner',
      vaultStore: vault,
      nowProvider: () => now,
    );
    await owner.flushPendingChanges();
    owner.dispose();
    final me = vault._snapshot.identity!.deviceId;
    final rows = <ChatMessage>[];
    vault._snapshot = vault._snapshot.copyWith(
      conversations: [
        ConversationRecord(
          id: 'notes',
          peerDeviceId: me,
          kind: ConversationKind.direct,
          messages: rows,
        ),
      ],
    );
    final controller = await _createController(
      relayClient: relay,
      displayName: 'Owner',
      vaultStore: vault,
      createIdentity: false,
      nowProvider: () => now,
    );
    addTearDown(controller.dispose);
    ChatMessage row(String id, {DateTime? at, GroupFileManifest? file}) =>
        ChatMessage(
          id: id,
          conversationId: 'notes',
          senderDeviceId: me,
          recipientDeviceId: me,
          body: id,
          outbound: true,
          state: DeliveryState.delivered,
          createdAt: at ?? now,
          groupFile: file,
        );
    for (final n in [199, 200, 201]) {
      now = now.add(const Duration(seconds: 21));
      final ids = [for (var i = 1; i < n; i++) i.toString().padLeft(3, '0')];
      rows
        ..clear()
        ..addAll(ids.map(row))
        ..add(row(ids.last))
        ..add(row('z-deleted').copyWith(deleted: true))
        ..add(row('z-old', at: now.subtract(const Duration(days: 7))))
        ..add(
          row('z-poll').copyWith(
            poll: PollDefinition(
              id: 'poll',
              question: 'Choose',
              options: const ['A', 'B'],
              mode: PollChoiceMode.single,
              creatorDeviceId: me,
              createdAt: now,
            ),
          ),
        )
        ..add(
          row(
            'z-file',
            file: GroupFileManifest(
              fileName: 'a.bin',
              mimeType: 'application/octet-stream',
              sizeBytes: 1,
              fileHash: 'a' * 64,
              pieceHashes: ['a' * 64],
            ),
          ),
        );
      // At 201 the duplicate newest row uses a slot before deduplication.
      expect(controller.chatDigestsForTesting(), {
        'saved': ChatDigest.of(ids.skip(n == 201 ? 1 : 0)),
      });
    }
  });

  for (final n in [12, 1000]) {
    test(
      'History digest uses bounded first-record lookups for $n chats',
      () async {
        final vault = _MemoryVaultStore();
        final relay = _FakeRelayClient();
        var now = DateTime.utc(2026, 1, 1);
        final owner = await _createController(
          relayClient: relay,
          displayName: 'Owner',
          vaultStore: vault,
          nowProvider: () => now,
        );
        await owner.flushPendingChanges();
        owner.dispose();
        final me = vault._snapshot.identity!.deviceId;
        final key = _bobInvite().publicKeyBase64;
        ContactRecord contact(String id) => ContactRecord(
          accountId: 'account-$id',
          deviceId: id,
          alias: id,
          displayName: id,
          bio: '',
          relayCapable: false,
          publicKeyBase64: key,
          routeHints: const [],
          safetyNumber: '',
          trustedAt: now,
        );
        final contacts = _ReadCountList([
          contact('denied').copyWith(pendingVerification: true),
          contact('denied'),
          contact('group:team'),
          contact('saved'),
          contact(me),
          contact('d0'),
          for (var i = 0; i < n; i++) contact('d$i'),
        ]);
        ConversationRecord chat(String id, String text, {bool group = false}) {
          ChatMessage row(String name, DateTime at, {bool deleted = false}) =>
              ChatMessage(
                id: name,
                conversationId: id,
                senderDeviceId: id,
                recipientDeviceId: me,
                body: name,
                outbound: false,
                state: DeliveryState.delivered,
                createdAt: at,
                deleted: deleted,
              );
          return ConversationRecord(
            id: id,
            peerDeviceId: id,
            kind: group ? ConversationKind.group : ConversationKind.direct,
            messages: [
              row('old', now.subtract(const Duration(days: 7))),
              row('deleted', now, deleted: true),
              row(text, now),
            ],
          );
        }

        final shuffled = [
          for (var i = 0; i < n; i++) chat('d$i', 'first$i'),
          chat('denied', 'denied'),
          chat('saved', 'fake-saved'),
          chat('group:team', 'fake-group'),
          chat('team', 'direct-team'),
          chat('team', 'group-row', group: true),
          chat(me, 'note'),
        ]..shuffle(Random(n));
        final conversations = _ReadCountList([
          ...shuffled,
          chat('team', 'other-group', group: true),
          for (var i = 0; i < 10; i++) chat('d$i', 'other$i'),
        ]);
        vault._snapshot = vault._snapshot.copyWith(
          contacts: contacts,
          conversations: conversations,
          groups: [
            GroupRecord(
              groupId: 'team',
              title: 'Team',
              ownerDeviceId: me,
              adminDeviceIds: const [],
              memberDeviceIds: const ['d0'],
              removedDeviceIds: const [],
              membershipVersion: 1,
              createdAt: now,
              updatedAt: now,
            ),
          ],
        );
        final controller = await _createController(
          relayClient: relay,
          displayName: 'Owner',
          vaultStore: vault,
          createIdentity: false,
          nowProvider: () => now,
        );
        addTearDown(controller.dispose);
        contacts.reads = conversations.reads = 0;
        final actual = controller.chatDigestsForTesting();
        final expected = {
          'saved': ChatDigest.of(['note']),
          'group:team': ChatDigest.of(['group-row']),
          me: ChatDigest.of(['note']),
          for (var i = 0; i < min(n, 250); i++)
            'd$i': ChatDigest.of(['first$i']),
        };
        expect(actual.keys, orderedEquals(expected.keys));
        expect(actual, expected);
        debugPrint(
          'digest $n contacts=${contacts.reads} conversations=${conversations.reads}',
        );
        expect(contacts.reads, lessThanOrEqualTo(2 * contacts.length));
        expect(conversations.reads, lessThanOrEqualTo(conversations.length));
        contacts.reads = conversations.reads = 0;
        expect(controller.chatDigestsForTesting(), same(actual));
        expect(contacts.reads + conversations.reads, 0);

        // A malformed direct record can collide with either Saved name.
        // Leave both slots empty after the original 256-entry selection.
        await controller.updateGlobalConnectivity(
          controller.identity!.connectivity.copyWith(
            ownDeviceSync: OwnDeviceSyncPrefs.legacy.withCategory(
              SyncCategory.saved,
              SyncAmount.off,
            ),
          ),
        );
        final withoutSaved = {
          'group:team': ChatDigest.of(['group-row']),
          for (var i = 0; i < min(n, 251); i++)
            'd$i': ChatDigest.of(['first$i']),
        };
        final filtered = controller.chatDigestsForTesting();
        expect(filtered, isNot(contains('saved')));
        expect(filtered, isNot(contains(me)));
        expect(filtered.keys, orderedEquals(withoutSaved.keys));
        expect(filtered, withoutSaved);
        now = now.add(const Duration(seconds: 21));
        final renewed = controller.chatDigestsForTesting();
        expect(renewed, isNot(same(filtered)));
        expect(renewed, withoutSaved);
        await controller.updateGlobalConnectivity(
          controller.identity!.connectivity.copyWith(
            ownDeviceSync: OwnDeviceSyncPrefs.legacy,
          ),
        );
        expect(controller.chatDigestsForTesting(), expected);
        await controller.updateGlobalConnectivity(
          controller.identity!.connectivity.copyWith(
            ownDeviceSync: OwnDeviceSyncPrefs.legacy.withCategory(
              SyncCategory.messages,
              SyncAmount.off,
            ),
          ),
        );
        expect(controller.chatDigestsForTesting(), {
          'saved': ChatDigest.of(['note']),
          'group:team': ChatDigest.of(['group-row']),
        });
      },
    );
  }

  test('quiet route selection reads conversations once on a large list', () async {
    final vault = _MemoryVaultStore();
    final now = DateTime.utc(2026, 1, 1);
    final owner = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', vaultStore: vault, nowProvider: () => now);
    await owner.flushPendingChanges();
    owner.dispose();
    const n = 300;
    final contacts = [for (var i = 0; i < n; i++) ContactRecord(
      accountId: 'a$i', deviceId: 'd$i', alias: 'Peer $i',
      displayName: 'Peer $i', bio: '', relayCapable: false,
      publicKeyBase64: _bobInvite().publicKeyBase64, routeHints: const [],
      safetyNumber: '', trustedAt: now, pairingState: ContactPairingState.accepted,
    )];
    final conversations = _ReadCountList<ConversationRecord>([
      for (var i = 0; i < n; i++) ConversationRecord(
        id: 'c$i', kind: ConversationKind.direct, peerDeviceId: 'd$i',
        messages: [ChatMessage(id: 'm$i', conversationId: 'c$i',
          senderDeviceId: 'd$i', recipientDeviceId: vault._snapshot.identity!.deviceId,
          body: 'hello', outbound: false, state: DeliveryState.delivered,
          createdAt: now.subtract(Duration(minutes: i)))],
      ),
    ]);
    vault._snapshot = vault._snapshot.copyWith(contacts: contacts, conversations: conversations);
    final controller = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', createIdentity: false, vaultStore: vault,
        nowProvider: () => now, energyPolicy: EnergyPolicy.fixed(EnergyMode.unconstrained));
    addTearDown(controller.dispose);
    conversations.reads = 0;
    expect(controller.quietRecheckCandidatesForTesting(), ['d0', 'd1', 'd2', 'd3', 'd4']);
    expect(conversations.reads, lessThan(n * 10));
  });
  test('quiet route selection preserves first conversations and group activity', () async {
    final vault = _MemoryVaultStore();
    final now = DateTime.utc(2026, 1, 1);
    final owner = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', vaultStore: vault, nowProvider: () => now);
    await owner.flushPendingChanges();
    owner.dispose();
    final self = vault._snapshot.identity!.deviceId;
    final contacts = [for (var i = 0; i < 10; i++) ContactRecord(
      accountId: 'a$i', deviceId: 'd$i', alias: 'Peer $i',
      displayName: 'Peer $i', bio: '', relayCapable: false,
      publicKeyBase64: _bobInvite().publicKeyBase64, routeHints: const [],
      safetyNumber: '', trustedAt: now,
      pairingState: i == 9 ? ContactPairingState.declined : ContactPairingState.accepted,
    )];
    ChatMessage message(String id, String peer, DateTime at, {String body = 'hi'}) =>
        ChatMessage(id: id, conversationId: peer, senderDeviceId: peer,
          recipientDeviceId: self, body: body, outbound: false,
          state: DeliveryState.delivered, createdAt: at);
    final conversations = [
      for (var i = 0; i < 10; i++) ConversationRecord(id: 'c$i',
        kind: ConversationKind.direct, peerDeviceId: 'd$i', messages: [
          message('m$i', 'd$i', now.subtract(Duration(minutes: i))),
          if (i == 5) message('blank', 'd5', now.add(const Duration(hours: 1)), body: ''),
        ]),
      ConversationRecord(id: 'duplicate', kind: ConversationKind.direct,
        peerDeviceId: 'd4', messages: [message('later', 'd4', now.add(const Duration(hours: 2)))]),
      ConversationRecord(id: 'g', kind: ConversationKind.group, peerDeviceId: 'g',
        messages: [message('group', 'd8', now.add(const Duration(minutes: 1)), body: '')]),
    ];
    final group = GroupRecord(groupId: 'g', title: 'Group', ownerDeviceId: self,
      adminDeviceIds: const [], memberDeviceIds: [self, 'd8'],
      removedDeviceIds: const [], membershipVersion: 1, createdAt: now, updatedAt: now);
    vault._snapshot = vault._snapshot.copyWith(contacts: contacts, conversations: conversations, groups: [group]);
    final controller = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', createIdentity: false, vaultStore: vault, nowProvider: () => now);
    addTearDown(controller.dispose);
    expect(controller.quietRecheckCandidatesForTesting(), ['d8', 'd0', 'd1', 'd2', 'd3']);
    final smallVault = _MemoryVaultStore();
    smallVault._snapshot = vault._snapshot.copyWith(contacts: contacts.take(5).toList());
    final small = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', createIdentity: false, vaultStore: smallVault, nowProvider: () => now);
    addTearDown(small.dispose);
    expect(small.quietRecheckCandidatesForTesting(), ['d0', 'd1', 'd2', 'd3', 'd4']);
  });
  test('connection map indexes only first visible reachability records', () async {
    final vault = _MemoryVaultStore();
    var now = DateTime.utc(2026, 1, 1);
    final owner = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', vaultStore: vault, nowProvider: () => now);
    await owner.flushPendingChanges();
    owner.dispose();
    const n = 300;
    final contacts = [for (var i = 0; i < n; i++) ContactRecord(
      accountId: 'a$i', deviceId: 'd$i', alias: 'Peer $i',
      displayName: 'Peer $i', bio: '', relayCapable: false,
      publicKeyBase64: _bobInvite().publicKeyBase64, routeHints: const [],
      safetyNumber: '', trustedAt: now,
    )];
    final records = _ReadCountList<ContactReachabilityRecord>([
      for (var i = 0; i < n; i++) ContactReachabilityRecord(
        deviceId: 'd$i',
        lastAnySignalAt: i == 2 ? null : now.subtract(Duration(minutes: i % 45)),
        lastTwoWaySuccessAt: i == 1 ? now : null,
        lastFailureAt: i == 2 || i == 3 ? now : null),
      const ContactReachabilityRecord(deviceId: 'd0'),
    ]);
    vault._snapshot = vault._snapshot.copyWith(contacts: contacts, reachabilityRecords: records);
    final controller = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', createIdentity: false, vaultStore: vault,
        nowProvider: () => now);
    addTearDown(controller.dispose);
    final expected = {for (final contact in contacts) contact.deviceId: controller.linkStatusFor(contact.deviceId)};
    records.reads = 0;
    final actual = controller.connectionMap.mine;
    expect(actual, expected);
    expect(actual['d0'], LinkStatus.inboundOnly);
    expect(actual['d1'], LinkStatus.twoWay);
    expect(actual['d2'], LinkStatus.failing);
    expect(actual['d3'], LinkStatus.inboundOnly);
    expect(records.reads, lessThanOrEqualTo(n + 1));
    now = now.add(const Duration(minutes: 31));
    expect(controller.connectionMap.mine['d0'], LinkStatus.unknown);
    final smallVault = _MemoryVaultStore();
    smallVault._snapshot = vault._snapshot.copyWith(
      contacts: contacts.take(5).toList(), reachabilityRecords: records);
    final small = await _createController(relayClient: _FakeRelayClient(),
        displayName: 'Owner', createIdentity: false, vaultStore: smallVault,
        nowProvider: () => now);
    addTearDown(small.dispose);
    final smallExpected = {for (final contact in contacts.take(5))
      contact.deviceId: small.linkStatusFor(contact.deviceId)};
    records.reads = 0;
    expect(small.connectionMap.mine, smallExpected);
    expect(records.reads, lessThanOrEqualTo(15));
  });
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

  test(
    'Chat list reads direct history once and preserves legacy ties',
    () async {
      final vault = _MemoryVaultStore();
      final now = DateTime.utc(2026, 1, 1);
      ChatMessage row(
        int i,
        int offset, {
        bool deleted = false,
        String? body,
        bool outbound = false,
      }) => ChatMessage(
        id: 'm$i',
        conversationId: 'conversation',
        senderDeviceId: outbound ? 'me' : 'peer',
        recipientDeviceId: outbound ? 'peer' : 'me',
        body: body ?? 'note $i',
        outbound: outbound,
        state: DeliveryState.delivered,
        createdAt: now.add(Duration(seconds: offset)),
        deleted: deleted,
      );
      final rows = _ReadCountList([
        row(1, 2),
        row(2, 7, outbound: true),
        row(3, 3),
        row(6, -1),
      ]);
      final conversations = <ConversationRecord>[];
      vault._snapshot = vault._snapshot.copyWith(conversations: conversations);
      final controller = await _createController(
        relayClient: _FakeRelayClient(),
        displayName: 'Owner',
        createIdentity: false,
        vaultStore: vault,
        nowProvider: () => now,
      );
      addTearDown(controller.dispose);
      conversations.add(
        ConversationRecord(
          id: 'conversation',
          kind: ConversationKind.direct,
          peerDeviceId: 'peer',
          messages: rows,
          lastReadAt: now,
        ),
      );
      rows.items.addAll([row(4, 8, deleted: true), row(5, 9, body: '  ')]);
      final index = ChatListIndex(controller);
      rows.reads = 0;
      final initial = index.summary('peer');
      expect(initial.last?.id, 'm2');
      expect(initial.unread, 2);
      expect(rows.reads, lessThanOrEqualTo(rows.length));
      expect(index.summary('peer', query: 'note 3').match?.id, 'm3');
      // Sorting equal latest timestamps is not stable. Match the actual
      // timeline including large tied runs in mixed arrival order.
      rows.items.addAll([
        for (var i = 7; i < 95; i++) row(i, i.isEven ? 7 : 4),
      ]);
      final expected = controller.lastMessageFor('peer');
      expect(index.summary('peer').last, same(expected));
      expect(index.lastDirectMessage('peer'), same(expected));
      expect(index.summary('peer').unread, controller.unreadCountFor('peer'));
      rows.items.add(row(95, 10));
      rows.reads = 0;
      expect(index.summary('peer').last?.id, 'm95');
      expect(rows.reads, lessThanOrEqualTo(rows.length));
      rows.items.removeWhere((m) => !m.deleted && m.body.trim().isNotEmpty);
      expect(index.summary('peer').last, isNull);
      expect(index.summary('peer').unread, 0);
    },
  );

  test(
    'Decoded direct previews reuse only the exact restored conversation',
    () async {
      final wasEnabled = ActivityCounters.enabled;
      ActivityCounters.enabled = true;
      addTearDown(() => ActivityCounters.enabled = wasEnabled);
      int scans() =>
          ActivityCounters.instance.snapshot().rebuilds['directChatSummary'] ??
          0;
      final relay = _FakeRelayClient();
      final vault = _MemoryVaultStore();
      final now = DateTime.utc(2026, 1, 1);
      var clock = now;
      final alice = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        vaultStore: vault,
        nowProvider: () => clock,
      );
      await alice.sendMessage(
        contact: alice.savedMessagesContact!,
        body: 'original',
      );
      await alice.flushPendingChanges();
      final me = alice.identity!.deviceId;
      alice.dispose();
      final messages = List.generate(
        48,
        (i) => ChatMessage(
          id: 'note$i',
          conversationId: 'chat',
          senderDeviceId: 'peer',
          recipientDeviceId: me,
          body: 'note $i',
          outbound: false,
          state: DeliveryState.delivered,
          createdAt: now.subtract(Duration(seconds: i % 2)),
        ),
      );
      final source = ConversationRecord(
        id: 'chat',
        kind: ConversationKind.direct,
        peerDeviceId: 'peer',
        messages: messages,
        mutedUntil: now.add(const Duration(seconds: 5)),
        lastReadAt: now.subtract(const Duration(seconds: 3)),
      );
      final saved = vault._snapshot.copyWith(
        conversations: [source, ...vault._snapshot.conversations],
      );
      final decoded = VaultSnapshot.fromJson(saved.toJson());
      vault._snapshot = decoded;
      final controller = await _createController(
        relayClient: relay,
        displayName: 'Alice',
        createIdentity: false,
        vaultStore: vault,
        nowProvider: () => clock,
      );
      addTearDown(controller.dispose);
      await controller.pollNow();
      final before = scans();
      final first = ChatListIndex(controller);
      final expected = controller.lastMessageFor('peer');
      expect(first.summary('peer').last, same(expected));
      expect(first.summary('peer').unread, 48);
      expect(first.summary('peer').muted, isTrue);
      clock = clock.add(const Duration(seconds: 10));
      final next = ChatListIndex(controller);
      expect(next.summary('peer').last, same(expected));
      expect(next.summary('peer').muted, isFalse);
      expect(next.summary('peer', query: 'note 3').match, isNotNull);
      expect(scans() - before, 1);
      final restored = decoded.conversations.first;
      expect(
        () => restored.messages[0] = messages.last,
        throwsUnsupportedError,
      );
      expect(() => restored.messages.clear(), throwsUnsupportedError);
      await controller.markConversationRead('peer');
      expect(ChatListIndex(controller).summary('peer').unread, 0);
      expect(first.summary('peer').unread, 48);
      expect(scans() - before, 2);
      final savedTarget = controller.savedMessagesContact!;
      final previous = first.summary(me).last!;
      await controller.editMessage(
        contact: savedTarget,
        messageId: previous.id,
        body: 'edited',
      );
      expect(ChatListIndex(controller).summary(me).last?.body, 'edited');
      await controller.deleteMessage(
        contact: savedTarget,
        messageId: previous.id,
      );
      expect(ChatListIndex(controller).summary(me).last, isNull);
      await controller.sendMessage(contact: savedTarget, body: 'replacement');
      expect(ChatListIndex(controller).summary(me).last?.body, 'replacement');
      expect(first.summary(me).last?.body, 'original');
      await controller.resetIdentity();
      expect(ChatListIndex(controller).summary('peer').last, isNull);
      vault._snapshot = decoded;
      await controller.initialize();
      final restoredAgain = scans();
      expect(ChatListIndex(controller).summary('peer').last, same(expected));
      expect(scans() - restoredAgain, 1);
    },
  );

  test(
    'Transfer badge follows first sessions, messages, Saved and dismissal',
    () async {
      final vault = _MemoryVaultStore();
      final now = DateTime.utc(2026, 1, 1);
      final relay = _FakeRelayClient();
      final owner = await _createController(
        relayClient: relay,
        displayName: 'Owner',
        vaultStore: vault,
      );
      await owner.flushPendingChanges();
      final me = owner.identity!.deviceId;
      owner.dispose();
      final sessions = <TransferSession>[];
      final conversations = <ConversationRecord>[];
      vault._snapshot = vault._snapshot.copyWith(
        transferSessions: sessions,
        conversations: conversations,
      );
      final controller = await _createController(
        relayClient: relay,
        displayName: 'Owner',
        createIdentity: false,
        vaultStore: vault,
      );
      addTearDown(controller.dispose);
      await controller.pollNow();

      AttachmentDescriptor attachment(String id) => AttachmentDescriptor(
        id: id,
        fileName: '$id.bin',
        mimeType: 'application/octet-stream',
        sizeBytes: 2,
        chunkSize: 2,
        chunkHashes: const [],
        encryptionKeyBase64: '',
        createdAt: now,
      );
      TransferSession session(String id, TransferState state) =>
          TransferSession(
            id: id,
            attachment: attachment(id),
            peerDeviceIds: const ['peer'],
            state: state,
            completedChunks: const [],
            createdAt: now,
            updatedAt: now,
          );
      ChatMessage row(String id, {bool delivered = false}) => ChatMessage(
        id: 'msg-$id',
        conversationId: 'chat',
        senderDeviceId: me,
        recipientDeviceId: 'peer',
        body: '',
        outbound: true,
        state: delivered ? DeliveryState.delivered : DeliveryState.pending,
        createdAt: now,
        attachment: attachment(id),
      );
      final saved = [row('saved'), row('collision', delivered: true)];
      final direct = _ReadCountList([
        for (final state in TransferState.values) row(state.name),
        row('collision'),
        row('duplicate'),
        row('duplicate', delivered: true),
        row('finished', delivered: true),
      ]);
      conversations.addAll([
        ConversationRecord(
          id: 'saved',
          kind: ConversationKind.direct,
          peerDeviceId: me,
          messages: saved,
        ),
        ConversationRecord(
          id: 'chat',
          kind: ConversationKind.direct,
          peerDeviceId: 'peer',
          messages: direct,
        ),
      ]);
      void compare() {
        final expected = controller.transferSnapshots
            .where((s) => s.phase.isActive || s.phase == TransferPhase.paused)
            .length;
        direct.reads = 0;
        expect(controller.transferBadgeCount, expected);
        expect(direct.reads, lessThanOrEqualTo(direct.length));
      }

      compare();
      expect(direct.reads, 0);
      sessions.addAll([
        for (final state in TransferState.values) session(state.name, state),
        for (final id in [
          'missing',
          'saved',
          'collision',
          'duplicate',
          'finished',
        ])
          session(id, TransferState.paused),
        session('duplicate', TransferState.completed),
        session('completed', TransferState.queued),
      ]);
      compare();
      expect(controller.transferBadgeCount, greaterThan(0));
      final initial = controller.transferBadgeCount;
      direct[direct.length - 3] = row('duplicate', delivered: true);
      compare();
      expect(controller.transferBadgeCount, initial - 1);
      controller.clearCompletedTransfers();
      direct[direct.length - 3] = row('duplicate');
      compare();
      expect(controller.transferBadgeCount, initial - 1);
      sessions.clear();
      compare();
      expect(direct.reads, 0);
    },
  );

  test(
    'Transfer badge follows a live transfer through pause and clearing',
    () async {
      final relay = _FakeRelayClient();
      final sender = await _createController(
        relayClient: relay,
        displayName: 'Sender',
      );
      final receiver = await _createController(
        relayClient: relay,
        displayName: 'Receiver',
      );
      addTearDown(sender.dispose);
      addTearDown(receiver.dispose);
      await _pairControllers(sender, receiver);
      await sender.sendAttachment(
        contact: sender.contacts.single,
        bytes: Uint8List(1024),
        fileName: 'pause.bin',
      );
      final original = sender.transferSnapshots.single;
      expect(original.phase.isActive, isTrue);
      expect(sender.transferBadgeCount, 1);
      await sender.pauseAttachment(original.id);
      expect(sender.transferSnapshots.single.phase, TransferPhase.paused);
      expect(sender.transferBadgeCount, 1);
      await sender.cancelAndClearAllTransfers();
      expect(sender.transferSnapshots, isEmpty);
      expect(sender.transferBadgeCount, 0);
    },
  );

  const heartbeats = bool.fromEnvironment('CONTACT_HEARTBEATS');
  const profile = bool.fromEnvironment('CONTACT_SCALING');
  const detail = bool.fromEnvironment('CONTACT_DETAIL');
  const restore = bool.fromEnvironment('CONTACT_RESTORE');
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
      final histories = List.generate(
        n,
        (i) => _ReadCountList(
          List.generate(
            detail ? 40 : 1,
            (j) => ChatMessage(
              id: j == 0 ? 'm$i' : 'm$i-$j',
              conversationId: 'c$i',
              senderDeviceId: 'd$i',
              recipientDeviceId: vault._snapshot.identity!.deviceId,
              body: j == 0 ? 'Preview $i' : 'Earlier $i-$j',
              outbound: false,
              state: DeliveryState.delivered,
              createdAt: now.subtract(Duration(seconds: i + j)),
            ),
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
            messages: histories[i],
          ),
        ),
      );
      int touched() => histories.where((log) => log.reads > 0).length;
      int messageReads() => histories.fold(0, (sum, log) => sum + log.reads);
      int builds() =>
          ActivityCounters.instance.snapshot().rebuilds['chatList'] ?? 0;
      int summaries() =>
          ActivityCounters.instance.snapshot().rebuilds['directChatSummary'] ??
          0;
      final wasEnabled = ActivityCounters.enabled;
      ActivityCounters.enabled = true;
      addTearDown(() => ActivityCounters.enabled = wasEnabled);
      void resetHistoryReads() {
        for (final log in histories) {
          log.reads = 0;
        }
      }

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
      final persisted = profile && restore ? base.toJson() : null;
      for (
        var trial = 0;
        trial < (profile ? (heartbeats ? 4 : 12) : 1);
        trial++
      ) {
        late MessengerController controller;
        final clock = Stopwatch()..start();
        vault._snapshot = persisted == null
            ? base
            : VaultSnapshot.fromJson(persisted);
        final decoding = clock.elapsedMicroseconds;
        clock.reset();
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
        resetHistoryReads();
        final before = builds();
        final initialSummaries = summaries();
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
        final firstTouched = touched();
        final firstBuilds = builds() - before;
        final firstReads = messageReads();
        final firstSummaries = summaries() - initialSummaries;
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
            controller
                .reachabilityRecordFor('d${n - 1}')
                ?.lastHeartbeatAttemptAt,
            now.subtract(const Duration(seconds: 1)),
          );
        }
        if (profile) {
          debugPrint('sample $n $trial $init $frame $reads $statusReads $poll');
        }
        expect(find.text('Peer 0'), findsOneWidget);
        expect(find.text('Preview 0'), findsOneWidget);
        if ((detail && profile) || (!profile && garrison)) {
          await tester.runAsync(
            () => controller.deleteMessage(
              contact: contacts.first,
              messageId: 'm0',
            ),
          );
          resetHistoryReads();
          final prior = builds();
          final priorSummaries = summaries();
          clock.reset();
          await tester.pump();
          final update = clock.elapsedMicroseconds;
          final changed = touched();
          final later = builds() - prior;
          if (persisted != null) {
            debugPrint(
              'restored $shell $n $trial $decoding $init $frame $firstSummaries $update ${summaries() - priorSummaries}',
            );
          }
          debugPrint(
            'lists $shell $n $trial $init $frame $firstBuilds $firstTouched $firstReads $update $later $changed ${messageReads()}',
          );
          expect(find.text('Preview 0'), findsNothing);
          if (persisted != null) {
            for (var turn = 0; turn < 4; turn++) {
              controller.setStatus(null);
              final prior = summaries();
              clock.reset();
              await tester.pump();
              final elapsed = clock.elapsedMicroseconds;
              debugPrint(
                'notify $shell $n $trial $turn $elapsed ${summaries() - prior}',
              );
            }
          }
          if (!profile && garrison) {
            expect(firstTouched, lessThan(n ~/ 2));
            expect(changed, lessThan(n ~/ 2));
          }
        }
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
          expect(find.text('Peer 0'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Peer ${n - 1}'),
            500,
            scrollable: find.byType(Scrollable).last,
          );
          expect(find.text('Preview ${n - 1}'), findsOneWidget);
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
