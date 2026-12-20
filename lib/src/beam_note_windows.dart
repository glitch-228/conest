import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'beam_note_picker.dart';

typedef _Select = Future<String?> Function();
typedef _Read = Future<Uint8List> Function(String);
typedef _Write = Future<void> Function(String, Uint8List);

/// Explicit Windows picker; the selected file is never overwritten or deleted.
/// Redirected and synced destinations cannot be ruled out by path checks.
final class WindowsBeamNotePicker implements BeamNotePicker {
  const WindowsBeamNotePicker()
    : _selectDestination = null,
      _selectSource = null,
      _read = null,
      _write = null,
      _prepare = null,
      _windows = null;

  @visibleForTesting
  const WindowsBeamNotePicker.testing({
    required Future<String?> Function() selectDestination,
    required Future<String?> Function() selectSource,
    required Future<Uint8List> Function(String) read,
    required Future<void> Function(String, Uint8List) write,
    Future<void> Function()? prepare,
    bool windows = true,
  }) : _selectDestination = selectDestination,
       _selectSource = selectSource,
       _read = read,
       _write = write,
       _prepare = prepare,
       _windows = windows;

  final _Select? _selectDestination;
  final _Select? _selectSource;
  final _Read? _read;
  final _Write? _write;
  final Future<void> Function()? _prepare;
  final bool? _windows;

  void _requireWindows() {
    if (!(_windows ?? Platform.isWindows)) {
      throw UnsupportedError('This file chooser is unavailable.');
    }
  }

  @override
  Future<BeamNoteDestination?> chooseDestination() async {
    _requireWindows();
    try {
      final selected =
          await (_selectDestination?.call() ??
              FilePicker.saveFile(
                fileName: beamNoteFileName,
                type: FileType.custom,
                allowedExtensions: const ['beam'],
                lockParentWindow: true,
              ));
      return selected == null
          ? null
          : _WindowsDestination(selected, _write, _prepare);
    } catch (_) {
      throw StateError('Unable to choose a destination.');
    }
  }

  @override
  Future<Uint8List?> chooseSource(bool Function() current) async {
    _requireWindows();
    try {
      final selected = await (_selectSource?.call() ?? _chooseSource());
      if (selected == null) return null;
      if (!current()) throw StateError('Selection changed.');
      final bytes =
          await (_read?.call(selected) ?? _readOnWorker(selected, current));
      if (bytes.length > beamNoteMaxPackageBytes || !current()) {
        throw StateError('Selection changed or file is too large.');
      }
      return Uint8List.fromList(bytes);
    } catch (_) {
      throw StateError('Unable to read the selected file.');
    }
  }

  static Future<String?> _chooseSource() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['beam'],
      withData: false,
      lockParentWindow: true,
    );
    if (result == null) return null;
    if (result.files.length != 1 || result.files.single.path == null) {
      throw StateError('Invalid selection.');
    }
    return result.files.single.path;
  }
}

final class _WindowsDestination implements BeamNoteDestination {
  _WindowsDestination(this._path, this._write, this._prepare);
  String? _path;
  final _Write? _write;
  final Future<void> Function()? _prepare;

  @override
  Future<void> write(Uint8List bytes, bool Function() current) async {
    final selected = _path;
    _path = null; // Retire before any callback or asynchronous work.
    if (selected == null ||
        bytes.isEmpty ||
        bytes.length > beamNoteMaxPackageBytes) {
      throw StateError('The destination is unavailable.');
    }
    final frozen = Uint8List.fromList(bytes);
    if (!current()) throw StateError('Selection changed.');
    try {
      if (_write case final write?) {
        await _prepare?.call();
        if (!current()) throw StateError('Selection changed.');
        await write(selected, frozen);
      } else {
        await _writeOnWorker(selected, frozen, current);
      }
    } catch (_) {
      // Creation can already have occurred. Never remove an unknown file.
      throw StateError('Unable to save the selected file.');
    }
  }

  @override
  Future<void> discard() async {
    _path = null;
  }
}

