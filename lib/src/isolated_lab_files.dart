/// One direct fixture of each scheduled size from each approved lab peer.
/// This grant is process-local and never changes the profile's download policy.
final class IsolatedLabFiles {
  IsolatedLabFiles._(this._peers, this._sizes);

  final Map<String, String> _peers;
  final Set<int> _sizes;
  final _received = <(String, int)>{};

  static IsolatedLabFiles? afterPairing(
    String phase,
    Map<String, String> approvedKeys,
  ) {
    if (!const bool.fromEnvironment('CONEST_ISOLATED_LAB')) return null;
    if (approvedKeys.length != 2 ||
        approvedKeys.keys.contains('') ||
        approvedKeys.values.contains('') ||
        approvedKeys.values.toSet().length != 2) {
      return null;
    }
    const mib = 1024 * 1024;
    final sizes = switch (phase) {
      'files' => const {64 * 1024, mib, 8 * mib},
      'burst' => const {mib, 10 * mib, 50 * mib},
      _ => null,
    };
    return sizes == null
        ? null
        : IsolatedLabFiles._(Map.unmodifiable(approvedKeys), sizes);
  }

  bool take({
    required String deviceId,
    required String? signingKey,
    required String fileName,
    required String mimeType,
    required int bytes,
  }) =>
      signingKey != null &&
      _peers[deviceId] == signingKey &&
      _sizes.contains(bytes) &&
      fileName == 'lab-$bytes.bin' &&
      mimeType == 'application/octet-stream' &&
      _received.add((deviceId, bytes));
}
