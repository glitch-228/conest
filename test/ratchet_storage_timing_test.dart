import 'dart:io';

import 'package:conest/src/envelope_stage_timing.dart';
import 'package:conest/src/ratchet.dart';
import 'package:conest/src/storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'diagnostic file stages preserve private durable replacement and failure',
    () async {
      final root = await Directory.systemTemp.createTemp('g9-ratchet-stage-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/vault');
      final vault = VaultStore(
        vaultFileProvider: () async => file,
        keyProvider: FileVaultKeyProvider(
          fileProvider: () async => File('${root.path}/key'),
        ),
      );
      final store = await vault.openRatchetStore();
      final timings = EnvelopeStageTimings();
      addTearDown(timings.close);
      Future<void> write(RatchetPeerState state) => timings.runOperation(
        timings.queueOperation(Object(), RatchetOperation.encrypt),
        () => store.writePeer('private-peer-label', state),
      );
      const first = RatchetPeerState(peerIdentityKey: 'private-test-identity');
      await write(first);
      expect(
        (await store.readPeer('private-peer-label'))!.toJson(),
        first.toJson(),
      );
      final stats = timings.toJson();
      for (final stage in const [
        'ratchetFilePrepare',
        'ratchetFileOpen',
        'ratchetFileWrite',
        'ratchetFileFlush',
        'ratchetFileClose',
        'ratchetFileRestrict',
        'ratchetFileCommit',
      ]) {
        expect((stats[stage]! as Map)['count'], 1, reason: stage);
      }
      expect(stats.toString(), isNot(contains('private-')));
      expect(timings.matchedJson().toString(), isNot(contains('private-')));
      final peer = (await Directory(
        '${file.path}.ratchet',
      ).list().toList()).whereType<File>().single;
      if (Platform.isLinux || Platform.isMacOS) {
        expect((await peer.stat()).mode & 0x1ff, 0x180);
      }
      // A preparation failure must leave the canonical state readable and
      // must not record a commit that never happened.
      await Directory('${peer.path}.tmp').create();
      await expectLater(
        write(const RatchetPeerState()),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        (await store.readPeer('private-peer-label'))!.toJson(),
        first.toJson(),
      );
      expect((timings.toJson()['ratchetFilePrepare']! as Map)['count'], 2);
      expect((timings.toJson()['ratchetFileCommit']! as Map)['count'], 1);
      await Directory('${peer.path}.tmp').delete();
      // Normal operation and disabled diagnostics have no timing owner.
      expect(EnvelopeStageTimings.currentOperation, isNull);
      await store.writePeer('private-peer-label', const RatchetPeerState());
      expect(
        timings.toJson(),
        equals({
          ...stats,
          'ratchetFilePrepare': timings.toJson()['ratchetFilePrepare']!,
        }),
      );
      final disabled = EnvelopeStageTimings(enabled: false);
      await disabled.runOperation(
        null,
        () => store.writePeer('private-peer-label', first),
      );
      expect(disabled.toJson(), isEmpty);
      disabled.close();
    },
  );
}
