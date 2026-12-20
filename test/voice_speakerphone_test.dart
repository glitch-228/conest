import 'package:conest/src/platform_bridge.dart';
import 'package:conest/src/voice_call_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  test('Android speaker routing reports the applied state', () async {
    const channel = MethodChannel('test/voice-speakerphone');
    final messenger = binding.defaultBinaryMessenger;
    final requests = <bool>[];
    bool? response;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setVoiceCallSpeakerphoneEnabled');
      requests.add((call.arguments as Map)['enabled'] as bool);
      return response;
    });
    final bridge = _Bridge(channel);
    bridge.android = false;
    response = false;
    expect(await bridge.setVoiceCallSpeakerphoneEnabled(false), isFalse);
    expect(requests, isEmpty);
    bridge.android = true;
    final service = VoiceCallService(
      localDeviceId: 'alice',
      transport: _Transport(),
      media: PlatformVoiceCallMediaEngine(bridge),
    );
    final call = await service.startOutgoing('bob');
    await service.onAccepted(callId: call.callId);
    response = true;
    await service.toggleSpeakerphone();
    expect(service.active!.speakerphoneEnabled, isTrue);
    await service.reopenMedia();
    expect(requests, [true, true]);
    requests.clear();
    response = false;
    await service.toggleSpeakerphone();
    expect(service.active!.speakerphoneEnabled, isFalse);
    await expectLater(service.toggleSpeakerphone(), throwsStateError);
    expect(service.active!.speakerphoneEnabled, isFalse);
    response = true;
    await service.toggleSpeakerphone();
    await expectLater(service.toggleSpeakerphone(), throwsStateError);
    response = null;
    await expectLater(service.toggleSpeakerphone(), throwsStateError);
    expect(service.active!.speakerphoneEnabled, isTrue);
    expect(requests, [false, true, true, false, false]);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'audio_not_open');
    });
    await expectLater(
      service.toggleSpeakerphone(),
      throwsA(isA<PlatformException>()),
    );
    expect(service.active!.speakerphoneEnabled, isTrue);
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw MissingPluginException();
    });
    await expectLater(service.toggleSpeakerphone(), throwsStateError);
    expect(service.active!.speakerphoneEnabled, isTrue);
    await service.reopenMedia();
    expect(service.active!.speakerphoneEnabled, isFalse);
    expect(service.recoveryMutePending, isFalse);
    messenger.setMockMethodCallHandler(channel, null);
    await service.dispose();
  });
}

class _Bridge extends PlatformBridge {
  _Bridge(MethodChannel channel) : super(channel: channel);

  bool android = true;
  @override
  bool get runsOnAndroid => android;
  @override
  bool get supportsVoiceCallMedia => true;
  @override
  Future<void> prepareVoiceCallMedia() async {}
  @override
  Future<bool> openVoiceCallMedia({
    required String peerDeviceId,
    required bool outgoing,
  }) async => true;
  @override
  Future<void> setVoiceCallMuted(bool muted) async {}
  @override
  Future<void> setVoiceCallNoiseSuppression(bool enabled) async {}
  @override
  Future<void> closeVoiceCallMedia() async {}
}

class _Transport implements VoiceCallSignalTransport {
  @override
  Future<void> send(VoiceCallSignal signal) async {}
}
