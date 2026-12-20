import 'package:flutter_test/flutter_test.dart';
import 'package:conest/src/voice_call_service.dart';

void main() {
  test(
    'saved noise preference is applied on open and toggles immediately',
    () async {
      final media = _Media();
      final service = VoiceCallService(
        localDeviceId: 'alice',
        transport: _Transport(),
        media: media,
        noiseSuppressionEnabled: false,
      );
      final call = await service.startOutgoing('bob');
      await service.onAccepted(callId: call.callId);
      expect(media.noise, [false]);
      await service.setNoiseSuppression(true);
      expect(media.noise, [false, true]);
      await service.dispose();
    },
  );
  for (final change in ['release', 'mute', 'unstable', 'failure']) {
    test('recovery confirms current microphone state after $change', () async {
      final media = _RecoverySettings();
      final service = VoiceCallService(
        localDeviceId: 'alice',
        transport: _Transport(),
        media: media,
      );
      addTearDown(service.dispose);
      final call = await service.startOutgoing('bob');
      await service.onAccepted(callId: call.callId);
      var pttMuted = false;
      media.onMute = () async {
        expect(service.recoveryMutePending, isTrue);
        await service.reconnecting(callId: call.callId);
        service.noteMediaReceived(call.callId);
        expect(service.recoveryMutePending, isTrue);
        if (change == 'mute') {
          media.onMute = null;
          await service.toggleMute();
        } else if (change == 'failure') {
          throw StateError('Mute unavailable');
        } else {
          pttMuted = change == 'release' || !pttMuted;
        }
      };
      final moving = service.reopenMedia(pushToTalkMuted: () => pttMuted);
      if (change == 'failure' || change == 'unstable') {
        await expectLater(moving, throwsStateError);
        expect(service.recoveryMutePending, isTrue);
        expect(media.mutes.length, lessThanOrEqualTo(2));
        media.onMute = null;
        await service.reopenMedia(pushToTalkMuted: () => true);
      } else {
        await moving;
      }
      expect(service.recoveryMutePending, isFalse);
      expect(media.mutes.last, isTrue);
    });
  }
}

class _Transport implements VoiceCallSignalTransport {
  @override
  Future<void> send(VoiceCallSignal signal) async {}
}

class _Media implements VoiceCallMediaEngine {
  final noise = <bool>[];
  @override
  bool get available => true;
  @override
  Future<void> prepare() async {}
  @override
  Future<void> open({
    required String peerDeviceId,
    required bool outgoing,
  }) async {}
  @override
  Future<void> setMuted(bool muted) async {}
  @override
  Future<void> setNoiseSuppression(bool enabled) async {
    noise.add(enabled);
  }

  @override
  Future<bool> setSpeakerphoneEnabled(bool enabled) async => false;
  @override
  Future<List<String>> availableOutputDevices() async => [];
  @override
  Future<void> selectOutputDevice(String name) async {}
  @override
  Future<void> close() async {}
}

class _RecoverySettings extends _Media {
  Future<void> Function()? onMute;
  final mutes = <bool>[];

  @override
  Future<void> setMuted(bool muted) async {
    await onMute?.call();
    mutes.add(muted);
  }
}
