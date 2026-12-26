import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'group_file_scheduler.dart';
import 'group_file_store.dart';

enum GroupFileDownloadState {
  checking,
  waiting,
  downloading,
  paused,
  complete,
  failed,
}

/// One bounded download session. The transport callback must return only after
/// releasing its request resources, including on timeout/cancellation. Policy
/// combines current membership, explicit acceptance, route limits and storage.
class GroupFileDownload {
  GroupFileDownload({
    required this.store,
    required this.fetch,
    required this.allowed,
    required this.authorize,
    this.authorizeWrite,
    this.onChanged,
    this.onVerified,
    Duration? hedgeMinDelay,
  }) : scheduler = GroupFileScheduler(
         store.manifest,
         minHedgeDelay: hedgeMinDelay ?? const Duration(seconds: 3),
       );

  final GroupFileStore store;
  final GroupFileScheduler scheduler;
  final Future<Uint8List> Function(GroupPieceRequest request) fetch;
  final bool Function(String peer, bool lan) allowed;
  final Future<bool> Function(String peer) authorize;

  /// When provided this is the post-fetch authorization. Its proof remains
  /// usable synchronously across disk queueing, verification and flush.
  final Future<bool Function()?> Function(String peer)? authorizeWrite;
  final void Function()? onChanged;
  final void Function(int piece, Uint8List bytes)? onVerified;
  GroupFileDownloadState state = GroupFileDownloadState.checking;
  Object? lastError;
  File? completedFile;
  FileStat? _assembledStat;
  Future<void>? _running;
  bool _recovered = false;
  bool _recovering = false;
  bool _paused = false;

  int get verifiedBytes => scheduler.verifiedBytes;

  /// Surface a storage/policy failure without discarding verified partial
  /// pieces. The caller can change policy and resume the same session.
  void fail(Object error) {
    lastError = error;
    state = GroupFileDownloadState.failed;
    onChanged?.call();
  }

  void pause() {
    _paused = true;
    state = GroupFileDownloadState.paused;
    onChanged?.call();
  }

  /// Caller invokes again when a provider appears or accepted policy changes.
  /// Simultaneous wakeups share one pump, preserving the four-request cap.
  Future<void> resume() {
    _paused = false;
    final active = _running;
    // A local recovery holds the slot: download once it is done.
    if (active != null && _recovering) {
      return active.then((_) async {
        // Unless paused or evicted meanwhile.
        if (!_paused && state != GroupFileDownloadState.complete) {
          await resume();
        }
      });
    }
    if (active != null) return active;
    final result = _resume();
    _running = result;
    return result.whenComplete(() => _running = null);
  }

  Future<void> _resume() async {
    // A late availability reply can wake a finished session. Check the
    // published copy once per wake, never while rendering progress.
    final file = completedFile;
    if (file != null) {
      final stat = await file.stat();
      if (_paused) return;
      if (stat.type == FileSystemEntityType.file &&
          stat.size == store.manifest.sizeBytes &&
          stat.modified == _assembledStat?.modified &&
          stat.changed == _assembledStat?.changed) {
        if (state != GroupFileDownloadState.complete) {
          state = GroupFileDownloadState.complete;
          lastError = null;
          onChanged?.call();
        }
        return;
      }
      // Cache cleanup can remove pieces too. Verify what remains on disk
      // and request only missing pieces under the current receive policy.
      completedFile = null;
      _assembledStat = null;
      scheduler.reset(keepProviders: true);
      _recovered = false;
      state = GroupFileDownloadState.checking;
      onChanged?.call();
    }
    await _pump();
  }

