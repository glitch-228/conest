import 'dart:io';

import 'package:disk_space_2/disk_space_2.dart';
import 'package:flutter/services.dart';

const _diskSpaceChannel = MethodChannel('disk_space_2');

Future<({double freeMiB, double totalMiB})?> probeCapacity(String path) async {
  final free = await DiskSpace.getFreeDiskSpaceForPath(path);
  if (free == null) return null;
  // The desktop plugin implements this method even though its Dart wrapper
  // does not expose it. The generic total uses the Desktop or home volume,
  // which may differ from the volume holding the requested path.
  final total = Platform.isWindows || Platform.isLinux
      ? await _diskSpaceChannel.invokeMethod<double>(
          'getTotalDiskSpaceForPath',
          {'path': path},
        )
      : await DiskSpace.getTotalDiskSpace;
  if (total == null) return null;
  return (freeMiB: free, totalMiB: total);
}
