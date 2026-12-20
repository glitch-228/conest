import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'beam_note_picker.dart';

/// The native activity owns the URI. Dart receives only a one-use ticket.
final class AndroidBeamNotePicker implements BeamNotePicker {
  const AndroidBeamNotePicker({
    this.channel = const MethodChannel('dev.conest.conest/system'),
  });

  final MethodChannel channel;

  Future<String?> _pick(bool save) async {
    final ticket = await channel.invokeMethod<String>('pickBeamNote', {
      'save': save,
    });
    if (ticket == null) return null;
    // Activity results can arrive before Flutter regains focus.
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      final ready = Completer<void>();
      final listener = AppLifecycleListener(
        onResume: () {
          if (!ready.isCompleted) ready.complete();
        },
      );
      try {
        await ready.future.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        await _discard(channel, ticket);
        return null;
      } finally {
        listener.dispose();
      }
    }
    return ticket;
  }

  @override
  Future<BeamNoteDestination?> chooseDestination() async {
    final ticket = await _pick(true);
    return ticket == null ? null : _AndroidDestination(channel, ticket);
  }

  @override
  Future<Uint8List?> chooseSource(bool Function() current) async {
    final ticket = await _pick(false);
    if (ticket == null) return null;
    try {
      if (!current()) return null;
      final data = await channel.invokeMethod<Uint8List>('readBeamNote', {
        'ticket': ticket,
      });
      if (!current()) return null;
      if (data == null ||
          data.isEmpty ||
          data.length > beamNoteMaxPackageBytes) {
        throw const FormatException('Invalid Beam file');
      }
      return data;
    } finally {
      await _discard(channel, ticket);
    }
  }
}

Future<void> _discard(MethodChannel channel, String ticket) =>
    channel.invokeMethod<void>('discardBeamNote', {'ticket': ticket});

final class _AndroidDestination implements BeamNoteDestination {
  _AndroidDestination(this.channel, this.ticket);
  final MethodChannel channel;
  final String ticket;
  bool _used = false;

  @override
  Future<void> discard() async {
    if (_used) return;
    _used = true;
    await _discard(channel, ticket);
  }

  @override
  Future<void> write(Uint8List bytes, bool Function() current) async {
    if (_used) throw StateError('Expired Beam file');
    _used = true;
    try {
      if (bytes.isEmpty ||
          bytes.length > beamNoteMaxPackageBytes ||
          !current()) {
        throw StateError('Invalid Beam file');
      }
      final saved = await channel.invokeMethod<bool>('writeBeamNote', {
        'ticket': ticket,
        'bytes': bytes,
      });
      if (saved != true) throw StateError('Beam note save failed');
    } finally {
      await _discard(channel, ticket);
    }
  }
}
