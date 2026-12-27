import 'package:conest/src/isolated_lab_timing.dart';
import 'package:conest/src/storage_capacity.dart';
import 'package:conest/src/isolated_lab_files.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('isolated offsets are monotonic, bounded and omit unobserved steps', () {
    final timing = IsolatedLabTiming.start();
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) {
      expect(timing, isNull);
      return;
    }
    timing!.mark(IsolatedMilestone.paired);
    final first = timing.offsetsMs;
    expect(first.keys, ['paired']);
    for (final event in IsolatedMilestone.values) {
      timing.mark(event);
      timing.mark(event);
    }
    final result = timing.offsetsMs;
    expect(first.keys, ['paired']);
    expect(result['paired'], first['paired']);
    expect(result.keys, IsolatedMilestone.values.map((e) => e.name));
    expect(result.values, orderedEquals(result.values.toList()..sort()));
    expect(result.values.every((ms) => ms >= 0), isTrue);
  });

  const keys = {'a': 'first', 'b': 'second'};
  const mib = 1024 * 1024;

  IsolatedLabFiles? grantFor(String phase, Map<String, String> peers) =>
      IsolatedLabFiles.afterPairing(phase, peers, currentPeers: () => peers);

  test('only an isolated file phase with two distinct peers gets a grant', () {
    for (final phase in ['messages', 'calls', 'contacts', 'routes', 'all']) {
      expect(grantFor(phase, keys), isNull);
    }
    for (final peers in [
      {'a': 'first'},
      {'a': 'first', 'b': 'first'},
      {'a': '', 'b': 'second'},
      {...keys, 'c': 'third'},
    ]) {
      expect(grantFor('files', peers), isNull);
    }
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) {
      expect(grantFor('files', keys), isNull);
      expect(grantFor('burst', keys), isNull);
      expect(grantFor('interactions', keys), isNull);
    }
  });

  if (const bool.fromEnvironment('CONEST_ISOLATED_LAB')) {
    test('only exact fixtures from approved peers, once per size and peer', () {
      for (final phase in ['files', 'burst']) {
        final grant = grantFor(phase, keys)!;
        final size = phase == 'files' ? 8 * mib : 30 * mib;
        bool take({
          String id = 'a',
          String? key = 'first',
          String? name,
          String mime = 'application/octet-stream',
          int? bytes,
        }) => grant.take(
          deviceId: id,
          signingKey: key,
          attachmentId: '$id-${bytes ?? size}',
          fileName: name ?? 'lab-${bytes ?? size}.bin',
          mimeType: mime,
          bytes: bytes ?? size,
        );
        expect(take(id: 'c'), isFalse);
        expect(take(key: null), isFalse);
        expect(take(key: 'second'), isFalse);
        expect(take(name: 'ordinary.bin'), isFalse);
        expect(take(mime: 'image/png'), isFalse);
        expect(take(bytes: phase == 'files' ? 30 * mib : 8 * mib), isFalse);
        expect(take(), isTrue);
        expect(take(), isFalse);
        expect(take(id: 'b', key: 'second'), isTrue);
        expect(take(bytes: mib), isTrue);
      }
    });

    for (final (phase, sizes) in [
      ('burst', [mib, 10 * mib, 30 * mib]),
      ('files', [64 * 1024, mib, 8 * mib]),
    ]) {
      test(
        '$phase linger requires each inbound copy, even after peer done',
        () {
          final grant = grantFor(phase, keys)!;
          final direct = <String>{};
          final groups = <String>{};
          bool ready() => grant.inboundComplete(
            directAvailable: direct.contains,
            groupAvailable: groups.contains,
          );
          bool admit(
            String peer,
            int size,
            String id, {
            bool outbound = false,
          }) => grant.take(
            deviceId: peer,
            signingKey: keys[peer],
            attachmentId: id,
            fileName: 'lab-$size.bin',
            bytes: size,
            mimeType: 'application/octet-stream',
            outbound: outbound,
          );
          bool announce(String peer, int size, String event) => grant.group(
            author: peer,
            signingKey: keys[peer],
            title: 'lab-all',
            otherMembers: keys.keys.toSet(),
            eventId: event,
            fileName: 'lab-$size.bin',
            bytes: size,
            mimeType: 'application/octet-stream',
          );

          expect(ready(), isFalse);
          for (final peer in keys.keys) {
            for (final size in sizes) {
              final id = '$peer-$size';
              expect(admit(peer, size, id, outbound: true), isTrue);
              expect(admit(peer, size, 'd-$id'), isTrue);
              direct.add('d-$id');
              if (peer == 'b' && size == sizes.last) continue;
              expect(announce(peer, size, 'g-$id'), isTrue);
              groups.add('g-$id');
            }
          }
          expect(direct, hasLength(6));
          expect(groups, hasLength(5));
          expect(ready(), isFalse); // One manifest still in transit.
          final last = 'b-${sizes.last}';
          expect(announce('b', sizes.last, groups.first), isFalse);
          expect(announce('b', sizes.last, 'g-$last'), isTrue);
          expect(announce('b', sizes.last, 'g-$last'), isTrue);
          expect(announce('b', sizes.last, 'another'), isFalse);
          expect(ready(), isFalse); // Announced, still downloading.
          groups.add('g-$last');
          expect(ready(), isTrue);
          direct.remove('d-$last');
          expect(ready(), isFalse);
          direct.add('d-$last');
          expect(ready(), isTrue);
          grant.expire();
          expect(ready(), isFalse);
        },
      );
    }

    test('phase floor includes staged bytes and all concurrent copies', () {
      for (final (phase, expected) in [
        ('files', 11 * (64 * 1024 + 9 * mib)),
        ('burst', 11 * (1 + 10 + 30) * mib),
        ('interactions', 4 * 128 * mib),
      ]) {
        final grant = grantFor(phase, keys)!;
        expect(grant.report, isNull);
        expect(grant.budgetBytes, expected + 32 * mib);
        final threshold = 2048 * mib + grant.budgetBytes;
        StorageCapacity sample(int free) =>
            StorageCapacity(freeBytes: free, totalBytes: 512 * 1024 * mib);
        expect(grant.hasRoom(null), isFalse);
        expect(
          grant.hasRoom(StorageCapacity(freeBytes: threshold, totalBytes: 0)),
          isFalse,
        );
        expect(grant.hasRoom(sample(threshold - 1)), isFalse);
        expect(grant.hasRoom(sample(threshold)), isTrue);
        expect(sample(threshold).canAllocate(1), isFalse);
        expect(grant.report, {
          'minimumFreeBytes': 2048 * mib,
          'phaseBudgetBytes': expected + 32 * mib,
          'checks': 4,
          'unavailableChecks': 2,
          'insufficientChecks': 1,
          'inactiveChecks': 0,
        });
        grant.expire();
        expect(grant.hasRoom(sample(threshold)), isFalse);
        expect(grant.report!['inactiveChecks'], 1);
      }
    });

    test('a change to either peer retires every grant permanently', () {
      final current = {...keys};
      final grant = grantFor('files', current)!;
      current['b'] = 'changed';
      expect(grant.active, isFalse);
      current['b'] = 'second';
      expect(grant.stage('lab-$mib.bin', mib), isFalse);
      expect(grantFor('files', current)!.active, isTrue);
    });

    test(
      'only one event per authenticated group author and scheduled size',
      () {
        final grant = grantFor('burst', keys)!;
        bool group({
          String title = 'lab-all',
          String key = 'first',
          String event = 'one',
          Set<String> members = const {'a', 'b'},
        }) => grant.group(
          author: 'a',
          signingKey: key,
          eventId: event,
          title: title,
          otherMembers: members,
          fileName: 'lab-$mib.bin',
          mimeType: 'application/octet-stream',
          bytes: mib,
        );
        expect(group(key: 'second'), isFalse);
        expect(group(title: 'other'), isFalse);
        expect(group(members: {'a', 'c'}), isFalse);
        expect(group(), isTrue);
        expect(group(), isTrue);
        expect(group(event: 'two'), isFalse);
        expect(grant.stage('lab-$mib.bin', mib), isTrue);
        expect(grant.stage('lab-$mib.bin', mib), isFalse);
        expect(grant.stage('lab-$mib.bin', 2 * mib), isFalse);
        expect(grant.stage('ordinary.bin', mib), isFalse);
      },
    );

    test('cancellation permits only two bounded outgoing sources', () {
      final grant = grantFor('interactions', keys)!;
      const size = 128 * mib;
      bool take(bool outbound) => grant.take(
        deviceId: 'a',
        signingKey: 'first',
        fileName: 'lab-cancel.bin',
        mimeType: 'application/octet-stream',
        bytes: size,
        outbound: outbound,
      );
      expect(grant.stage('lab-cancel.bin', size, cancelPeer: 'c'), isFalse);
      expect(grant.stage('lab-cancel.bin', size, cancelPeer: 'a'), isTrue);
      expect(grant.stage('lab-cancel.bin', size, cancelPeer: 'a'), isFalse);
      expect(grant.stage('lab-cancel.bin', size, cancelPeer: 'b'), isTrue);
      expect(take(false), isFalse);
      expect(take(true), isTrue);
      expect(take(true), isFalse);
    });
  }
}
