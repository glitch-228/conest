import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:conest/src/build_info.dart';
import 'package:conest/src/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Headers implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes);
  final List<int> bytes;
  @override
  int get statusCode => 200;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable([bytes]).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.bytes);
  final List<int> bytes;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() async => _Response(bytes);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements HttpClient {
  _Client(this.responses, this.gates);
  final Map<String, List<int>> responses;
  final Map<String, Completer<void>> gates;
  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    await gates[url.path]?.future;
    return _Request(responses[url.path]!);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'updater accepts existing signed release and rejects tampering',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'conest-m41-updater-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final manifest = await File(
        'test/fixtures/m41/RELEASE-MANIFEST.json',
      ).readAsBytes();
      final signature = await File(
        'test/fixtures/m41/RELEASE-MANIFEST.ed25519.sig',
      ).readAsBytes();
      final key = await File(
        'test/fixtures/m41/release-public-key.txt',
      ).readAsString();
      final json = jsonDecode(utf8.decode(manifest)) as Map<String, dynamic>;
      final asset = (json['assets'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((a) => a['platform'] == 'linux' && a['role'] == 'app');
      const tag = 'v0.4.3-nightly.20261030.1';
      final listing = utf8.encode(
        jsonEncode([
          {
            'tag_name': tag,
            'name': tag,
            'published_at': '2026-10-30T00:00:00Z',
            'prerelease': true,
            'draft': false,
            'assets': [
              {
                'name': asset['name'],
                'size': asset['sizeBytes'],
                'browser_download_url': 'https://example.test/installer',
              },
              {
                'name': 'RELEASE-MANIFEST.json',
                'size': manifest.length,
                'browser_download_url': 'https://example.test/manifest',
              },
              {
                'name': 'RELEASE-MANIFEST.ed25519.sig',
                'size': signature.length,
                'browser_download_url': 'https://example.test/signature',
              },
            ],
          },
        ]),
      );
      final replies = <String, List<int>>{
        '/repos/glitch-228/conest/releases': listing,
        '/manifest': manifest,
        '/signature': signature,
      };
      final gates = <String, Completer<void>>{};
      UpdateService create() => UpdateService(
        buildInfo: ConestBuildInfo(
          appName: 'Conest',
          packageName: 'test',
          version: '0.1.0',
          buildNumber: '1',
          channel: UpdateChannel.nightly,
          isDebugBuild: true,
        ),
        targetPlatform: UpdateTargetPlatform.linux,
        releaseManifestPublicKeyBase64: key,
        applicationSupportDirectoryProvider: () async => directory,
        httpClientFactory: () => _Client(replies, gates),
        automaticStartupChecksEnabled: false,
      );
      final positive = create();
      expect(await positive.checkForUpdate(), isTrue);
      expect(positive.availableUpdate?.release.tagName, tag);
      final proof = positive.currentVerifiedRelease!;
      final selected = positive.availableUpdate!.asset;
      final metadata = positive.eligibleInstallerMetadata(
        proof,
        selected,
        platform: UpdateTargetPlatform.linux,
        architecture: 'x86_64',
      );
      expect(metadata?.name, selected.name);
      expect(
        positive.eligibleInstallerMetadata(
          proof,
          selected,
          platform: UpdateTargetPlatform.linux,
          architecture: 'arm64',
        ),
        isNull,
      );
      final clone = GithubReleaseAsset(
        name: selected.name,
        sizeBytes: selected.sizeBytes,
        downloadUri: Uri.parse('https://other.invalid/file'),
      );
      expect(
        positive.eligibleInstallerMetadata(
          proof,
          clone,
          platform: UpdateTargetPlatform.linux,
          architecture: 'x86_64',
        ),
        isNull,
      );
      final gate = Completer<void>();
      gates['/repos/glitch-228/conest/releases'] = gate;
      final refreshing = positive.checkForUpdate();
      await Future<void>.delayed(Duration.zero);
      expect(positive.currentVerifiedRelease, isNull);
      expect(
        positive.eligibleInstallerMetadata(
          proof,
          selected,
          platform: UpdateTargetPlatform.linux,
          architecture: 'x86_64',
        ),
        isNull,
      );
      gate.complete();
      expect(await refreshing, isTrue);
      expect(positive.currentVerifiedRelease, isNot(same(proof)));
      final refreshedProof = positive.currentVerifiedRelease!;
      gates.clear();
      replies['/manifest'] = List<int>.from(manifest)..[30] ^= 1;
      expect(await positive.checkForUpdate(), isFalse);
      expect(positive.currentVerifiedRelease, isNull);
      expect(
        positive.eligibleInstallerMetadata(
          refreshedProof,
          selected,
          platform: UpdateTargetPlatform.linux,
          architecture: 'x86_64',
        ),
        isNull,
      );
      replies['/manifest'] = manifest;
      expect(await positive.checkForUpdate(), isTrue);
      await positive.setUpdateChannel(UpdateChannel.stable);
      expect(positive.currentVerifiedRelease, isNull);
      expect(
        positive.eligibleInstallerMetadata(
          proof,
          selected,
          platform: UpdateTargetPlatform.linux,
          architecture: 'x86_64',
        ),
        isNull,
      );
      positive.dispose();
      final preferences = File('${directory.path}/update_preferences.json');
      if (await preferences.exists()) await preferences.delete();
      replies['/manifest'] = List<int>.from(manifest)..[30] ^= 1;
      final tampered = create();
      expect(await tampered.checkForUpdate(), isFalse);
      expect(tampered.lastError, contains('signature verification failed'));
      tampered.dispose();
    },
  );
}
