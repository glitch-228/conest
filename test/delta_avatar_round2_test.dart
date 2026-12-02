import 'dart:convert';
import 'dart:typed_data';

import 'package:conest/src/delta_avatar_cache.dart';
import 'package:conest/src/email/delta_avatar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('restored avatars prepare asynchronously once and notify readiness', () async {
    final encoded = base64.encode(img.encodePng(img.Image(width: 128, height: 128)));
    final stored = DeltaStoredAvatar(encoded, DeltaAvatarBudget(0));
    final cache = DeltaAvatarCache(); addTearDown(cache.clear);
    final first = cache.request(stored);
    expect(identical(cache.request(stored), first), isTrue);
    expect(stored.loaded, isFalse); expect(first.value, isNull);
    await Future<void>.delayed(Duration.zero);
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (first.value == null && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(first.value, isNotNull); expect(stored.loaded, isTrue);
    expect(cache.activeWorkers, lessThanOrEqualTo(2));
  });

  test('avatar requests stay bounded and expire lazily without timers', () async {
    var now = DateTime.utc(2026);
    final cache = DeltaAvatarCache(now: () => now); addTearDown(cache.clear);
    for (var i = 0; i < 500; i++) { cache.request(Uint8List(10)); }
    expect(cache.length, 128);
    await Future<void>.delayed(Duration.zero);
    now = now.add(const Duration(minutes: 6));
    cache.request(Uint8List(1));
    expect(cache.length, 1);
    cache.clear(); expect(cache.length, 0);
  });

  test('cache clearing rejects a blocked stale avatar worker result', () async {
    final encoded = base64.encode(img.encodePng(img.Image(width: 512, height: 512)));
    final stored = DeltaStoredAvatar(encoded, DeltaAvatarBudget(0));
    final cache = DeltaAvatarCache();
    final value = cache.request(stored);
    await Future<void>.delayed(Duration.zero);
    cache.clear();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(value.value, isNull); expect(stored.bytes, isNull);
  });
}
