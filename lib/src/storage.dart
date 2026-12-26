import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as hashes;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'app_storage.dart';
import 'envelope_stage_timing.dart';
import 'models.dart';
import 'group_history_journal.dart';
import 'posix_permissions.dart';
import 'ratchet.dart';

List<int> _secureRandomBytes(int length) {
  final random = Random.secure();
  return List<int>.generate(length, (_) => random.nextInt(256));
}

/// Resolve the profile path and key on the caller. Only plain data goes to
/// the save worker, never the provider or the controller.
class _VaultEncryptRequest {
  const _VaultEncryptRequest({
    required this.path,
    required this.snapshotJson,
    required this.key,
    required this.nonce,
  });

  final String path;
  final Map<String, dynamic> snapshotJson;
  final List<int> key;
  final List<int> nonce;
}

/// Runs in a `compute` isolate: JSON-encodes the full snapshot, encrypts
/// it, and returns the ready-to-write envelope string. The vault grows
/// with the whole message history, so doing this on the UI isolate makes
/// every save jank in proportion to how long the user has used the app.
Future<String> _encodeAndEncryptVault(_VaultEncryptRequest request) async {
  final algorithm = Chacha20.poly1305Aead();
  final secretBox = await algorithm.encrypt(
    utf8.encode(jsonEncode(request.snapshotJson)),
    secretKey: SecretKey(request.key),
    nonce: request.nonce,
    aad: utf8.encode('conest.vault.v1'),
  );
  return jsonEncode(<String, dynamic>{
    'version': 1,
    'nonceBase64': base64Encode(secretBox.nonce),
    'ciphertextBase64': base64Encode(secretBox.cipherText),
    'macBase64': base64Encode(secretBox.mac.bytes),
  });
}

Future<void> _restrictOwnerOnly(File file) async {
  if (!Platform.isLinux && !Platform.isMacOS) {
    return;
  }
  final result = await setPosixMode(file.path, ownerReadWrite);
  if (result.exitCode != 0) {
    throw FileSystemException(
      'Could not restrict vault key file permissions: ${result.stderr}',
      file.path,
    );
  }
}

class AppInstanceLock {
  AppInstanceLock({Directory? directory, VaultStore? vaultStore})
    : _directory = directory,
      _vaultStore = vaultStore;

  final Directory? _directory;
  final VaultStore? _vaultStore;
  Future<void>? _releasing;
  RandomAccessFile? _lockFile;
  File? _lockFilePath;

  Future<bool> acquire() async {
    if (_releasing != null) await _releasing;
    final directory = _directory ?? await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final file = File('${directory.path}/conest.lock');
    _lockFilePath = file;
    // First try.
    if (await _tryAcquire(file)) return true;
    // nightly.11: contended. On Windows the user's "restart and update"
    // flow could leave a stale lock if the old Conest exited before the
    // OS released its lock handle. Steal the lock when the recorded PID
    // is dead; otherwise honour the existing instance.
    final stalePid = await _readRecordedPid(file);
    if (stalePid != null && !_isProcessAlive(stalePid)) {
      try {
        await file.delete();
      } catch (_) {}
      return _tryAcquire(file);
    }
    return false;
  }

  Future<bool> _tryAcquire(File file) async {
    final lockFile = await file.open(mode: FileMode.append);
    try {
      await lockFile.lock(FileLock.exclusive);
    } catch (_) {
      await lockFile.close();
      return false;
    }
    try {
      await lockFile.setPosition(0);
      await lockFile.truncate(0);
      await lockFile.writeString('$pid\n');
      _lockFile = lockFile;
      return true;
    } catch (_) {
      try {
        await lockFile.unlock();
      } catch (_) {}
      await lockFile.close();
      return false;
    }
  }

  /// Another start of Conest on this data, which found the lock taken:
  /// asks the running one to show its window (it may be in the tray).
  Future<void> requestShow() async {
    final directory = _directory ?? await getApplicationSupportDirectory();
    try {
      await File(
        '${directory.path}/$showRequestName',
      ).writeAsString(DateTime.now().toUtc().toIso8601String(), flush: true);
    } catch (_) {
      // The running one stays where it is.
    }
  }

