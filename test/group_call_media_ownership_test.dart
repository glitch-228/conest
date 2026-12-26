import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:conest/src/voice_call_service.dart';
import 'package:conest/src/feature_models.dart';
import 'support/fake_call_network.dart';

void main() {
  for (final change in ['leave', 'dispose', 'removed']) {
    test('a group start held before admission respects $change', () async {
      final net = FakeCallNetwork();
      addTearDown(net.dispose);
      final peer = await net.add('p0');
      await net.add('p1');
      final gate = Completer<void>();
      net.signingGates['p0'] = gate.future;
      final starting = peer.service.start('group');
      await pumpEventQueue();
      expect(net.memberLookups, greaterThan(0));
      expect(peer.service.active, isNull);
      final closing = switch (change) {
        'dispose' => peer.service.dispose(),
        'leave' => peer.service.leave(),
        _ => null,
      };
      if (change == 'removed') net.currentMembers.remove('p0');
      gate.complete();
      await expectLater(starting, throwsStateError);
      await closing;
      expect(peer.service.active, isNull);
      expect(peer.service.mediaBusy, isFalse);
      expect(peer.media.noise, isEmpty);
      expect(peer.media.opened, isFalse);
      expect(net.signals, isEmpty);
      if (change == 'leave') {
        final fresh = await peer.service.start('group');
        expect(fresh.connected, isTrue);
        expect(peer.media.opened, isTrue);
      }
    });
  }

  for (final change in ['dispose', 'removed']) {
    test('a late group call invite cannot ring after $change', () async {
      final net = FakeCallNetwork();
      addTearDown(net.dispose);
      final host = await net.add('p0');
      final peer = await net.add('p1');
      await host.service.start('group');
      final gate = Completer<void>();
      net.verificationGates[('p1', 'p0')] = gate.future;
      final invite = net.flush();
      await pumpEventQueue();
      expect(net.signals.single.$3.action, 'start');
      expect(peer.service.rooms, isEmpty);
      if (change == 'dispose') {
        await peer.service.dispose();
      } else {
        net.currentMembers.remove('p1');
      }
      gate.complete();
      await invite;
      expect(peer.service.rooms, isEmpty);
      expect(net.incoming, isEmpty);
    });
  }

  for (final outcome in ['granted', 'denied', 'muted']) {
    test('a cancelled join restores the chosen mute on retry for $outcome', () async {
      final net = FakeCallNetwork();
      addTearDown(net.dispose);
      final host = await net.add('p0');
      final media = _LateGroupMedia(_Hardware())..hold = true;
      final peer = await net.add('p1', mediaOverride: media);
      await host.service.start('group');
      await net.flush();
      final cancelled = expectLater(peer.service.join('group'), throwsStateError);
      await pumpEventQueue();
      expect(media.entered, isTrue);
      if (outcome == 'muted') await peer.service.setMuted(true);
      final leaving = peer.service.leave();
      expect(peer.service.active!.microphoneMuted, isTrue);
      if (outcome == 'denied') {
        media.release.completeError(StateError('Permission denied'));
      } else {
        media.release.complete();
      }
      await cancelled;
      await leaving;
      expect(peer.service.mediaBusy, isFalse);
      expect(media.opened, isFalse);
      expect(net.signals.where((s) => s.$3.action == 'join'), isEmpty);

      media.hold = false;
      final fresh = await peer.service.join('group');
      await net.flush();
      expect(fresh.connected, isTrue);
      expect(fresh.muted, outcome == 'muted');
      expect(media.muted, outcome == 'muted');
      if (outcome == 'muted') await peer.service.setMuted(false);
      await peer.service.sendAudio(Uint8List.fromList([7]));
      await net.flush();
      expect(host.media.played.single.$3, [7]);
    });
  }

  for (final group in [false, true]) {
    test('a third noise choice survives pending confirmation group=$group', () async {
      final media = _HeldGroupNoise()..holdCorrection = true;
      late Future<void> Function(bool) change;
      if (group) {
        final net = FakeCallNetwork();
        addTearDown(net.dispose);
        final peer = await net.add('p0', mediaOverride: media);
        await net.add('p1');
        await net.connect(['p0', 'p1']);
        change = peer.service.setNoiseSuppression;
      } else {
        final voice = VoiceCallService(
          localDeviceId: 'p0',
          transport: _Transport(),
          media: _HeldDirectNoise(media),
        );
        addTearDown(voice.dispose);
        final call = await voice.startOutgoing('p1');
        await voice.onAccepted(callId: call.callId);
        change = voice.setNoiseSuppression;
      }
      final first = change(false);
      await media.entered.future;
      await change(true);
      media.release.complete();
      await media.correcting.future;
      final third = change(false);
      await pumpEventQueue();
      media.confirm.complete();
      await Future.wait([first, third]);
      expect(media.noise.last, isFalse);
      expect(media.noise.length, lessThanOrEqualTo(5));
    });
  }

  test('a held group noise change yields to the newer setting', () async {
    final net = FakeCallNetwork();
    addTearDown(net.dispose);
    final media = _HeldGroupNoise();
    final peer = await net.add('p0', mediaOverride: media);
    await net.add('p1');
    await net.connect(['p0', 'p1']);
    final older = peer.service.setNoiseSuppression(false);
    await media.entered.future;
    await peer.service.setNoiseSuppression(true);
    media.release.complete();
    await older;
    expect(peer.service.noiseSuppressionEnabled, isTrue);
    expect(media.noise, [true, true, false, true]);
  });

  test('leave cancels a queued group join and a new join can play', () async {
    final net = FakeCallNetwork();
    addTearDown(net.dispose);
    final host = await net.add('p0');
    final peer = await net.add('p1');
    await host.service.start('group');
    await net.flush();
    final stale = peer.service.join('group');
    final leaving = peer.service.leave();
    await expectLater(stale, throwsStateError);
    await leaving;
    expect(peer.media.opened, isFalse);
    expect(peer.service.mediaBusy, isFalse);
    expect(net.signals.where((s) => s.$3.action == 'join'), isEmpty);
    await peer.service.join('group');
    await net.flush();
    await host.service.sendAudio(Uint8List.fromList([7]));
    await net.flush();
    expect(peer.media.played.single.$3, [7]);
  });

  test(
    '1:1 close retains microphone ownership until teardown completes',
    () async {
      final hardware = _Hardware();
      final media = _VoiceMedia(hardware);
      final voice = VoiceCallService(
        localDeviceId: 'p0',
        transport: _Transport(),
        media: media,
      );
      final net = FakeCallNetwork();
      final group = await net.add(
        'p0',
        canOpenMedia: () => !voice.mediaBusy,
        mediaOverride: _GroupMedia(hardware),
      );
      await net.add('p1');
      addTearDown(net.dispose);
      addTearDown(voice.dispose);
      final call = await voice.startOutgoing('p1');
      await voice.onAccepted(callId: call.callId);
      media.closeGate = Completer<void>();
      final ending = voice.endRemote(reason: 'Peer left');
      expect(voice.active!.state, VoiceCallState.ended);
      expect(voice.mediaBusy, true);
      await expectLater(group.service.start('group'), throwsStateError);
      expect(hardware.owner, 'voice');
      media.closeGate!.complete();
      await ending;
      expect(voice.mediaBusy, false);
      await group.service.start('group');
      expect(hardware.owner, 'group');
      await Future<void>.delayed(Duration.zero);
      expect(hardware.owner, 'group');
    },
  );

  test(
    'late 1:1 setup and its cleanup finish before group capture can open',
    () async {
      final hardware = _Hardware();
      final media = _VoiceMedia(hardware)..prepareGate = Completer<void>();
      final voice = VoiceCallService(
        localDeviceId: 'p0',
        transport: _Transport(),
        media: media,
      );
      final net = FakeCallNetwork();
      final group = await net.add(
        'p0',
        canOpenMedia: () => !voice.mediaBusy,
        mediaOverride: _GroupMedia(hardware),
      );
      await net.add('p1');
      addTearDown(net.dispose);
      addTearDown(voice.dispose);
      var endedSetupRejected = false;
      final setup = voice
          .startOutgoing('p1')
          .then<void>(
            (_) {},
            onError: (Object _) {
              endedSetupRejected = true;
            },
          );
      await voice.endRemote(reason: 'Cancelled during permission');
      expect(voice.mediaBusy, true);
      await expectLater(group.service.start('group'), throwsStateError);
      media.closeGate = Completer<void>();
      media.prepareGate!.complete();
      await setup;
      expect(endedSetupRejected, true);
      expect(voice.mediaBusy, true);
      await expectLater(group.service.start('group'), throwsStateError);
      media.closeGate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(voice.mediaBusy, false);
      await group.service.start('group');
      expect(hardware.owner, 'group');
      await Future<void>.delayed(Duration.zero);
      expect(hardware.owner, 'group');
    },
  );

  for (final stage in ['close', 'open', 'dispose', 'close failure']) {
    test('voice recovery holds ownership across $stage', () async {
      final hardware = _Hardware();
      final media = _RecoveryMedia(hardware);
      final voice = VoiceCallService(
        localDeviceId: 'p0',
        transport: _Transport(),
        media: media,
      );
      final net = FakeCallNetwork();
      final group = await net.add(
        'p0',
        canOpenMedia: () => !voice.mediaBusy,
        mediaOverride: _GroupMedia(hardware),
      );
      await net.add('p1');
      addTearDown(net.dispose);
      if (stage != 'dispose') addTearDown(voice.dispose);
      final call = await voice.startOutgoing('p1');
      await voice.onAccepted(callId: call.callId);
      media.holdClose = stage == 'close';
      media.holdOpen = !media.holdClose;
      final moving = voice.reopenMedia();
      await media.entered.future;
      if (stage == 'dispose') {
        await voice.dispose();
      } else {
        await voice.endRemote(reason: 'Peer left during device recovery');
      }
      expect(voice.mediaBusy, isTrue);
      await expectLater(group.service.start('group'), throwsStateError);
      await expectLater(voice.startOutgoing('p1'), throwsStateError);
      expect(
        await voice.receiveInvite(
          VoiceCallSignal(
            callId: 'other',
            action: 'invite',
            senderDeviceId: 'p1',
            recipientDeviceId: 'p0',
            issuedAt: DateTime.now().toUtc(),
          ),
        ),
        isFalse,
      );
      media.failClose = stage == 'close failure';
      media.release.complete();
      await expectLater(moving, throwsStateError);
      expect(media.opens, stage == 'close' ? 1 : 2);
      if (media.failClose) {
        expect(voice.mediaBusy, isTrue);
        expect(hardware.owner, 'voice');
        await expectLater(group.service.start('group'), throwsStateError);
        media.failClose = false;
        await media.close();
        return;
      }
      expect(voice.mediaBusy, isFalse);
      expect(hardware.owner, isNull);
      await group.service.start('group');
      expect(hardware.owner, 'group');
    });
  }

  testWidgets('a timed-out call owns late recovery until cleanup', (
    tester,
  ) async {
    final hardware = _Hardware();
    final media = _RecoveryMedia(hardware);
    final voice = VoiceCallService(
      localDeviceId: 'p0',
      transport: _Transport(),
      media: media,
      now: tester.binding.clock.now,
      mediaInactivityTimeout: const Duration(seconds: 1),
      connectionTimeout: const Duration(seconds: 2),
    );
    final call = await voice.startOutgoing('p1');
    await voice.onAccepted(callId: call.callId);
    media.holdOpen = true;
    final moving = voice.reopenMedia();
    await media.entered.future;
    await expectLater(voice.reopenMedia(), throwsStateError);
    await tester.pump(const Duration(seconds: 1));
    expect(voice.active!.state, VoiceCallState.reconnecting);
    await tester.pump(const Duration(seconds: 2));
    expect(voice.active!.state, VoiceCallState.ended);
    expect(voice.mediaBusy, isTrue);
    media.release.complete();
    await expectLater(moving, throwsStateError);
    expect(hardware.owner, isNull);
    expect(voice.mediaBusy, isFalse);
    await voice.dispose();
  });

  test('a stalled leave cannot close the next call after disposal', () async {
    final net = FakeCallNetwork();
    addTearDown(net.dispose);
    final media = _HeldMuteMedia();
    final peer = await net.add('p0', mediaOverride: media);
    await net.add('p1');
    await net.connect(['p0', 'p1']);
    void Function()? expire;
    await runZoned(
      () async {
        final closing = peer.service.dispose();
        await pumpEventQueue();
        expire!();
        await closing;
        expect(media.opened, isFalse);
        await media.open('next');
        media.release.complete();
        await pumpEventQueue();
        expect(media.opened, isTrue);
        expect(peer.service.rooms, isEmpty);
        expect(peer.service.mediaBusy, isFalse);
        await media.close();
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, duration, callback) {
          final timer = parent.createTimer(zone, duration, callback);
          if (duration.inSeconds == 5) {
            expire = () {
              timer.cancel();
              zone.run(callback);
            };
          }
          return timer;
        },
      ),
    );
  });

  for (final late in ['opened', 'partly opened']) {
    test(
      'disposed group join retains ownership when the microphone $late',
      () async {
        final net = FakeCallNetwork();
        addTearDown(net.dispose);
        final hardware = _Hardware();
        final host = await net.add('p0');
        final media = _LateGroupMedia(hardware)
          ..hold = true
          ..failAfterOpen = late == 'partly opened';
        final peer = await net.add('p1', mediaOverride: media);
        await host.service.start('group');
        await net.flush();
        final timers = <int, void Function()>{};
        await runZoned(
          () async {
            final joining = peer.service.join('group');
            final timedOut = expectLater(
              joining,
              throwsA(isA<TimeoutException>()),
            );
            await pumpEventQueue();
            expect(media.entered, isTrue);
            var released = false;
            final closing = peer.service.dispose().whenComplete(
              () => released = true,
            );
            timers.remove(5)!();
            await pumpEventQueue();
            final earlyRelease = released;
            timers.remove(10)!();
            await timedOut;
            final releasedAtTimeout = released;
            media.release.complete();
            await closing;
            await pumpEventQueue();
            expect(earlyRelease, isFalse);
            expect(releasedAtTimeout, isFalse);
            expect(hardware.owner, isNull);
            expect(media.opened, isFalse);
            expect(peer.service.mediaBusy, isFalse);
          },
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, duration, callback) {
              final timer = parent.createTimer(zone, duration, callback);
              if (duration.inSeconds == 5 || duration.inSeconds == 10) {
                timers[duration.inSeconds] = () {
                  timer.cancel();
                  zone.run(callback);
                };
              }
              return timer;
            },
          ),
        );
      },
    );
  }

  for (final change in ['success', 'failure', 'dispose', 'failed close']) {
    test('group recovery retains late open across $change', () async {
      final timers = <int, void Function()>{};
      var intercept = false;
      await runZoned(
        () async {
          final hardware = _Hardware();
          final media = _LateGroupMedia(hardware);
          final net = FakeCallNetwork();
          final peer = await net.add('p0', mediaOverride: media);
          await net.add('p1');
          await net.connect(['p0', 'p1']);
          final service = peer.service;
          addTearDown(net.dispose);
          addTearDown(() {
            if (!media.release.isCompleted) media.release.complete();
          });
          intercept = true;
          final voice = VoiceCallService(
            localDeviceId: 'p0',
            transport: _Transport(),
            media: _VoiceMedia(hardware),
            canOpenMedia: () => !service.mediaBusy,
          );
          media.hold = true;
          final recovery = service.reopenMedia();
          final failed = expectLater(
            recovery,
            throwsA(isA<TimeoutException>()),
          );
          await Future<void>.delayed(Duration.zero);
          expect(media.entered, isTrue);
          final frames = net.datagrams.length;
          await service.sendAudio(Uint8List.fromList([7]));
          expect(net.datagrams, hasLength(frames));
          var disposed = false;
          final disposing = change == 'dispose'
              ? service.dispose().whenComplete(() => disposed = true)
              : null;
          if (disposing != null) {
            timers.remove(5)!();
            await Future<void>.delayed(Duration.zero);
          }
          timers.remove(10)!();
          await failed;
          if (disposing != null) {
            expect(disposed, isFalse);
          } else {
            await expectLater(service.reopenMedia(), throwsStateError);
            await service.leave();
          }
          expect(service.mediaBusy, isTrue);
          await expectLater(voice.startOutgoing('p1'), throwsStateError);
          media.failClose = change == 'failed close';
          if (change == 'failure') {
            media.release.completeError(StateError('Open failed'));
          } else {
            media.release.complete();
          }
          await Future<void>.delayed(Duration.zero);
          await disposing;
          if (media.failClose) {
            expect(service.mediaBusy, isTrue);
            expect(hardware.owner, 'group');
            await expectLater(voice.startOutgoing('p1'), throwsStateError);
            media.failClose = false;
            await media.close();
          } else {
            expect(hardware.owner, isNull);
            expect(service.mediaBusy, isFalse);
            await voice.startOutgoing('p1');
            expect(hardware.owner, 'voice');
          }
          await voice.dispose();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (intercept &&
                (duration.inSeconds == 5 || duration.inSeconds == 10)) {
              timers[duration.inSeconds] = () {
                timer.cancel();
                zone.run(callback);
              };
            }
            return timer;
          },
        ),
      );
    });
  }

  test('failed group recovery releases a partly acquired device', () async {
    final hardware = _Hardware();
    final media = _LateGroupMedia(hardware);
    final net = FakeCallNetwork();
    addTearDown(net.dispose);
    final group = await net.add('p0', mediaOverride: media);
    await net.add('p1');
    await net.connect(['p0', 'p1']);
    media.failAfterOpen = true;
    await expectLater(group.service.reopenMedia(), throwsStateError);
    expect(hardware.owner, isNull);
    media.failAfterOpen = false;
    await group.service.reopenMedia();
    expect(hardware.owner, 'group');
  });

  test('active group ownership refuses a new 1:1 microphone', () async {
    final hardware = _Hardware();
    final net = FakeCallNetwork();
    final group = await net.add('p0', mediaOverride: _GroupMedia(hardware));
    await net.add('p1');
    final voice = VoiceCallService(
      localDeviceId: 'p0',
      transport: _Transport(),
      media: _VoiceMedia(hardware),
      canOpenMedia: () => !group.service.mediaBusy,
    );
    addTearDown(net.dispose);
    addTearDown(voice.dispose);
    await group.service.start('group');
    await expectLater(voice.startOutgoing('p1'), throwsStateError);
    expect(hardware.owner, 'group');
  });
}

