part of 'messenger_controller_test.dart';

void _registerBeamNoteControls() {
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
  }

  @override
  Future<void> discard() async {
    retired = true;
  }
}
