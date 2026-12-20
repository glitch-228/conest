import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Tiny, one-shot public control files in a private runner-created directory.
/// Never reopen a selected output or replace/delete an existing entry.
Future<void> publishProbeControl(
  Directory root,
  String name,
  Uint8List bytes,
) async {
  if (!const {'ready', 'armed', 'result'}.contains(name) ||
      bytes.isEmpty ||
      bytes.length > 1024) {
    throw StateError('Invalid probe output');
  }
  if (Platform.isAndroid) {
    final ok = await const MethodChannel(
      'conest/usb-probe',
    ).invokeMethod<bool>('publish', {'name': name, 'bytes': bytes});
    if (ok != true) throw StateError('Cannot publish control');
    return;
  }
  if (!Platform.isWindows) throw UnsupportedError('Probe platform');
  _writeNew(p.join(root.path, '$name.json'), bytes);
}

void _writeNew(String path, Uint8List bytes) {
  final dll = DynamicLibrary.open('kernel32.dll');
  final create = dll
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
  final write = dll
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
  final close = dll.lookupFunction<Int32 Function(IntPtr), int Function(int)>(
    'CloseHandle',
  );
  using((arena) {
    final file = path.toNativeUtf16(allocator: arena);
    final data = arena<Uint8>(bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    final count = arena<Uint32>();
    // GENERIC_WRITE, no sharing, CREATE_NEW, FILE_ATTRIBUTE_NORMAL.
    final handle = create(file, 0x40000000, 0, nullptr, 1, 0x80, 0);
    if (handle == -1) throw StateError('Cannot create control');
    try {
      if (write(handle, data, bytes.length, count, nullptr) == 0 ||
          count.value != bytes.length) {
        throw StateError('Incomplete control');
      }
    } finally {
      if (close(handle) == 0) throw StateError('Could not close control');
    }
  });
}
