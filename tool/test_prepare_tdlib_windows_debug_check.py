from pathlib import Path
import hashlib
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from tool import prepare_tdlib_windows_debug_check as package
sys.path.insert(0, str(Path(__file__).parent))
import probe_tdlib_windows_debug_check as probe


class PackageTests(unittest.TestCase):
    def test_probe_uses_exact_checked_package_and_notice(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'package.zip'
            with zipfile.ZipFile(path, 'w') as archive:
                archive.writestr(f'{package.ROOT}/tdjson.dll', b'library')
                archive.writestr(f'{package.ROOT}/licenses/tdlib/tdlib.txt', b'notice')
                archive.writestr(f'{package.ROOT}/TDLIB_VALIDATION_ONLY.txt', package.MARKER)
            expected = {'tdjson.dll': hashlib.sha256(b'library').hexdigest(),
                        'licenses/tdlib/tdlib.txt': hashlib.sha256(b'notice').hexdigest()}
            with patch.object(probe.sys, 'platform', 'win32'), patch.object(probe, 'HASHES', expected), \
                 patch.object(probe.subprocess, 'run') as run:
                probe.probe(path, package.digest(path))
                self.assertEqual(run.call_count, 1)
                with self.assertRaises(ValueError):
                    probe.probe(path, '0' * 64)
                self.assertEqual(run.call_count, 1)

    def test_exact_inputs_preserve_base_and_reject_tampering(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            base, td, result = root / 'base.zip', root / 'td.zip', root / 'result.zip'
            with zipfile.ZipFile(base, 'w') as archive:
                archive.writestr('conest-debug-windows-x64\\conest.exe', b'app')
                archive.writestr('conest-debug-windows-x64\\data\\app.so', b'data')
            with zipfile.ZipFile(td, 'w') as archive:
                archive.writestr('tdjson.dll', b'library')
                archive.writestr('licenses/tdlib.txt', b'notice')
            additions = {'tdjson.dll': 'tdjson.dll', 'licenses/tdlib.txt': 'licenses/tdlib/tdlib.txt'}
            with patch.object(package, 'BASE_SHA', package.digest(base)), \
                 patch.object(package, 'TD_SHA', package.digest(td)), \
                 patch.object(package, 'ADDED', additions):
                package.prepare(base, td, result)
                package.verify(base, td, result)
                with self.assertRaises(ValueError):
                    package.prepare(base, td, result)
                alternate = root / 'alternate.zip'
                with zipfile.ZipFile(result) as original, zipfile.ZipFile(alternate, 'w') as changed:
                    for info in original.infolist():
                        name = info.filename
                        if name.endswith('/tdjson.dll'):
                            name = name[:-3] + 'DLL'
                        changed.writestr(name, original.read(info))
                with self.assertRaises(ValueError):
                    package.verify(base, td, alternate)
                alternate.unlink()
                with zipfile.ZipFile(result) as original, zipfile.ZipFile(alternate, 'w') as changed:
                    for info in original.infolist():
                        name = info.filename
                        if name.endswith('/tdjson.dll'):
                            name += '/'
                        changed.writestr(name, original.read(info))
                with self.assertRaises(ValueError):
                    package.verify(base, td, alternate)
                with zipfile.ZipFile(result, 'a') as archive:
                    archive.writestr('conest-debug-windows-x64/extra', b'extra')
                with self.assertRaises(ValueError):
                    package.verify(base, td, result)

    def test_rejects_case_collision_and_parent_traversal(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'bad.zip'
            for entries in (
                ['conest-debug-windows-x64/A', 'conest-debug-windows-x64/a'],
                ['conest-debug-windows-x64/../other'],
            ):
                with zipfile.ZipFile(path, 'w') as archive:
                    for entry in entries:
                        archive.writestr(entry, b'x')
                with zipfile.ZipFile(path) as archive, self.assertRaises(ValueError):
                    package.inventory(archive)


if __name__ == '__main__':
    unittest.main()