final class _WindowsFileApi {
  _WindowsFileApi() : _kernel = DynamicLibrary.open('kernel32.dll');
  final DynamicLibrary _kernel;
  late final _open = _kernel
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  late final _close = _kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  late final _read = _kernel
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint32>,
          Pointer<Void>,
        ),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
      >('ReadFile');
  late final _write = _kernel
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint32>,
          Pointer<Void>,
        ),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)
      >('WriteFile');
  late final _finalPath = _kernel
      .lookupFunction<
        Uint32 Function(IntPtr, Pointer<Utf16>, Uint32, Uint32),
        int Function(int, Pointer<Utf16>, int, int)
      >('GetFinalPathNameByHandleW');
  late final _drive = _kernel
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetDriveTypeW');
  late final _attributes = _kernel
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetFileAttributesW');

  int open(String name, {required bool create, bool directory = false}) {
    final n = name.toNativeUtf16();
    try {
      final handle = _open(
        n,
        directory ? 0 : (create ? 0x40000000 : 0x80000000),
        directory || !create ? 7 : 0,
        nullptr,
        create ? 1 : 3,
        directory ? 0x02000000 : 0x80,
        0,
      );
      if (handle == -1 || handle == 0) throw StateError('File unavailable.');
      return handle;
    } finally {
      calloc.free(n);
    }
  }

  String localFinalPath(int handle) {
    final buffer = calloc<Uint16>(32768).cast<Utf16>();
    try {
      final length = _finalPath(handle, buffer, 32768, 0);
      if (length == 0 || length >= 32768) throw StateError('File unavailable.');
      final name = buffer.toDartString(length: length);
      if (!RegExp(r'^\\\\\?\\[A-Za-z]:\\').hasMatch(name)) {
        throw StateError('File unavailable.');
      }
      final root = name.substring(4, 7).toNativeUtf16();
      try {
        final type = _drive(root);
        if (type != 2 && type != 3 && type != 6) {
          throw StateError('File unavailable.');
        }
      } finally {
        calloc.free(root);
      }
      return name.toLowerCase();
    } finally {
      calloc.free(buffer);
    }
  }

  void requireLocalDrive(String selected) {
    final root = selected.substring(0, 3).toNativeUtf16();
    try {
      final type = _drive(root);
      if (type != 2 && type != 3 && type != 6) {
        throw StateError('File unavailable.');
      }
    } finally {
      calloc.free(root);
    }
  }

  void requirePlainFile(String selected) {
    final name = selected.toNativeUtf16();
    try {
      final attributes = _attributes(name);
      if (attributes == 0xffffffff || (attributes & 0x410) != 0) {
        throw StateError('File unavailable.');
      }
    } finally {
      calloc.free(name);
    }
  }

  void requirePlainParent(String parent) {
    final n = parent.toNativeUtf16();
    try {
      final attributes = _attributes(n);
      if (attributes == 0xffffffff ||
          (attributes & 0x400) != 0 ||
          (attributes & 0x10) == 0) {
        throw StateError('File unavailable.');
      }
    } finally {
      calloc.free(n);
    }
  }
}

@visibleForTesting
void validateWindowsBeamPath(String selected) {
  // Refuse device namespaces, UNC, ADS and ambiguous Windows name spellings
  // before making any filesystem call.
  if (!RegExp(r'^[A-Za-z]:\\').hasMatch(selected) || selected.contains('/')) {
    throw StateError('File unavailable.');
  }
  final parts = selected.substring(3).split('\\');
  final reserved = RegExp(
    r'^(con|prn|aux|nul|conin\$|conout\$|clock\$|com[1-9¹²³]|lpt[1-9¹²³]) *(?:\..*)?$',
    caseSensitive: false,
  );
  for (final part in parts) {
    if (part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.endsWith('.') ||
        part.endsWith(' ') ||
        part.contains(RegExp(r'[\x00-\x1f<>:"|?*]')) ||
        reserved.hasMatch(part)) {
      throw StateError('File unavailable.');
    }
  }
}

void _validateSelected(String selected, _WindowsFileApi api) {
  validateWindowsBeamPath(selected);
  api.requireLocalDrive(selected);
  final ancestors = <String>[];
  var ancestor = path.windows.dirname(selected);
  while (true) {
    ancestors.add(ancestor);
    final next = path.windows.dirname(ancestor);
    if (next == ancestor) break;
    ancestor = next;
  }
  for (final item in ancestors.reversed) {
    api.requirePlainParent(item);
  }
}

String _expectedFile(String parent, String leaf) =>
    '${parent.endsWith('\\') ? parent : '$parent\\'}${leaf.toLowerCase()}';

Uint8List _readFile(String selected) {
  final api = _WindowsFileApi();
  _validateSelected(selected, api);
  api.requirePlainFile(selected);
  final directory = api.open(
    path.windows.dirname(selected),
    create: false,
    directory: true,
  );
  try {
    final expected = _expectedFile(
      api.localFinalPath(directory),
      path.windows.basename(selected),
    );
    final handle = api.open(selected, create: false);
    try {
      final buffer = calloc<Uint8>(beamNoteMaxPackageBytes + 1);
      final read = calloc<Uint32>();
      try {
        if (api.localFinalPath(handle) != expected) {
          throw StateError('File unavailable.');
        }
        var total = 0;
        while (total <= beamNoteMaxPackageBytes) {
          if (api._read(
                handle,
                buffer + total,
                beamNoteMaxPackageBytes + 1 - total,
                read,
                nullptr,
              ) ==
              0) {
            throw StateError('File unavailable.');
          }
          if (read.value == 0) break;
          total += read.value;
        }
        if (total > beamNoteMaxPackageBytes) {
          throw StateError('File unavailable.');
        }
        return Uint8List.fromList(buffer.asTypedList(total));
      } finally {
        calloc.free(buffer);
        calloc.free(read);
      }
    } finally {
      api._close(handle);
    }
  } finally {
    api._close(directory);
  }
}

