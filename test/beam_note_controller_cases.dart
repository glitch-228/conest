part of 'messenger_controller_test.dart';

void _registerBeamNoteControls() {
  testWidgets('manual Beam contact picker retires on same-profile restore', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    late _BeamHoldStore vault;
    late MessengerController a, b;
    await tester.runAsync(() async {
      vault = _BeamHoldStore();
      final relay = _FakeRelayClient();
      a = await _createController(
        relayClient: relay,
        displayName: 'A',
        vaultStore: vault,
        allowBeamNotes: true,
      );
      b = await _createController(
        relayClient: relay,
        displayName: 'B',
        allowBeamNotes: true,
      );
      await _pairControllers(a, b);
      await a.flushPendingChanges();
    });
    var disposed = false;
    addTearDown(() {
      if (!disposed) a.dispose();
    });
    addTearDown(b.dispose);
    final choices = BeamNoteChoices.capture(a)!;
    final identity = a.identity;
    final alias = choices.peers.single.contact.alias;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BeamNoteDialog(choices: choices, sameView: () => true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(alias), findsOneWidget);
    final tap = tester.widget<ListTile>(find.byType(ListTile)).onTap!;
    late Future<void> restore;
    await tester.runAsync(() async {
      vault.hold = Completer<void>();
      restore = a.initialize();
    });
    await tester.pump();
    expect(find.text(alias), findsNothing);
    expect(
      find.text('This contact or profile changed. Open the exchange again.'),
      findsOneWidget,
    );
    await tester.runAsync(() async {
      vault.hold!.complete();
      await restore;
    });
    expect(a.identity, same(identity));
    tap();
    await tester.pumpAndSettle();
    expect(choices.current, isFalse);
    expect(BeamNoteChoices.capture(a)!.peers, hasLength(1));
    expect(find.text(alias), findsNothing);
    expect(
      find.text('This contact or profile changed. Open the exchange again.'),
      findsOneWidget,
    );
    final fresh = BeamNoteChoices.capture(a)!;
    final listener = fresh.changes;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BeamNoteDialog(
            key: ObjectKey(fresh),
            choices: fresh,
            sameView: () => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(alias), findsOneWidget);
    disposed = true;
    a.dispose();
    await tester.pump();
    expect(listener, same(fresh.changes));
    expect(find.text(alias), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'manual Beam file exchange confirms once and retires a stale draft',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      late MessengerController a, b;
      await tester.runAsync(() async {
        final relay = _FakeRelayClient();
        a = await _createController(
          relayClient: relay,
          displayName: 'A',
          allowBeamNotes: true,
        );
        b = await _createController(
          relayClient: relay,
          displayName: 'B',
          allowBeamNotes: true,
        );
        await _pairControllers(a, b);
      });
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      final sender = BeamNotePeer.bind(a, a.contacts.single)!;
      final receiver = BeamNotePeer.bind(b, b.contacts.single)!;
      final picker = _NotePicker();
      Future<void> show(BeamNotePeer peer) async {
        await tester.pumpWidget(
          MaterialApp(
            home: BeamNoteScreen(
              key: ObjectKey(peer),
              peer: peer,
              picker: picker,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final theme = ConestThemeController.memory();
      addTearDown(theme.dispose);
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('beam-hub'),
          home: app.BeamHubScreen(
            controller: a,
            palette: theme.resolve(platformBrightness: Brightness.light),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Encrypted note file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(sender.contact.alias));
      await tester.pumpAndSettle();
      expect(find.byType(BeamNoteScreen), findsOneWidget);
      expect(find.textContaining('USB File Transfer'), findsOneWidget);
      await tester.binding.setSurfaceSize(const Size(800, 1050));
      await show(sender);
      final tooLarge = '🪶' * 1025;
      await tester.enterText(find.byType(TextField), tooLarge);
      await tester.pump();
      expect(find.text('4100 / 4096'), findsOneWidget);
      FilledButton saveButton() => tester.widget<FilledButton>(
        find.bySubtype<FilledButton>(),
      );
      expect(saveButton().onPressed, isNull);
      await tester.enterText(find.byType(TextField), '🪶' * 1024);
      await tester.pump();
      expect(find.text('4096 / 4096'), findsOneWidget);
      expect(saveButton().onPressed, isNotNull);
      const text = 'Custom note 🪶';
      await tester.enterText(find.byType(TextField), text);
      final save = find.text('Choose where to save');
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(picker.requests, 1);
      expect(sender.current, isTrue);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(picker.last.retired, isTrue);
      expect(picker.last.written, isNull);
      await tester.tap(save);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final confirm = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed!;
      confirm();
      confirm();
      await tester.pumpAndSettle();
      expect(picker.requests, 2);
      expect(picker.last.written, isNotNull);
      expect(
        find.text('File saved. Copy it to the other device.'),
        findsOneWidget,
      );
      expect(saveButton().onPressed, isNull);
      picker.source = picker.last.written;
      await show(receiver);
      await tester.tap(find.text('Open a note from this contact'));
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      picker.source = null;
      await tester.tap(find.text('Open a note from this contact'));
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      expect(b.messagesFor(receiver.contact.deviceId), isEmpty);
      await tester.enterText(find.byType(TextField), 'Another note');
      await tester.drag(find.byType(ListView), const Offset(0, -450));
      await tester.pumpAndSettle();
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      picker.delay = Completer<BeamNoteDestination?>();
      await tester.tap(save);
      await tester.pump();
      expect(picker.requests, 3);
      await tester.runAsync(
        () => b.removeContact(receiver.contact.deviceId, notifyPeer: false),
      );
      picker.delay!.complete(picker.last);
      await tester.pumpAndSettle();
      expect(picker.last.retired, isTrue);
      expect(picker.last.written, isNull);
      expect(find.text(text), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(
        find.text('This contact or profile changed. Open the exchange again.'),
        findsOneWidget,
      );
      // An export that already reached the operating system cannot be
      // recalled by a later retirement of the selected peer.
      picker.delay = null;
      await show(sender);
      await tester.enterText(find.byType(TextField), text);
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final deferred = picker.last.holdWrite = Completer<void>();
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(picker.last.written, isNotNull);
      await tester.runAsync(
        () => a.removeContact(sender.contact.deviceId, notifyPeer: false),
      );
      deferred.complete();
      await tester.pumpAndSettle();
      expect(
        find.text(
          'The file may already be saved. Check the destination before trying again.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('File saved. Copy it to the other device.'),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  test(
    'manual Beam note uses the paired optical format in either direction',
    () async {
      final relay = _FakeRelayClient();
      final a = await _createController(relayClient: relay, displayName: 'A');
      addTearDown(a.dispose);
      final b = await _createController(relayClient: relay, displayName: 'B');
      addTearDown(b.dispose);
      await _pairControllers(a, b);
      for (final (sender, recipient) in [(a, b), (b, a)]) {
        final peer = sender.contacts.single;
        expect(peer.transportIdentityVerifiedAt, isNotNull);
        const note = '🌱 До встречи';
        final prepared = await sender.prepareContactBeam(
          contact: peer,
          bytes: Uint8List.fromList(utf8.encode(note)),
          fileName: 'note.txt',
          mimeType: 'text/plain',
        );
        final raw = prepared.package.encode();
        final checked = await recipient.inspectBeamPackage(
          BeamPackage.decode(raw),
        );
        expect(utf8.decode(checked.bytes), note);
        expect(checked.contactTrusted, isTrue);
        expect(checked.senderDeviceId, sender.identity!.deviceId);
        expect(sender.messagesFor(peer.deviceId), isEmpty);
        expect(recipient.messagesFor(sender.identity!.deviceId), isEmpty);
      }
    },
  );
  test(
    'manual Beam note requires current unique peers and authenticated text',
    () async {
      final relay = _FakeRelayClient();
      final vault = _MemoryVaultStore();
      Future<MessengerController> device(
        String name, {
        bool allow = true,
        _MemoryVaultStore? store,
      }) async {
        final result = await _createController(
          relayClient: relay,
          displayName: name,
          allowBeamNotes: allow,
          vaultStore: store,
        );
        addTearDown(result.dispose);
        return result;
      }

      final alice = await device('Alice');
      final bob = await device('Bob', store: vault);
      final carol = await device('Carol');
      final off = await device('Off', allow: false);
      await _pairControllers(alice, bob);
      await _pairControllers(alice, carol);
      await _pairControllers(off, alice);
      expect(BeamNotePeer.bind(off, off.contacts.single), isNull);
      final bobPeer = alice.contacts.singleWhere(
        (c) => c.deviceId == bob.identity!.deviceId,
      );
      final sender = BeamNotePeer.bind(alice, bobPeer)!;
      final receiver = BeamNotePeer.bind(bob, bob.contacts.single)!;
      final wrong = BeamNotePeer.bind(carol, carol.contacts.single)!;
      final target = _NoteDestination();
      bool current() => true;
      const note = 'Confirm at 10:00 🌱';
      await sender.save(note, target, current);
      final data = target.written!;
      expect(data.length, lessThanOrEqualTo(beamNoteMaxPackageBytes));
      expect(await receiver.open(data, current), note);
      expect(bob.messagesFor(alice.identity!.deviceId), isEmpty);
      await expectLater(wrong.open(data, current), throwsA(anything));
      await expectLater(sender.open(data, current), throwsA(anything));
      final changed = Uint8List.fromList(data);
      changed.last ^= 1;
      for (final invalid in [
        changed,
        Uint8List(beamNoteMaxPackageBytes + 1),
        Uint8List(4),
        (await alice.preparePublicBeam(
          bytes: Uint8List.fromList([65]),
          fileName: 'note.txt',
          mimeType: 'text/plain',
        )).package.encode(),
      ]) {
        await expectLater(receiver.open(invalid, current), throwsA(anything));
      }
      for (final text in ['   ', '🌱' * 1025]) {
        final rejected = _NoteDestination();
        await expectLater(
          sender.save(text, rejected, current),
          throwsA(anything),
        );
        expect(rejected.written, isNull);
      }
      final lost = _NoteDestination();
      final saving = sender.save(note, lost, current);
      final removed = alice.removeContact(bobPeer.deviceId, notifyPeer: false);
      await expectLater(saving, throwsA(anything));
      await removed;
      expect(lost.written, isNull);
      expect(sender.current, isFalse);
      await bob.flushPendingChanges();
      final restored = _MemoryVaultStore();
      final same = vault._snapshot.contacts.single;
      restored._snapshot = vault._snapshot.copyWith(contacts: [same, same]);
      final duplicate = await _createController(
        relayClient: relay,
        displayName: 'Bob',
        createIdentity: false,
        vaultStore: restored,
        allowBeamNotes: true,
      );
      addTearDown(duplicate.dispose);
      expect(BeamNotePeer.bind(duplicate, duplicate.contacts.first), isNull);
      final opening = receiver.open(data, current);
      final reset = bob.resetIdentity();
      await expectLater(opening, throwsA(anything));
      await reset;
      expect(receiver.current, isFalse);
    },
  );
}

class _NoteDestination implements BeamNoteDestination {
  bool retired = false;
  Uint8List? written;
  Completer<void>? holdWrite;
  @override
  Future<void> write(Uint8List bytes, bool Function() current) async {
    if (retired ||
        !current() ||
        bytes.isEmpty ||
        bytes.length > beamNoteMaxPackageBytes) {
      throw StateError('Not current');
    }
    retired = true;
    written = Uint8List.fromList(bytes);
    await holdWrite?.future;
  }

  @override
  Future<void> discard() async {
    retired = true;
  }
}

class _NotePicker implements BeamNotePicker {
  late _NoteDestination last;
  int requests = 0;
  Uint8List? source;
  Completer<BeamNoteDestination?>? delay;
  @override
  Future<BeamNoteDestination?> chooseDestination() async {
    requests++;
    last = _NoteDestination();
    return delay == null ? last : await delay!.future;
  }

  @override
  Future<Uint8List?> chooseSource(bool Function() current) async =>
      current() ? source : null;
}

class _BeamHoldStore extends _MemoryVaultStore {
  Completer<void>? hold;
  @override
  Future<VaultSnapshot> load() async {
    await hold?.future;
    return super.load();
  }
}
