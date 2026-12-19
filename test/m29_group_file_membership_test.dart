import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:conest/src/group_file_download.dart';
import 'package:conest/src/group_file_manifest.dart';
import 'package:conest/src/group_file_store.dart';
import 'package:conest/src/group_history_event.dart';
import 'package:conest/src/group_membership_history.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/group_accounts_fixture.dart';
import 'support/legacy_group_membership_history.dart';

void main() {
  test(
    'M29 four identities: legacy catch-up and provider revoked in flight',
    () async {
      final fx = GroupFixture();
      final owner = await TestDevice.create('owner', 'owner-account');
      final old = await TestDevice.create('old', 'old-account');
      final account = await TestAccount.create('linked-account');
      final laptop = await TestDevice.create('laptop', account.id);
      final phone = await TestDevice.create('phone', account.id);
      final profiles = {old.id: old.profile(capable: false)};
      final modern = fx.history(owner: owner);
      final legacy = LegacyGroupMembershipHistory(
        groupId: fx.groupId,
        trustedOwner: owner.profile(),
      );
      final first = await fx.record(
        owner: owner,
        author: owner,
        deviceOnly: [old],
        profileOverrides: profiles,
      );
      final list = await account.list(1, [laptop, phone]);
      final joined = await fx.record(
        owner: owner,
        author: owner,
        parents: [first],
        deviceOnly: [old],
        profileOverrides: profiles,
        accounts: [
          AccountSpec(account, list, [laptop, phone]),
        ],
      );
      for (final record in [first, joined]) {
        legacyShapeCheck(record);
        expect(await modern.import(record), GroupMembershipImport.accepted);
      }
      expect(await legacy.import(first), GroupMembershipImport.accepted);
      expect(
        joined.group.activeMemberDeviceIds,
        unorderedEquals(['owner', 'old', 'laptop', 'phone']),
      );
      final content = Uint8List.fromList([7, 9, 13]);
      final digest = sha256.convert(content).toString();
      final manifest = GroupFileManifest(
        fileName: 'piece.bin',
        mimeType: 'application/octet-stream',
        sizeBytes: content.length,
        fileHash: digest,
        pieceHashes: [digest],
      );
      final event = await fx.sign(
        author: owner,
        membershipId: joined.id,
        kind: GroupEventKind.attachment,
        payload: manifest.toPayload(),
      );
      final checkpoint = await fx.message(joined, phone);
      final later = await fx.message(joined, phone);
      final second = await account.list(2, [laptop], revoked: [phone.id]);
      final revoked = await fx.record(
        owner: owner,
        author: owner,
        parents: [joined],
        deviceOnly: [old],
        profileOverrides: profiles,
        accounts: [
          AccountSpec(account, second, [laptop]),
        ],
        checkpoints: {
          phone.id: GroupHistoryCheckpoint(
            sequence: checkpoint.sequence,
            eventId: checkpoint.eventId,
          ),
        },
      );
      legacyShapeCheck(revoked);
      final temp = await Directory.systemTemp.createTemp('m29-local-');
      addTearDown(() => temp.delete(recursive: true));
      final started = Completer<void>();
      final release = Completer<void>();
      final attempts = <String>[];
      Future<bool> permitted(String peer) => modern.canForward(
        event,
        carrierDeviceId: peer,
        recipientDeviceId: owner.id,
      );
      final download = GroupFileDownload(
        store: GroupFileStore(root: temp, manifest: manifest),
        allowed: (_, lan) => !lan,
        authorize: permitted,
        fetch: (request) async {
          attempts.add(request.peer);
          if (request.peer == phone.id) {
            started.complete();
            await release.future;
          }
          return content;
        },
      );
      download.scheduler.updateProvider(phone.id, [0], lan: false);
      final transfer = download.resume();
      await started.future.timeout(const Duration(seconds: 5));
      try {
        expect(await modern.import(revoked), GroupMembershipImport.accepted);
        expect(await permitted(phone.id), isFalse);
      } finally {
        release.complete();
      }
      await transfer;
      expect(download.verifiedBytes, 0);
      expect(download.completedFile, isNull);
      expect(await download.store.recover(), isEmpty);
      download.scheduler.removeProvider(phone.id);
      download.scheduler.updateProvider(laptop.id, [0], lan: false);
      await download.resume();
      expect(attempts, [phone.id, laptop.id]);
      expect(download.state, GroupFileDownloadState.complete);
      expect(await download.completedFile!.readAsBytes(), content);
      await download.resume();
      expect(attempts, [phone.id, laptop.id], reason: 'no duplicate fetch');
      final reopened = GroupFileDownload(
        store: GroupFileStore(root: temp, manifest: manifest),
        allowed: (_, lan) => !lan,
        authorize: permitted,
        fetch: (request) async {
          fail('completed local recovery must not fetch another piece');
        },
      );
      expect(await reopened.recoverLocal(), isTrue);
      expect(await reopened.completedFile!.readAsBytes(), content);

      // Offline old peer receives the newest proof first.
      expect(
        await legacy.import(revoked),
        GroupMembershipImport.missingParents,
      );
      expect(
        await legacy.canReceive(event, recipientDeviceId: old.id),
        isFalse,
      );
      expect(await legacy.import(joined), GroupMembershipImport.accepted);
      expect(
        await legacy.canReceive(checkpoint, recipientDeviceId: old.id),
        isTrue,
      );
      expect(await legacy.import(revoked), GroupMembershipImport.accepted);
      expect(await legacy.import(joined), GroupMembershipImport.duplicate);
      expect(legacy.current!.id, modern.current!.id);
      expect(
        await legacy.canReceive(later, recipientDeviceId: old.id),
        isFalse,
      );
      expect(
        await modern.canReceive(later, recipientDeviceId: old.id),
        isFalse,
      );
      for (final provider in [laptop, phone]) {
        final expected = provider == laptop;
        expect(
          await legacy.canForward(
            event,
            carrierDeviceId: provider.id,
            recipientDeviceId: old.id,
          ),
          expected,
        );
        expect(
          await modern.canForward(
            event,
            carrierDeviceId: provider.id,
            recipientDeviceId: old.id,
          ),
          expected,
        );
      }
    },
  );
}
