import 'dart:io';
import 'dart:typed_data';
import 'package:conest/src/build_info.dart';
import 'package:conest/src/release_order.dart';
import 'package:conest/src/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const tag = 'v0.4.3-nightly.20261030.1';
  late List<int> manifest;
  late List<int> signature;
  late UpdateService service;
  late Directory scratch;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('conest-m41-proof-');
    manifest = await File(
      'test/fixtures/m41/RELEASE-MANIFEST.json',
    ).readAsBytes();
    signature = await File(
      'test/fixtures/m41/RELEASE-MANIFEST.ed25519.sig',
    ).readAsBytes();
    final key = await File(
      'test/fixtures/m41/release-public-key.txt',
    ).readAsString();
    service = UpdateService(
      buildInfo: ConestBuildInfo(
        appName: 'Conest',
        packageName: 'test',
        version: '1',
        buildNumber: '1',
        channel: UpdateChannel.nightly,
        isDebugBuild: true,
      ),
      targetPlatform: UpdateTargetPlatform.unsupported,
      applicationSupportDirectoryProvider: () async => scratch,
      releaseManifestPublicKeyBase64: key,
      automaticStartupChecksEnabled: false,
    );
  });
  tearDown(() async {
    service.dispose();
    await scratch.delete(recursive: true);
  });
  Future<ReleaseManifest> verify({
    List<int>? bytes,
    List<int>? sig,
    String expectedTag = tag,
    ReleaseLine line = ReleaseLine.nightly,
  }) => service.verifyReleaseManifestBytes(
    manifestBytes: bytes ?? manifest,
    signatureBytes: sig ?? signature,
    expectedTag: expectedTag,
    expectedLine: line,
  );
  test('existing signed public release verifies without signing', () async {
    final result = await verify();
    expect(result.tagName, tag);
    expect(result.channel, 'nightly');
  });
  test('rejects altered bytes, wrong release identity and channel', () async {
    final changed = Uint8List.fromList(manifest)..[30] ^= 1;
    await expectLater(verify(bytes: changed), throwsStateError);
    await expectLater(
      verify(expectedTag: 'v0.4.3-nightly.20261030.2'),
      throwsStateError,
    );
    await expectLater(verify(line: ReleaseLine.stable), throwsStateError);
    final badSignature = Uint8List.fromList(signature)..[0] = 65;
    await expectLater(verify(sig: badSignature), throwsA(anything));
  });
  test('bounds metadata and freezes caller bytes before awaiting', () async {
    await expectLater(
      verify(bytes: Uint8List(512 * 1024 + 1)),
      throwsStateError,
    );
    await expectLater(verify(sig: Uint8List(4097)), throwsStateError);
    final nonByte = List<int>.from(manifest)..[0] += 256;
    await expectLater(verify(bytes: nonByte), throwsFormatException);
    final bytes = Uint8List.fromList(manifest);
    final sig = Uint8List.fromList(signature);
    final pending = verify(bytes: bytes, sig: sig);
    bytes.fillRange(0, bytes.length, 0);
    sig.fillRange(0, sig.length, 0);
    expect((await pending).tagName, tag);
  });
  test('unselected metadata cannot authorize an installer candidate', () async {
    final proof = await service.verifyReleaseProof(
      manifestBytes: manifest,
      signatureBytes: signature,
      expectedTag: tag,
      expectedLine: ReleaseLine.nightly,
    );
    final entry = proof.manifest.assets.values.firstWhere(
      (asset) => asset.role == 'app' && asset.platform == 'linux',
    );
    final releaseAsset = GithubReleaseAsset(
      name: entry.name,
      sizeBytes: entry.sizeBytes!,
      downloadUri: Uri.parse('https://example.test/installer'),
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      ),
      isNull,
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.windows,
        architecture: 'x86_64',
      ),
      isNull,
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.linux,
        architecture: 'arm64',
      ),
      isNull,
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.unsupported,
        architecture: 'x86_64',
      ),
      isNull,
    );
    final wrongSize = GithubReleaseAsset(
      name: entry.name,
      sizeBytes: entry.sizeBytes! + 1,
      downloadUri: releaseAsset.downloadUri,
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        wrongSize,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      ),
      isNull,
    );
    expect(() => proof.manifest.assets.clear(), throwsUnsupportedError);
    final relay = proof.manifest.assets.values.firstWhere(
      (asset) => asset.role == 'relay' && asset.platform == 'linux',
    );
    final relayAsset = GithubReleaseAsset(
      name: relay.name,
      sizeBytes: relay.sizeBytes!,
      downloadUri: releaseAsset.downloadUri,
    );
    expect(
      service.eligibleInstallerMetadata(
        proof,
        relayAsset,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      ),
      isNull,
    );
    final other = UpdateService(
      buildInfo: service.buildInfo,
      targetPlatform: UpdateTargetPlatform.unsupported,
      releaseManifestPublicKeyBase64: await File(
        'test/fixtures/m41/release-public-key.txt',
      ).readAsString(),
      automaticStartupChecksEnabled: false,
    );
    addTearDown(other.dispose);
    expect(
      other.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      ),
      isNull,
    );
    await service.setUpdateChannel(UpdateChannel.stable);
    expect(
      service.eligibleInstallerMetadata(
        proof,
        releaseAsset,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      ),
      isNull,
    );
  });
}