  Future<void> _assemble() async {
    final file = await store.assemble();
    final stat = await file.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != store.manifest.sizeBytes) {
      throw StateError('Assembled group file is missing or incomplete.');
    }
    _assembledStat = stat;
    completedFile = file;
  }

  /// Reads back the pieces already verified on disk, without asking anyone:
  /// a file this device has whole (its own, or one finished before a
  /// restart) completes here. After seeding every piece, go straight to
  /// assembly, which itself verifies every piece and the final file.
  Future<bool> recoverLocal({bool seeded = false}) async {
    final active = _running;
    if (active != null) {
      await active;
      if (seeded) return recoverLocal(seeded: true);
      return state == GroupFileDownloadState.complete;
    }
    // Holds the same slot as the pump, so the two never overlap.
    _recovering = true;
    final result = _recoverLocal(seeded: seeded);
    _running = result;
    await result.whenComplete(() {
      _running = null;
      _recovering = false;
    });
    return state == GroupFileDownloadState.complete;
  }

  Future<void> _recoverLocal({required bool seeded}) async {
    try {
      if (!seeded && !_recovered) {
        scheduler.restoreVerified(await store.recover());
        _recovered = true;
      }
      if (seeded ||
          (scheduler.complete && state != GroupFileDownloadState.complete)) {
        await _assemble();
        if (seeded) {
          scheduler.restoreVerified(
            Iterable<int>.generate(store.manifest.pieceHashes.length),
          );
          _recovered = true;
        }
        state = GroupFileDownloadState.complete;
        lastError = null;
        onChanged?.call();
      } else if (state == GroupFileDownloadState.checking) {
        state = GroupFileDownloadState.waiting;
        onChanged?.call();
      }
    } catch (error) {
      lastError = error;
      state = GroupFileDownloadState.failed;
      onChanged?.call();
    }
  }

  /// Stop current requests and remove this device's verified cache. The
  /// conversation metadata is deliberately preserved by the caller.
  Future<void> evict() async {
    _paused = true;
    state = GroupFileDownloadState.paused;
    onChanged?.call();
    final running = _running;
    if (running != null) {
      try {
        await running;
      } catch (_) {
        // The session is being reset; a request failure is not destructive.
      }
    }
    await store.evict();
    scheduler.reset();
    completedFile = null;
    _assembledStat = null;
    lastError = null;
    _recovered = true;
    _paused = false;
    state = GroupFileDownloadState.waiting;
    onChanged?.call();
  }

  Future<void> _pump() async {
    try {
      if (!_recovered) {
        scheduler.restoreVerified(await store.recover());
        _recovered = true;
      }
      while (!_paused && !scheduler.complete) {
        final requests = scheduler.reserve(
          DateTime.now().toUtc(),
          allowed: allowed,
        );
        if (requests.isEmpty) {
          state = GroupFileDownloadState.waiting;
          onChanged?.call();
          return;
        }
        state = GroupFileDownloadState.downloading;
        onChanged?.call();
        // Await the full bounded batch before reserving replacements. A timeout
        // must not accumulate unbounded, still-live transport operations.
        await Future.wait(requests.map(_receiveHedged));
      }
      if (!_paused && scheduler.complete) {
        await _assemble();
        state = GroupFileDownloadState.complete;
        lastError = null;
      }
    } catch (error) {
      lastError = error;
      state = GroupFileDownloadState.failed;
    } finally {
      if (_paused) state = GroupFileDownloadState.paused;
      onChanged?.call();
      // Requests that lost to another provider end before the session does.
      await Future.wait(_stragglers.toList());
    }
  }

  /// [request], and a second request for the same piece to another provider
  /// if the first is late: whichever finishes first counts. Returns once the
  /// piece is done, or both requests are over. A request that lost the race
  /// is not waited for here but by the pump when it ends, so no transport
  /// operation outlives the download (at most [_maxStragglers] run on).
  Future<void> _receiveHedged(GroupPieceRequest request) {
    final settled = Completer<void>();
    var primaryDone = false;
    var secondDone = true;
    Timer? timer;
    final live = <Future<void>>[];
    void check() {
      if (settled.isCompleted) return;
      if (scheduler.isVerified(request.piece) || (primaryDone && secondDone)) {
        timer?.cancel();
        settled.complete();
        for (final loser in live) {
          _stragglers.add(loser);
          loser.whenComplete(() => _stragglers.remove(loser));
        }
      }
    }

    final primary = _receive(request);
    live.add(primary);
    primary.whenComplete(() {
      primaryDone = true;
      live.remove(primary);
      // Nothing left to wait for the hedge on.
      if (secondDone) timer?.cancel();
      check();
    });
    timer = Timer(scheduler.hedgeDelayFor(request), () {
      if (_paused ||
          settled.isCompleted ||
          _stragglers.length >= _maxStragglers) {
        return;
      }
      final hedge = scheduler.hedge(
        request,
        DateTime.now().toUtc(),
        allowed: allowed,
      );
      if (hedge == null) return;
      secondDone = false;
      final second = _receive(hedge);
      live.add(second);
      second.whenComplete(() {
        secondDone = true;
        live.remove(second);
        check();
      });
    });
    return settled.future;
  }

  final Set<Future<void>> _stragglers = {};
  static const int _maxStragglers = 2;

  Future<void> _receive(GroupPieceRequest request) async {
    var paused = false;
    bool wanted() {
      if (_paused) paused = true;
      return !paused && scheduler.stillAllowed(request, allowed);
    }

    void retire() {
      if (paused) {
        scheduler.cancel(request);
      } else {
        scheduler.failed(request);
      }
    }

    try {
      if (!wanted() || !await authorize(request.peer) || !wanted()) {
        retire();
        return;
      }
      final bytes = await fetch(request);
      if (!wanted()) {
        retire();
        return;
      }
      final capture = authorizeWrite;
      final bool Function() current;
      if (capture != null) {
        final proof = await capture(request.peer);
        if (proof == null) {
          retire();
          return;
        }
        current = () => wanted() && proof();
      } else {
        if (!await authorize(request.peer)) {
          retire();
          return;
        }
        current = wanted;
      }
      if (!current()) {
        retire();
        return;
      }
      await store.writePiece(request.piece, bytes, stillWanted: current);
      if (scheduler.markDurable(request)) {
        onVerified?.call(request.piece, bytes);
      }
      onChanged?.call();
    } catch (error) {
      if (!paused) lastError = error;
      retire();
    }
  }
}
