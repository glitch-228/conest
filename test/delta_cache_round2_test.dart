import 'dart:io';
import 'dart:async';
import 'package:conest/src/email/delta_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('m24c-cache-r2-');
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'Delta migration grandfathers 1.5 GiB and never deletes aged originals',
    () async {
      final file = File('${root.path}/delta-legacy');
      final handle = await file.open(mode: FileMode.write);
      await handle.writeFrom([1, 2, 3, 4]);
      await handle.truncate(1536 * 1024 * 1024);
      await handle.close();
      await file.setLastModified(DateTime.utc(2020));
      final cache = DeltaAttachmentCache(
        root,
        onEvicted: (_) => fail('data loss'),
      );
      await cache.load(const []);
      await cache.reserve('', 0, {});
      expect(cache.admissionBytes, 1536 * 1024 * 1024);
      expect(await file.exists(), isTrue);
      expect(await file.length(), 1536 * 1024 * 1024);
      await expectLater(
        cache.reserve('new', 1, {}),
        throwsA(isA<DeltaCacheFullException>()),
      );
      expect(await file.exists(), isTrue);
    },
  );

  test(
    'Delta concurrent reservations cannot overcommit and failed writes release space',
    () async {
      final cache = DeltaAttachmentCache(root, maxBytes: 10, onEvicted: (_) {});
      final held = await cache.reserve('first', 6, {});
      await expectLater(
        cache.reserve('second', 6, {}),
        throwsA(isA<DeltaCacheFullException>()),
      );
      expect(cache.reservedBytes, 6);
      await held.release();
      final second = await cache.reserve('second', 6, {});
      await File('${root.path}/second').writeAsBytes(List.filled(6, 1));
      await cache.record('second', 6, DateTime.now());
      await second.release();
      expect(cache.reservedBytes, 0);
      expect(cache.sizeBytes, 6);
      await File('${root.path}/second').delete();
      await cache.forget('second');
      expect(cache.sizeBytes, 0);
      await (await cache.reserve('third', 10, {})).release();
    },
  );

  test(
    'Delta deletion cancels an unpublished writer without recreating a file',
    () async {
      final cache = DeltaAttachmentCache(root, maxBytes: 10, onEvicted: (_) {});
      final token = await cache.reserve('delta-file', 6, {});
      final file = File('${root.path}/delta-file');
      await cache.delete('delta-file', () async {
        if (await file.exists()) await file.delete();
      });
      var wrote = false;
      await expectLater(
        cache.publish(token, 6, DateTime.now(), () async {
          wrote = true;
          await file.writeAsBytes(List.filled(6, 1));
        }),
        throwsA(isA<FileSystemException>()),
      );
      expect(wrote, isFalse);
      expect(await file.exists(), isFalse);
      expect(cache.sizeBytes + cache.reservedBytes, 0);
    },
  );

  test(
    'Delta physical deletion waits for publication before clearing the ledger',
    () async {
      final cache = DeltaAttachmentCache(root, maxBytes: 10, onEvicted: (_) {});
      final token = await cache.reserve('delta-file', 6, {});
      final entered = Completer<void>(), release = Completer<void>();
      final file = File('${root.path}/delta-file');
      final writing = cache.publish(token, 6, DateTime.now(), () async {
        entered.complete();
        await release.future;
        await file.writeAsBytes(List.filled(6, 1));
      });
      await entered.future;
      var removed = false;
      final deleting = cache.delete('delta-file', () async {
        removed = true;
        if (await file.exists()) await file.delete();
      });
      expect(removed, isFalse);
      release.complete();
      await writing;
      await deleting;
      expect(await file.exists(), isFalse);
      expect(cache.sizeBytes + cache.reservedBytes, 0);
    },
  );
}