class _Hardware {
  String? owner;
}

class _Transport implements VoiceCallSignalTransport {
  @override
  Future<void> send(VoiceCallSignal signal) async {}
}

class _GroupMedia extends FakeCallMedia {
  _GroupMedia(this.hardware);
  final _Hardware hardware;
  @override
  Future<void> open(String groupId) async {
    hardware.owner = 'group';
    await super.open(groupId);
  }

  @override
  Future<void> close() async {
    hardware.owner = null;
    await super.close();
  }
}

class _VoiceMedia implements VoiceCallMediaEngine {
  _VoiceMedia(this.hardware);
  final _Hardware hardware;
  Completer<void>? prepareGate;
  Completer<void>? closeGate;
  @override
  bool get available => true;
  @override
  Future<void> prepare() async {
    await prepareGate?.future;
    hardware.owner = 'voice';
  }

  @override
  Future<void> open({
    required String peerDeviceId,
    required bool outgoing,
  }) async {
    hardware.owner = 'voice';
  }

  @override
  Future<void> close() async {
    await closeGate?.future;
    hardware.owner = null;
  }

  @override
  Future<void> setMuted(bool muted) async {}
  @override
  Future<void> setNoiseSuppression(bool enabled) async {}
  @override
  Future<bool> setSpeakerphoneEnabled(bool enabled) async => false;
  @override
  Future<List<String>> availableOutputDevices() async => [];
  @override
  Future<void> selectOutputDevice(String name) async {}
}

