import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// Test-only, synchronous codec fixture. No device discovery or audio I/O.
/// Call capture supplies six 20 ms frames of a single tone. At the receiving
/// end decode the actual packets and measure their energy at that frequency.
final class SyntheticOpus {
  static const _rate = 48000;
  static const _samples = 960;
  static const _limit = 1096;
  static const count = 6;
  static final _lib = DynamicLibrary.open('libopus.so.0');

  static bool get available {
    if (!Platform.isLinux) return false;
    try {
      return _lib.providesSymbol('opus_encoder_init');
    } on ArgumentError {
      return false;
    }
  }

  static int _size(String name) {
    final size = _lib.lookupFunction<Int32 Function(Int32), int Function(int)>(
      name,
    )(1);
    if (size <= 0 || size > 1024 * 1024) throw StateError('Opus state size');
    return size;
  }

  static List<Uint8List> tone(int hz) => using((arena) {
    final encoder = arena<Uint8>(_size('opus_encoder_get_size'));
    final init = _lib
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, Int32, Int32),
          int Function(Pointer<Uint8>, int, int, int)
        >('opus_encoder_init');
    final encode = _lib
        .lookupFunction<
          Int32 Function(
            Pointer<Uint8>,
            Pointer<Int16>,
            Int32,
            Pointer<Uint8>,
            Int32,
          ),
          int Function(Pointer<Uint8>, Pointer<Int16>, int, Pointer<Uint8>, int)
        >('opus_encode');
    const voip = 2048;
    if (init(encoder, _rate, 1, voip) != 0) throw StateError('Opus encoder');
    final pcm = arena<Int16>(_samples);
    final packet = arena<Uint8>(_limit);
    return List.generate(count, (frame) {
      for (var i = 0; i < _samples; i++) {
        final phase = 2 * pi * hz * (frame * _samples + i) / _rate;
        pcm[i] = (12000 * sin(phase)).round();
      }
      final n = encode(encoder, pcm, _samples, packet, _limit);
      if (n <= 0 || n > _limit) throw StateError('Opus packet');
      return Uint8List.fromList(packet.asTypedList(n));
    });
  });

  // Fraction of signal energy at the requested frequency (50 Hz bin).
  static double energyAt(int hz, List<Uint8List> packets) => using((arena) {
    if (packets.length != count || hz % 50 != 0) throw ArgumentError();
    final decoder = arena<Uint8>(_size('opus_decoder_get_size'));
    final init = _lib
        .lookupFunction<
          Int32 Function(Pointer<Uint8>, Int32, Int32),
          int Function(Pointer<Uint8>, int, int)
        >('opus_decoder_init');
    final decode = _lib
        .lookupFunction<
          Int32 Function(
            Pointer<Uint8>,
            Pointer<Uint8>,
            Int32,
            Pointer<Int16>,
            Int32,
            Int32,
          ),
          int Function(
            Pointer<Uint8>,
            Pointer<Uint8>,
            int,
            Pointer<Int16>,
            int,
            int,
          )
        >('opus_decode');
    if (init(decoder, _rate, 1) != 0) throw StateError('Opus decoder');
    final pcm = arena<Int16>(_samples);
    final packet = arena<Uint8>(_limit);
    var signal = 0.0, total = 0.0;
    for (final (index, bytes) in packets.indexed) {
      if (bytes.isEmpty || bytes.length > _limit) throw ArgumentError();
      packet.asTypedList(bytes.length).setAll(0, bytes);
      if (decode(decoder, packet, bytes.length, pcm, _samples, 0) != _samples) {
        throw StateError('Expected a 20 ms Opus frame');
      }
      if (index == 0) continue; // codec startup delay
      var x = 0.0, y = 0.0;
      for (var i = 0; i < _samples; i++) {
        final phase = 2 * pi * hz * i / _rate;
        final sample = pcm[i].toDouble();
        x += sample * cos(phase);
        y += sample * sin(phase);
        total += sample * sample;
      }
      signal += 2 * (x * x + y * y) / _samples;
    }
    return total == 0 ? 0.0 : signal / total;
  });
}
