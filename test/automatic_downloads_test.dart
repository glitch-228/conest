import 'dart:convert';

import 'package:conest/src/automatic_downloads.dart';
import 'package:conest/src/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mib = 1024 * 1024;
  bool allowed(
    AutomaticDownloads policy,
    String mime,
    int size, {
    bool voice = false,
    bool asFile = false,
    bool group = false,
  }) => policy.allows(
    mimeType: mime,
    sizeBytes: size,
    group: group,
    voice: voice,
    asFile: asFile,
  );

  test(
    'mobile Wi-Fi fallback uses original byte boundaries and voice metadata',
    () {
      const policy = AutomaticDownloads.mobile;
      for (final (mime, voice, bytes) in [
        ('image/jpeg', false, mib),
        ('video/mp4', false, 15 * mib),
        ('audio/ogg', true, mib ~/ 2),
        ('audio/ogg', false, 3 * mib),
        ('application/zip', false, 3 * mib),
      ]) {
        for (final group in [true, false]) {
          expect(
            allowed(policy, mime, bytes, voice: voice, group: group),
            isTrue,
          );
          expect(
            allowed(policy, mime, bytes + 1, voice: voice, group: group),
            isFalse,
          );
        }
      }
      expect(allowed(policy, 'video/mp4', 4 * mib, asFile: true), isFalse);
    },
  );

  test('desktop auto-download is separate from media streaming', () {
    const policy = AutomaticDownloads.desktop;
    for (final type in ['image/png', 'application/pdf']) {
      expect(allowed(policy, type, 8 * mib), isTrue);
      expect(allowed(policy, type, 8 * mib + 1), isFalse);
    }
    expect(allowed(policy, 'video/mp4', 10), isFalse);
    expect(allowed(policy, 'audio/ogg', 10, voice: true), isFalse);
    expect(allowed(policy, 'audio/mpeg', 10), isFalse);
    expect(allowed(policy, 'audio/mpeg', 10, asFile: true), isTrue);
  });

  test('device-local choices survive pause, storage and unrelated edits', () {
    const original = AutomaticDownloads.mobile;
    final edited = original
        .withLimit(DownloadCategory.file, 0, group: true)
        .withLimit(DownloadCategory.file, 100 * mib, group: false)
        .withEnabled(false);
    final prefs = GlobalConnectivityPreferences(
      automaticDownloads: edited,
    ).copyWith(storageReserveEnabled: false);
    final restored = GlobalConnectivityPreferences.fromJson(
      jsonDecode(jsonEncode(prefs.toJson())) as Map<String, dynamic>,
    );
    expect(restored.automaticDownloads!.enabled, isFalse);
    expect(allowed(restored.automaticDownloads!, 'text/plain', 10), isFalse);
    final enabled = restored.automaticDownloads!.withEnabled(true);
    expect(allowed(enabled, 'text/plain', 100 * mib), isTrue);
    expect(allowed(enabled, 'text/plain', 1, group: true), isFalse);
    expect(allowed(original, 'text/plain', 1, group: true), isTrue);
    expect(allowed(original, 'text/plain', 100 * mib), isFalse);
  });

  test(
    'missing policy is legacy and malformed limits never grant permission',
    () {
      final old = GlobalConnectivityPreferences.fromJson({
        'autoDownloadPreset': 'low',
      });
      expect(old.automaticDownloads, isNull);
      expect(old.autoDownloadPreset, AutoDownloadPreset.low);
      expect(old.toJson(), isNot(contains('automaticDownloads')));
      for (final bad in [null, true, 'broken', -1, 0, 3.5, 1 << 40]) {
        final policy = AutomaticDownloads.fromJson({
          'enabled': true,
          'direct': {'file': bad},
        });
        expect(allowed(policy, 'text/plain', 1), isFalse);
        expect(allowed(policy, 'text/plain', 0), isFalse);
        expect(allowed(policy, 'text/plain', 1, group: true), isFalse);
      }
      expect(
        () => AutomaticDownloads.mobile.withLimit(
          DownloadCategory.file,
          1 << 40,
          group: true,
        ),
        throwsRangeError,
      );
    },
  );
}
