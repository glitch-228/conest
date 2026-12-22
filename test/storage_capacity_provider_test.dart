import 'dart:io';

import 'package:conest/src/storage_capacity.dart';
import 'package:conest/src/storage_capacity_stub.dart' as unsupported;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryProbe {
  final samples = <String, CapacitySample>{};
  final reads = <String>[];

  Future<CapacitySample?> call(String path) async {
    reads.add(path);
    if (!samples.containsKey(path)) throw StateError('Unexpected path');
    return samples[path];
  }
}

void main() {
  test('the selected path determines capacity and preserves reserve', () async {
    final memory = _MemoryProbe();
    memory.samples['a'] = (freeMiB: 2.0, totalMiB: 10.0);
    memory.samples['b'] = (freeMiB: 0.0, totalMiB: 10.0);
    const mib = 1024 * 1024;
    final a = (await readStorageCapacity('a', memory.call))!;
    expect(a.freeBytes, 2 * mib);
    expect(a.totalBytes, 10 * mib);
    expect(a.canAllocate(mib), isTrue);
    expect(a.canAllocate(mib + 1), isFalse);
    final b = (await readStorageCapacity('b', memory.call))!;
    expect(b.canAllocate(1, reserveFraction: 0), isFalse);
    expect(memory.reads, ['a', 'b']);
  });

  test('fractional bytes round down and later reads see changes', () async {
    final memory = _MemoryProbe();
    memory.samples['a'] = (freeMiB: 1.9 / 1048576, totalMiB: 1.0);
    expect((await readStorageCapacity('a', memory.call))!.freeBytes, 1);
    memory.samples['a'] = (freeMiB: 0.0, totalMiB: 1.0);
    expect((await readStorageCapacity('a', memory.call))!.freeBytes, 0);
  });

  test('missing or unavailable measurements stay unknown', () async {
    expect(await readStorageCapacity('a', (_) async => null), isNull);
    expect(
      await readStorageCapacity('a', (_) async => throw Exception()),
      isNull,
    );
  });

  test('invalid readings cannot authorize allocations', () async {
    final memory = _MemoryProbe();
    for (final n in [-1.0, double.nan, double.infinity]) {
      memory.samples['a'] = (freeMiB: n, totalMiB: 1.0);
      expect(await readStorageCapacity('a', memory.call), isNull);
      memory.samples['a'] = (freeMiB: 0.0, totalMiB: n);
      expect(await readStorageCapacity('a', memory.call), isNull);
    }
    memory.samples['a'] = (freeMiB: 0.0, totalMiB: 0.0);
    expect(await readStorageCapacity('a', memory.call), isNull);
  });

  group('default storage capacity adapter', () {
    const channel = MethodChannel('disk_space_2');
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late double? free;
    late Object? total;
    late bool failTotal;
    setUp(() {
      calls = [];
      free = 2.5;
      total = 10.0;
      failTotal = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'getFreeDiskSpaceForPath':
            return free;
          case 'getTotalDiskSpaceForPath':
          case 'getTotalDiskSpace':
            if (failTotal) throw PlatformException(code: 'unavailable');
            return total;
          default:
            throw MissingPluginException();
        }
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('unsupported storage never invokes a native channel', () async {
      expect(
        await readStorageCapacity('test', unsupported.probeCapacity),
        isNull,
      );
      expect(calls, isEmpty);
    });

    if (kIsWeb) return;
    final totalMethod = Platform.isWindows || Platform.isLinux
        ? 'getTotalDiskSpaceForPath'
        : 'getTotalDiskSpace';
    test(
      'native adapter and memory probe agree on the path, units and refresh',
      () async {
        // The pinned plugin checks that the directory exists before its
        // method call. Use only package directories and fake replies.
        final memory = _MemoryProbe();
        for (final (path, sample) in [
          ('test', 2.5),
          ('test', 1.9 / 1048576),
          ('lib', 0.0),
        ]) {
          free = sample;
          memory.samples[path] = (freeMiB: sample, totalMiB: total! as double);
          final expected = (await readStorageCapacity(path, memory.call))!;
          final actual = (await defaultStorageCapacityProvider(path))!;
          expect(actual.freeBytes, expected.freeBytes);
          expect(actual.totalBytes, expected.totalBytes);
          expect(actual.canAllocate(1024), expected.canAllocate(1024));
          expect(calls.map((e) => e.method), [
            'getFreeDiskSpaceForPath',
            totalMethod,
          ]);
          expect(calls.first.arguments, {'path': path});
          if (totalMethod == 'getTotalDiskSpaceForPath') {
            expect(calls.last.arguments, {'path': path});
          }
          calls.clear();
        }
      },
    );
    test(
      'native partial readings and platform errors remain unknown',
      () async {
        free = null;
        expect(await defaultStorageCapacityProvider('test'), isNull);
        expect(calls.map((e) => e.method), ['getFreeDiskSpaceForPath']);
        free = 2.0;
        total = null;
        expect(await defaultStorageCapacityProvider('test'), isNull);
        total = 'invalid';
        expect(await defaultStorageCapacityProvider('test'), isNull);
        total = double.nan;
        expect(await defaultStorageCapacityProvider('test'), isNull);
        total = 4.0;
        failTotal = true;
        expect(await defaultStorageCapacityProvider('test'), isNull);
        failTotal = false;
        expect(
          (await defaultStorageCapacityProvider('test'))?.freeBytes,
          2 * 1048576,
        );
        expect(calls.length, 11);
      },
    );
  });

  if (kIsWeb) {
    test('browser default never probes a native path', () async {
      final StorageCapacityProvider provider = defaultStorageCapacityProvider;
      expect(await provider('unavailable'), isNull);
    });
  }
}
