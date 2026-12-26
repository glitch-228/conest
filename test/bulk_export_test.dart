import 'dart:io';
import 'dart:typed_data';

import 'package:conest/main.dart' as app;
import 'package:conest/src/messenger_controller.dart';
import 'package:conest/src/group_file_manifest.dart';
import 'package:conest/src/models.dart';
import 'package:conest/src/ui/bulk_attachment_state.dart';
import 'package:flutter_test/flutter_test.dart';

class _ExportController extends Fake implements MessengerController {
  _ExportController(this.sources);
  final Map<String, File> sources;
  final Object owner = Object();
  final List<String> logs = [];
  String? status;

  @override
  Object get nostrSettingsOwner => owner;
  @override
  Uint8List? attachmentBytesFor(String attachmentId) => null;
  @override
  Future<String?> attachmentCachePathFor(String attachmentId) async {
    final file = sources[attachmentId];
    return file != null && await file.exists() ? file.path : null;
  }
  @override
  String? groupFilePathFor(String messageId) {
    final file = sources[messageId];
    return file != null && file.existsSync() ? file.path : null;
  }
  @override
  Future<void> markAttachmentExplicitlySaved(String attachmentId) async {
    if (attachmentId == 'one') throw StateError('sensitive path');
  }
  @override
  void setStatus(String? value) => status = value;
  @override
  void appendDebugLog(String value) => logs.add(value);
}

void main() {
  test('export tracking is scoped to the current profile and selection', () {
    final firstOwner = Object();
    final tracker = BulkExportTracker()..bind(firstOwner);
    tracker.record(BulkExportTracker.direct('id'));
    expect(tracker.contains(BulkExportTracker.group('id')), isFalse);
    tracker.bind(firstOwner);
    expect(tracker.contains(BulkExportTracker.direct('id')), isTrue);
    tracker.bind(Object());
    expect(tracker.contains(BulkExportTracker.direct('id')), isFalse);
    tracker.record(BulkExportTracker.group('other'));
    tracker.clear();
    expect(tracker.contains(BulkExportTracker.group('other')), isFalse);
  });

  test('adding files to the selection keeps successful export receipts', () {
    final tracker = BulkExportTracker()..bind(Object());
    final keys = List.generate(10000, (i) => BulkExportTracker.direct('$i'));
    tracker.begin(keys);
    for (final key in keys) {
      tracker.record(key);
    }
    final added = BulkExportTracker.group('0');
    tracker.begin([...keys, added]);
    expect(keys.where(tracker.contains).length, 10000);
    expect(tracker.contains(added), isFalse);
    tracker.begin([keys.last, added]);
    expect(tracker.contains(keys.first), isFalse);
    expect(tracker.contains(keys.last), isTrue);
    tracker.clear();
    expect(tracker.contains(keys.last), isFalse);
  });

  test('partial export retries only failed files and keeps saved bytes', () async {
    final root = await Directory.systemTemp.createTemp('conest-bulk-export-');
    addTearDown(() => root.delete(recursive: true));
    final destination = await Directory('${root.path}/out').create();
    final one = await File('${root.path}/one-source').writeAsBytes([1, 2]);
    final two = await File('${root.path}/two-source').writeAsBytes([3, 4]);
    final controller = _ExportController({'one': one, 'two': two});
    AttachmentDescriptor item(String id) => AttachmentDescriptor(
      id: id, fileName: '$id.bin', mimeType: 'application/octet-stream',
      sizeBytes: 2, chunkSize: 2, chunkHashes: const [], encryptionKeyBase64: '',
      createdAt: DateTime.utc(2026),
    );
    final items = [item('one')];
    final group = ChatMessage(
      id: 'two', conversationId: 'group', senderDeviceId: 'sender',
      recipientDeviceId: 'group', body: '', outbound: false,
      state: DeliveryState.delivered, createdAt: DateTime.utc(2026),
      groupFile: GroupFileManifest(fileName: 'two.bin', mimeType: 'application/octet-stream',
        sizeBytes: 2, fileHash: '0' * 64, pieceHashes: ['0' * 64]),
    );
    final tracker = BulkExportTracker()..bind(controller.owner);
    final keys = [BulkExportTracker.direct('one'), BulkExportTracker.group('two')];
    var prompts = 0;
    Future<String?> attempt(Future<String?> Function() pick) {
      tracker.begin(keys);
      return app.bulkSaveAttachments(controller,
        items.where((item) => !tracker.contains(BulkExportTracker.direct(item.id))).toList(),
        groupFiles: tracker.contains(BulkExportTracker.group(group.id)) ? [] : [group],
        pickDirectory: pick,
        onFailed: tracker.recordFailure,
        onSaved: (id, isGroup) => tracker.record(isGroup
            ? BulkExportTracker.group(id) : BulkExportTracker.direct(id)),
      );
    }

    final first = await attempt(() async {
      prompts++;
      await two.delete();
      return destination.path;
    });
    expect(first, 'Saved 1/2 · Failed 1');
    expect((tracker.saved, tracker.total, tracker.failed), (1, 2, 1));
    expect(await File('${destination.path}/one.bin').readAsBytes(), [1, 2]);
    expect(tracker.contains(BulkExportTracker.direct('one')), isTrue);
    expect(tracker.contains(BulkExportTracker.group('two')), isFalse);
    expect(controller.logs.join(' '), isNot(contains(root.path)));
    expect(controller.logs.join(' '), isNot(contains('sensitive path')));

    await two.writeAsBytes([3, 4]);
    await attempt(() async { prompts++; return destination.path; });
    expect(await File('${destination.path}/two.bin').readAsBytes(), [3, 4]);
    expect(await destination.list().length, 2);
    expect(prompts, 2);
    expect((tracker.saved, tracker.total, tracker.failed), (2, 2, 0));

    // Once all files were saved, another explicit Save starts a new export.
    tracker.begin(keys);
    expect(tracker.contains(BulkExportTracker.direct('one')), isFalse);
    final cancelled = await app.bulkSaveAttachments(controller, items,
      groupFiles: [group],
      pickDirectory: () async { prompts++; return null; },
      onSaved: (id, _) => tracker.record(BulkExportTracker.direct(id)));
    expect(cancelled, 'Save canceled.');
    expect(await destination.list().length, 2);
    expect(tracker.contains(BulkExportTracker.direct('one')), isFalse);
    expect(prompts, 3);
    await attempt(() async { prompts++; return destination.path; });
    expect(await destination.list().length, 4);
    expect(await File('${destination.path}/one.bin').readAsBytes(), [1, 2]);
    expect(await File('${destination.path}/two.bin').readAsBytes(), [3, 4]);
    expect(prompts, 4);

    // Repeated rows refer to one file. Picker failure must not look like
    // a completed export or leak a platform path.
    final failed = await app.bulkSaveAttachments(
      controller, [...items, ...items],
      groupFiles: [group, group],
      pickDirectory: () async => throw FileSystemException('failed', root.path),
    );
    expect(failed, 'Saved 0/2 · Failed 2');
    expect(controller.logs.join(' '), isNot(contains(root.path)));
    expect(await destination.list().length, 4);

    var current = true;
    final retired = await app.bulkSaveAttachments(
      controller, items,
      groupFiles: [group],
      stillSelected: () => current,
      pickDirectory: () async {
        current = false;
        return destination.path;
      },
      onSaved: (_, _) => fail('retired selection received progress'),
    );
    expect(retired, isNull);
    expect(await destination.list().length, 4);
  });
}