  /// For the running Conest: each time another start asks to be shown.
  Stream<void> showRequests() {
    StreamSubscription<FileSystemEvent>? watching;
    late final StreamController<void> requests;
    requests = StreamController<void>(
      onListen: () async {
        final directory = _directory ?? await getApplicationSupportDirectory();
        final request = File('${directory.path}/$showRequestName');
        watching = directory.watch().listen((event) async {
          if (event.type == FileSystemEvent.delete ||
              !event.path.endsWith(showRequestName) ||
              !await request.exists()) {
            return;
          }
          try {
            await request.delete();
          } catch (_) {}
          if (!requests.isClosed) requests.add(null);
        }, onError: (Object _) {});
      },
      onCancel: () async {
        await watching?.cancel();
        await requests.close();
      },
    );
    return requests.stream;
  }

  static const showRequestName = 'conest.show';

  Future<int?> _readRecordedPid(File file) async {
    try {
      final raw = await file.readAsString();
      return int.tryParse(raw.trim().split('\n').first.trim());
    } catch (_) {
      return null;
    }
  }

  /// nightly.11: cross-platform "is this PID currently alive?". On
  /// POSIX, sending SIGCONT is a cheap probe — alive PIDs accept it as a
  /// no-op; dead PIDs throw ESRCH. On Windows we shell out to `tasklist`
  /// which is the boring-but-reliable approach (no FFI required).
  bool _isProcessAlive(int candidatePid) {
    if (candidatePid <= 0) return false;
    if (Platform.isWindows) {
      try {
        final result = Process.runSync('tasklist', [
          '/FI',
          'PID eq $candidatePid',
          '/NH',
          '/FO',
          'CSV',
        ], runInShell: false);
        if (result.exitCode != 0) return false;
        return (result.stdout as String).contains('"$candidatePid"');
      } catch (_) {
        // tasklist unavailable — assume alive to be safe (we just won't
        // steal the lock, the user can clear it manually).
        return true;
      }
    }
    try {
      Process.killPid(candidatePid, ProcessSignal.sigcont);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> release() {
    return _releasing ??= _release().whenComplete(() {
      _releasing = null;
    });
  }

  Future<void> _release() async {
    final lockFile = _lockFile;
    if (lockFile == null) {
      return;
    }
    // Disposal can enqueue a last debounced draft. Keep ownership until
    // all accepted commits and recovery writes have settled.
    await _vaultStore?._closeSnapshots();
    _lockFile = null;
    try {
      await lockFile.unlock();
    } catch (_) {}
    try {
      await lockFile.close();
    } catch (_) {}
    // nightly.11: explicitly delete the lock file so the next process
    // (especially the post-update relaunch on Windows) doesn't race the
    // OS for the lock-handle teardown. Best-effort — if delete fails the
    // stale-PID check in acquire() will rescue.
    final path = _lockFilePath;
    if (path != null) {
      try {
        await path.delete();
      } catch (_) {}
    }
  }
}

abstract class VaultKeyProvider {
  Future<List<int>> readOrCreateKey();

  Future<void> clear();
}

class SecureStorageVaultKeyProvider implements VaultKeyProvider {
  SecureStorageVaultKeyProvider({FlutterSecureStorage? secureStorage})
    : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const vaultKeyName = 'conest.vault_key';

  final FlutterSecureStorage _secureStorage;

  @override
  Future<List<int>> readOrCreateKey() async {
    final existing = await _secureStorage.read(key: vaultKeyName);
    if (existing != null) {
      return base64Decode(existing);
    }
    final created = _secureRandomBytes(32);
    await _secureStorage.write(key: vaultKeyName, value: base64Encode(created));
    return created;
  }

  @override
  Future<void> clear() => _secureStorage.delete(key: vaultKeyName);
}

class FileVaultKeyProvider implements VaultKeyProvider {
  FileVaultKeyProvider({required Future<File> Function() fileProvider})
    : _fileProvider = fileProvider;

  final Future<File> Function() _fileProvider;

  @override
  Future<List<int>> readOrCreateKey() async {
    final file = await _fileProvider();
    if (await file.exists()) {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Vault key file must be a JSON object.');
      }
      final key = base64Decode(decoded['keyBase64'] as String);
      if (key.length != 32) {
        throw const FormatException('Vault key file has an invalid key.');
      }
      return key;
    }
    final created = _secureRandomBytes(32);
    await file.parent.create(recursive: true);
    await file.create();
    await _restrictOwnerOnly(file);
    await file.writeAsString(
      const JsonEncoder.withIndent(
        '  ',
      ).convert({'version': 1, 'keyBase64': base64Encode(created)}),
      flush: true,
    );
    await _restrictOwnerOnly(file);
    return created;
  }

  @override
  Future<void> clear() async {
    final file = await _fileProvider();
    if (await file.exists()) {
      await file.delete();
    }
  }
}

class PassphraseVaultKeyProvider implements VaultKeyProvider {
  PassphraseVaultKeyProvider({required String passphrase, required this.config})
    : _passphrase = passphrase {
    if (passphrase.isEmpty) {
      throw ArgumentError('Passphrase is required.');
    }
  }