// A blocked native call keeps its lease. Do not start more workers until its
// isolate has actually exited, even if its caller already timed out.
Object? _nativeWorkerLease;
Future<void> _spawnExclusive(
  void Function(List<Object>) entry,
  List<Object> args,
  SendPort errors,
) async {
  if (_nativeWorkerLease != null) throw StateError('File operation is busy.');
  final token = Object();
  _nativeWorkerLease = token;
  final exited = ReceivePort();
  exited.listen((_) {
    if (identical(_nativeWorkerLease, token)) _nativeWorkerLease = null;
    exited.close();
  });
  try {
    await Isolate.spawn(entry, args, onError: errors, onExit: exited.sendPort);
  } catch (_) {
    if (identical(_nativeWorkerLease, token)) _nativeWorkerLease = null;
    exited.close();
    rethrow;
  }
}

Future<Uint8List> _readOnWorker(
  String selected,
  bool Function() current,
) async {
  final replies = ReceivePort();
  final events = StreamIterator<dynamic>(replies);
  try {
    await _spawnExclusive(_prepareRead, [
      replies.sendPort,
      selected,
    ], replies.sendPort);
    if (!await events.moveNext().timeout(const Duration(seconds: 30)) ||
        events.current is! SendPort) {
      throw StateError('File unavailable.');
    }
    final grant = events.current as SendPort;
    if (!current()) {
      grant.send(false);
      throw StateError('Selection changed.');
    }
    grant.send(true);
    if (!await events.moveNext().timeout(const Duration(seconds: 30)) ||
        events.current is! Uint8List) {
      throw StateError('File unavailable.');
    }
    return events.current as Uint8List;
  } finally {
    await events.cancel();
    replies.close();
  }
}

Future<void> _prepareRead(List<Object> args) async {
  final reply = args[0] as SendPort;
  final grant = ReceivePort();
  try {
    reply.send(grant.sendPort);
    if (await grant.first.timeout(const Duration(seconds: 30)) != true) return;
    reply.send(_readFile(args[1] as String));
  } finally {
    grant.close();
  }
}

// The worker owns the new handle. The main isolate grants ciphertext only
// after a final current-owner check; a granted write may finish after revocation.
Future<void> _writeOnWorker(
  String selected,
  Uint8List bytes,
  bool Function() current,
) async {
  final replies = ReceivePort();
  final events = StreamIterator<dynamic>(replies);
  try {
    await _spawnExclusive(_prepareWrite, [
      replies.sendPort,
      selected,
    ], replies.sendPort);
    if (!await events.moveNext().timeout(const Duration(seconds: 30)) ||
        events.current is! SendPort) {
      throw StateError('File unavailable.');
    }
    final grant = events.current as SendPort;
    if (!current()) {
      grant.send(null);
      throw StateError('Selection changed.');
    }
    grant.send(bytes);
    if (!await events.moveNext().timeout(const Duration(seconds: 30)) ||
        events.current != true) {
      throw StateError('File unavailable.');
    }
  } finally {
    await events.cancel();
    replies.close();
  }
}

Future<void> _prepareWrite(List<Object> args) async {
  final reply = args[0] as SendPort;
  final selected = args[1] as String;
  final api = _WindowsFileApi();
  _validateSelected(selected, api);
  final parent = path.windows.dirname(selected);
  final leaf = path.windows.basename(selected);
  final directory = api.open(parent, create: false, directory: true);
  try {
    final expectedParent = api.localFinalPath(directory);
    final handle = api.open(selected, create: true);
    try {
      final actual = api.localFinalPath(handle);
      if (actual != _expectedFile(expectedParent, leaf)) {
        throw StateError('File unavailable.');
      }
      final grant = ReceivePort();
      try {
        reply.send(grant.sendPort);
        final value = await grant.first.timeout(const Duration(seconds: 30));
        if (value is! Uint8List ||
            value.isEmpty ||
            value.length > beamNoteMaxPackageBytes) {
          return;
        }
        final data = calloc<Uint8>(value.length)
          ..asTypedList(value.length).setAll(0, value);
        final written = calloc<Uint32>();
        try {
          var total = 0;
          while (total < value.length) {
            if (api._write(
                      handle,
                      data + total,
                      value.length - total,
                      written,
                      nullptr,
                    ) ==
                    0 ||
                written.value == 0) {
              throw StateError('File unavailable.');
            }
            total += written.value;
          }
        } finally {
          calloc.free(data);
          calloc.free(written);
        }
      } finally {
        grant.close();
      }
    } finally {
      if (api._close(handle) == 0) throw StateError('File unavailable.');
    }
  } finally {
    if (api._close(directory) == 0) throw StateError('File unavailable.');
  }
  reply.send(true);
}
