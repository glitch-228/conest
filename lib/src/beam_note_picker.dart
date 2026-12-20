import 'dart:typed_data';

const int beamNoteMaxPackageBytes = 16 * 1024;
const String beamNoteFileName = 'Conest.beam';

/// Explicitly selected files only. Cancellation returns null. A reader must
/// enforce the size limit on actual bytes, even if the source misreports size.
abstract interface class BeamNotePicker {
  Future<BeamNoteDestination?> chooseDestination();
  Future<Uint8List?> chooseSource(bool Function() current);
}

/// Single-use grant for a fresh file. Retire on write, failure or discard.
/// Check current() immediately before handing bytes to the OS. An issued write
/// is irreversible. Discard drops the grant without deleting anything.
abstract interface class BeamNoteDestination {
  Future<void> write(Uint8List bytes, bool Function() current);
  Future<void> discard();
}