  final String _passphrase;
  final PassphraseKdfConfig config;
  List<int>? _cachedKey;

  @override
  Future<List<int>> readOrCreateKey() async {
    final cached = _cachedKey;
    if (cached != null) {
      return cached;
    }
    final algorithm = Argon2id(
      parallelism: config.parallelism,
      memory: config.memory,
      iterations: config.iterations,
      hashLength: 32,
    );
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(_passphrase)),
      nonce: base64Decode(config.saltBase64),
    );
    final bytes = await key.extractBytes();
    _cachedKey = bytes;
    return bytes;
  }

  @override
  Future<void> clear() async {
    _cachedKey = null;
  }
}

class VaultStore {
  VaultStore({
    FlutterSecureStorage? secureStorage,
    Future<File> Function()? vaultFileProvider,
    VaultKeyProvider? keyProvider,
  }) : _vaultFileProvider = vaultFileProvider,
       _keyProvider =
           keyProvider ??
           SecureStorageVaultKeyProvider(secureStorage: secureStorage);

  final Future<File> Function()? _vaultFileProvider;
  final VaultKeyProvider _keyProvider;
  static const _vaultFileName = 'conest.vault';

  /// Bumped by [clear]: a session store opened before it writes nothing
  /// more, so a reset never leaves session state behind.
  int _ratchetEpoch = 0;
  final Set<Future<void>> _ratchetWrites = <Future<void>>{};
  Future<void> _snapshotTail = Future<void>.value();
  Future<void>? _clearing;
  bool _snapshotsClosed = false;
  final _groupJournals = <String, Future<GroupHistoryJournal>>{};
  Future<void> _groupCloseTail = Future<void>.value();