class _RecoveryMedia extends _VoiceMedia {
  _RecoveryMedia(super.hardware);

  bool holdClose = false;
  bool holdOpen = false;
  bool failClose = false;
  int opens = 0;
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> close() async {
    if (holdClose) {
      holdClose = false;
      entered.complete();
      await release.future;
    }
    if (failClose) throw StateError('Close failed');
    await super.close();
  }

  @override
  Future<void> open({
    required String peerDeviceId,
    required bool outgoing,
  }) async {
    opens++;
    if (holdOpen) {
      holdOpen = false;
      entered.complete();
      await release.future;
    }
    await super.open(peerDeviceId: peerDeviceId, outgoing: outgoing);
  }
}

class _HeldDirectNoise extends _VoiceMedia {
  _HeldDirectNoise(this.settings) : super(_Hardware());
  final _HeldGroupNoise settings;

  @override
  Future<void> setNoiseSuppression(bool enabled) =>
      settings.setNoiseSuppression(enabled);
}

class _HeldGroupNoise extends FakeCallMedia {
  bool holdCorrection = false;
  final correcting = Completer<void>();
  final confirm = Completer<void>();
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> setNoiseSuppression(bool enabled) async {
    if (!enabled && !entered.isCompleted) {
      entered.complete();
      await release.future;
    }
    if (holdCorrection && enabled && release.isCompleted && !correcting.isCompleted) {
      correcting.complete();
      await confirm.future;
    }
    await super.setNoiseSuppression(enabled);
  }
}

class _HeldMuteMedia extends FakeCallMedia {
  final release = Completer<void>();

  @override
  Future<void> setMuted(bool value) async {
    await super.setMuted(value);
    if (value) await release.future;
  }
}

class _LateGroupMedia extends _GroupMedia {
  _LateGroupMedia(super.hardware);

  bool hold = false;
  bool failAfterOpen = false;
  bool entered = false;
  bool failClose = false;
  final release = Completer<void>();

  @override
  Future<void> open(String groupId) async {
    if (hold) {
      if (entered) throw ArgumentError('Concurrent open');
      entered = true;
      await release.future;
    }
    await super.open(groupId);
    if (failAfterOpen) throw StateError('Device setup failed');
  }

  @override
  Future<void> close() async {
    if (failClose) throw StateError('Close failed');
    await super.close();
  }
}
