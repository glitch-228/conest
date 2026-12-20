import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:conest/src/voice_call_service.dart';
import 'package:conest/src/feature_models.dart';
import 'support/fake_call_network.dart';

void main() {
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