  /// History belongs to this vault, not to the evictable attachment cache.
  Future<GroupHistoryJournal> openGroupHistory(String groupId) {
    if (groupId.isEmpty || groupId.length > 128) {
      return Future.error(ArgumentError('Invalid group identity.'));
    }
    return _groupJournals.putIfAbsent(groupId, () {
      late final Future<GroupHistoryJournal> opened;
      opened = () async {
        await _groupCloseTail;
        final vault = await _vaultFile();
        final name = hashes.sha256.convert(utf8.encode(groupId)).toString();
        return GroupHistoryJournal.open(
          file: File('${vault.path}.groups/$name.journal'),
          key: await _readOrCreateVaultKey(),
          groupId: groupId,
        );
      }();
      // Failed opens must be retryable without replacing other pending opens.
      unawaited(
        opened.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {
            if (identical(_groupJournals[groupId], opened)) {
              _groupJournals.remove(groupId);
            }
          },
        ),
      );
      return opened;
    });
  }

  Future<void> closeGroupHistory() {
    final journals = _groupJournals.values.toList();
    _groupJournals.clear();
    final previousClose = _groupCloseTail;
    return _groupCloseTail = () async {
      await previousClose;
      for (final journal in journals) {
        GroupHistoryJournal opened;
        try {
          opened = await journal;
        } catch (_) {
          continue;
        }
        await opened.close();
      }
    }();
  }

  /// Forward-secrecy session state beside the vault. vodozemac encrypts the
  /// pickles with a key derived from the vault key; every write is flushed
  /// and atomically replaced before its future completes.
  Future<RatchetStore> openRatchetStore() async {
    final vault = await _vaultFile();
    final pickleKey = await Hkdf(hmac: Hmac.sha256(), outputLength: 32)
        .deriveKey(
          secretKey: SecretKey(await _readOrCreateVaultKey()),
          nonce: const <int>[],
          info: utf8.encode('conest.ratchet.pickle.v1'),
        );
    return _FileRatchetStore(
      this,
      Directory('${vault.path}.ratchet'),
      await pickleKey.extractBytes(),
      _ratchetEpoch,
    );
  }

  /// Where the error history (debug and nightly builds) is kept, and its
  /// key, derived from the vault key.
  Future<({File file, List<int> key})> errorHistoryStore() async {
    final vault = await _vaultFile();
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: SecretKey(await _readOrCreateVaultKey()),
      nonce: const <int>[],
      info: utf8.encode('conest.errors.v1'),
    );
    return (file: File('${vault.path}.errors'), key: await key.extractBytes());
  }

  /// The encrypted side file for kept link previews, and its key (derived
  /// from the vault key).
  Future<({File file, List<int> key})> linkPreviewStore() async {
    final vault = await _vaultFile();
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: SecretKey(await _readOrCreateVaultKey()),
      nonce: const <int>[],
      info: utf8.encode('conest.previews.v1'),
    );
    return (
      file: File('${vault.path}.previews'),
      key: await key.extractBytes(),
    );
  }

  /// Where the native Matrix client keeps its SQLite store (sync state and
  /// encryption keys), and the store passphrase derived from the vault key.
  Future<({String path, String passphrase})> matrixClientStore() async {
    final vault = await _vaultFile();
    final directory = Directory('${vault.path}.matrix');
    await directory.create(recursive: true);
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: SecretKey(await _readOrCreateVaultKey()),
      nonce: const <int>[],
      info: utf8.encode('conest.matrix.store.v1'),
    );
    return (
      path: directory.path,
      passphrase: base64UrlEncode(await key.extractBytes()),
    );
  }

  /// Where Arti keeps Tor state (including the onion service's keys) and
  /// its directory cache.
  ///
  /// Only the private parent is made here: Arti refuses state that others
  /// can read and creates its own directories with the right permissions.
  Future<({String state, String cache})> torDirectories() async {
    final vault = await _vaultFile();
    final root = Directory('${vault.path}.tor');
    await root.create(recursive: true);
    if (!Platform.isWindows) {
      final result = await Process.run('chmod', ['700', root.path]);
      if (result.exitCode != 0) {
        throw FileSystemException(
          'Could not restrict Tor state permissions: ${result.stderr}',
          root.path,
        );
      }
    }
    return (state: '${root.path}/state', cache: '${root.path}/cache');
  }

  /// Forgets the onion service's keys and Tor's cache.
  /// Arti's background work can still write for a moment after Tor stops,
  /// so deleting retries briefly.
  Future<void> deleteTorDirectories() async {
    final vault = await _vaultFile();
    await deleteDirectoryWithRetries(Directory('${vault.path}.tor'));
  }

  // Loading can repair a corrupt primary. Serialize it with saves and
  // reset. The barrier tracks completion only, leaving the full result
  // (including any error) on the future returned to each caller.
  Future<T> _ordered<T>(Future<T> Function() work) {
    final before = _snapshotTail;
    final done = Completer<void>();
    _snapshotTail = done.future;
    return before.then((_) => work()).whenComplete(done.complete);
  }

  Future<void> _closeSnapshots() {
    _snapshotsClosed = true;
    return _snapshotTail;
  }

  Future<VaultSnapshot> load() {
    if (_snapshotsClosed) return Future.error(StateError('Vault is closed.'));
    return _ordered(_load);
  }

  Future<VaultSnapshot> _load() async {
    final file = await _vaultFile();
    final backup = File('${file.path}.bak');
    if (!await file.exists() && !await backup.exists()) {
      return VaultSnapshot.empty();
    }
    final key = await _readOrCreateVaultKey();
    Object? primaryError;
    if (await file.exists()) {
      try {
        return await _decodeVaultFile(file, key);
      } catch (error) {
        primaryError = error;
      }
    }
    if (await backup.exists()) {
      try {
        final recovered = await _decodeVaultFile(backup, key);
        final temporary = File('${file.path}.recover.tmp');
        await _copyFlushed(backup, temporary);
        await _atomicReplace(temporary, file);
        return recovered;
      } catch (_) {
        // Surface the primary failure below; a corrupt backup must never
        // replace a readable primary or disguise the original problem.
      }
    }
    throw primaryError ?? const FormatException('Vault backup is corrupt.');
  }

  static Future<VaultSnapshot> _decodeVaultFile(
    File file,
    List<int> key, {
    List<int>? bytes,
  }) async {
    final decodedEnvelope = jsonDecode(
      bytes == null ? await file.readAsString() : utf8.decode(bytes),
    );
    if (decodedEnvelope is! Map<String, dynamic>) {
      throw const FormatException('Vault envelope must be a JSON object.');
    }
    final envelopeJson = decodedEnvelope;
    final algorithm = Chacha20.poly1305Aead();
    final secretBox = SecretBox(
      base64Decode(envelopeJson['ciphertextBase64'] as String),
      nonce: base64Decode(envelopeJson['nonceBase64'] as String),
      mac: Mac(base64Decode(envelopeJson['macBase64'] as String)),
    );
    final cleartext = await algorithm.decrypt(
      secretBox,
      secretKey: SecretKey(key),
      aad: utf8.encode('conest.vault.v1'),
    );
    final snapshotJson =
        jsonDecode(utf8.decode(cleartext)) as Map<String, dynamic>;
    return VaultSnapshot.fromJson(snapshotJson);
  }

  Future<void> save(VaultSnapshot snapshot) {
    if (_snapshotsClosed || _clearing != null) {
      return Future.error(StateError('Vault is closed or resetting.'));
    }
    final snapshotJson = snapshot.toJson();
    return _ordered(() => _saveSnapshotJson(snapshotJson));
  }

  Future<void> _saveSnapshotJson(Map<String, dynamic> snapshotJson) async {
    final file = await _vaultFile();
    await file.parent.create(recursive: true);
    final key = await _readOrCreateVaultKey();
    // Keep the entire commit on the same worker. Verifying the prior
    // primary also decrypts and reconstructs the full message history.
    // The save tail still waits through both flushes and replacements.
    await compute(
      _commitVault,
      _VaultEncryptRequest(
        path: file.absolute.path,
        snapshotJson: snapshotJson,
        key: key,
        nonce: _secureRandomBytes(Chacha20.poly1305Aead().nonceLength),
      ),
      debugLabel: 'conest-vault-save',
    );
  }

  static Future<void> _commitVault(_VaultEncryptRequest request) async {
    final file = File(request.path);
    final envelope = await _encodeAndEncryptVault(request);
    final temporary = File('${file.path}.tmp');
    await _writeFlushed(temporary, envelope);

    // Preserve only a cryptographically valid last-good primary. A corrupt
    // primary must not overwrite an older usable backup.
    final previous = await file.stat();
    if (previous.type == FileSystemEntityType.file) {
      // Avoid opening and reading small vaults a second time. For a
      // large vault retain no extra ciphertext across validation.
      final bytes = previous.size <= 1024 * 1024
          ? await file.readAsBytes()
          : null;
      if (await _validPrimary(file, request.key, bytes)) {
        final backupTemporary = File('${file.path}.bak.tmp');
        await _copyFlushed(file, backupTemporary, validated: bytes);
        await _atomicReplace(backupTemporary, File('${file.path}.bak'));
      }
    }
    await _atomicReplace(temporary, file);
  }

  // Only bad content can skip rotation. Propagate I/O and worker failures
  // so a failed backup or validation cannot acknowledge a new commit.
  static Future<bool> _validPrimary(
    File file,
    List<int> key,
    List<int>? bytes,
  ) async {
    try {
      await _decodeVaultFile(file, key, bytes: bytes);
      return true;
    } on SecretBoxAuthenticationError {
      return false;
    } on FormatException {
      return false;
    } on TypeError {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  /// Deletes [directory] with everything in it. A write that was already
  /// under way (a session saved in the background) can add a file while the
  /// delete runs: "Directory not empty"; the delete then runs again.
  static Future<void> _deleteTree(Directory directory) async {
    for (var attempt = 0; await directory.exists(); attempt++) {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        if (attempt >= 10) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  Future<void> clear() {
    if (_snapshotsClosed) return Future.error(StateError('Vault is closed.'));
    return _clearing ??= _ordered(_clear).whenComplete(() {
      _clearing = null;
    });
  }

  Future<void> _clear() async {
    await closeGroupHistory();
    // Session writes already under way finish first; any later one is
    // refused (a write landing mid-delete failed it, or brought it back).
    _ratchetEpoch++;
    await Future.wait([
      for (final write in _ratchetWrites.toList())
        write.catchError((Object _) {}),
    ]);
    final file = await _vaultFile();
    await _deleteTree(Directory('${file.path}.groups'));
    await _deleteTree(Directory('${file.path}.ratchet'));
    await _deleteTree(Directory('${file.path}.matrix'));
    for (final candidate in <File>[
      file,
      File('${file.path}.tmp'),
      File('${file.path}.bak'),
      File('${file.path}.bak.tmp'),
      File('${file.path}.recover.tmp'),
      File('${file.path}.replace-old'),
      File('${file.path}.errors'),
      File('${file.path}.errors.tmp'),
      File('${file.path}.previews'),
      File('${file.path}.previews.tmp'),
    ]) {
      if (await candidate.exists()) await candidate.delete();
    }
    await _keyProvider.clear();
  }

  static Future<void> _writeFlushed(File file, String contents) async {
    await file.parent.create(recursive: true);
    await file.create();
    await _restrictOwnerOnly(file);
    final handle = await file.open(mode: FileMode.write);
    try {
      await handle.writeString(contents);
      await handle.flush();
    } finally {
      await handle.close();
    }
    await _restrictOwnerOnly(file);
  }

  // Diagnostic runs only. Keep the same permissions, durable flush, close
  // and replacement ordering as the ordinary write above.
  Future<void> _writeFlushedMeasured(
    File file,
    String contents,
    EnvelopeStageTimings timings,
  ) async {
    await timings.measure(EnvelopeStage.ratchetFilePrepare, () async {
      await file.parent.create(recursive: true);
      await file.create();
      await _restrictOwnerOnly(file);
    });
    final handle = await timings.measure(
      EnvelopeStage.ratchetFileOpen,
      () => file.open(mode: FileMode.write),
    );
    try {
      await timings.measure(
        EnvelopeStage.ratchetFileWrite,
        () => handle.writeString(contents),
      );
      await timings.measure(EnvelopeStage.ratchetFileFlush, handle.flush);
    } finally {
      await timings.measure(EnvelopeStage.ratchetFileClose, handle.close);
    }
    await timings.measure(
      EnvelopeStage.ratchetFileRestrict,
      () => _restrictOwnerOnly(file),
    );
  }

  static Future<void> _copyFlushed(
    File source,
    File target, {
    List<int>? validated,
  }) async {
    await target.create(recursive: true);
    await _restrictOwnerOnly(target);
    final handle = await target.open(mode: FileMode.write);
    try {
      if (validated != null) {
        await handle.writeFrom(validated);
      } else {
        await for (final chunk in source.openRead()) {
          await handle.writeFrom(chunk);
        }
      }
      await handle.flush();
    } finally {
      await handle.close();
    }
    await _restrictOwnerOnly(target);
  }

  static Future<void> _atomicReplace(File source, File target) async {
    try {
      await source.rename(target.path);
      return;
    } on FileSystemException {
      // Windows may refuse rename-over-existing. Keep a rollback name until
      // the new same-directory file has taken the canonical path.
    }
    final rollback = File('${target.path}.replace-old');
    if (await rollback.exists()) await rollback.delete();
    if (await target.exists()) await target.rename(rollback.path);
    try {
      await source.rename(target.path);
      if (await rollback.exists()) await rollback.delete();
    } catch (_) {
      if (await rollback.exists() && !await target.exists()) {
        await rollback.rename(target.path);
      }
      rethrow;
    }
  }

  Future<List<int>> _readOrCreateVaultKey() async {
    return _keyProvider.readOrCreateKey();
  }

  Future<File> _vaultFile() async {
    final provider = _vaultFileProvider;
    if (provider != null) {
      return provider();
    }
    final directory = await getApplicationSupportDirectory();
    return File('${directory.path}/$_vaultFileName');
  }
}

class _FileRatchetStore implements RatchetStore {
  _FileRatchetStore(this._vault, this._directory, this.pickleKey, this._epoch);

  final VaultStore _vault;
  final Directory _directory;
  final int _epoch;
  @override
  final List<int> pickleKey;

  File get _accountFile => File('${_directory.path}/account');

  File _peerFile(String deviceId) => File(
    '${_directory.path}/${hashes.sha256.convert(utf8.encode(deviceId))}.peer',
  );

  @override
  Future<String?> readAccount() async =>
      await _accountFile.exists() ? _accountFile.readAsString() : null;

  @override
  Future<void> writeAccount(String pickle) => _write(_accountFile, pickle);

  @override
  Future<RatchetPeerState?> readPeer(String deviceId) async {
    final file = _peerFile(deviceId);
    if (!await file.exists()) return null;
    return RatchetPeerState.fromJson(
      jsonDecode(await file.readAsString()) as Map<String, dynamic>,
    );
  }

  @override
  Future<void> writePeer(String deviceId, RatchetPeerState state) =>
      _write(_peerFile(deviceId), jsonEncode(state.toJson()));

  @override
  Future<void> deletePeer(String deviceId) async {
    final file = _peerFile(deviceId);
    if (await file.exists()) await file.delete();
  }

  Future<void> _write(File file, String contents) {
    // After a reset this store is gone: a late write must not bring it back.
    if (_vault._ratchetEpoch != _epoch) return Future<void>.value();
    final write = () async {
      final temporary = File('${file.path}.tmp');
      final timings = EnvelopeStageTimings.currentOperation;
      if (timings == null) {
        await VaultStore._writeFlushed(temporary, contents);
        await VaultStore._atomicReplace(temporary, file);
      } else {
        await _vault._writeFlushedMeasured(temporary, contents, timings);
        await timings.measure(
          EnvelopeStage.ratchetFileCommit,
          () => VaultStore._atomicReplace(temporary, file),
        );
      }
    }();
    _vault._ratchetWrites.add(write);
    return write.whenComplete(() => _vault._ratchetWrites.remove(write));
  }
}

/// Deletes [directory] and everything in it, retrying while another writer
/// (such as Tor shutting down) briefly keeps adding files.
Future<void> deleteDirectoryWithRetries(
  Directory directory, {
  int attempts = 10,
  Duration pause = const Duration(milliseconds: 500),
}) async {
  for (var attempt = 1; ; attempt++) {
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt >= attempts) rethrow;
      await Future<void>.delayed(pause);
    }
  }
}
