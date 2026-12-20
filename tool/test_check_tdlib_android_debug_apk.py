import hashlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).parent))
import check_tdlib_android_debug_apk as check
import check_tdlib_android_smoke as smoke


class ApkTests(unittest.TestCase):
    def test_smoke_options_require_json_values_and_terminal_marker(self):
        version = b'{"@type": "optionValueString", "value": "1.8.69"}'
        commit = b'{"@type":"optionValueString","value":"4c6377aa7386c39217878a9a56d581922ad37ca4"}'
        smoke.check(version + b'\n' + commit + b'\ntdlib_android_smoke_ok\n')
        for data in (version + b'\n' + commit, version.replace(b'1.8.69', b'other') + b'\n' + commit + b'\ntdlib_android_smoke_ok\n', b'x' * 8193):
            with self.assertRaises((ValueError, UnicodeError)):
                smoke.check(data)

    def test_exact_members_and_refusal_of_other_abi(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            artifact, apk = root / 'artifact.zip', root / 'app.apk'
            values = {'libtdjson.so': b'library', 'licenses/tdlib.txt': b'notice'}
            files = {name: ('unused', hashlib.sha256(value).hexdigest()) for name, value in values.items()}
            with zipfile.ZipFile(artifact, 'w') as archive:
                for name, value in values.items():
                    archive.writestr(name, value)
            def create_apk(extra=False):
                with zipfile.ZipFile(apk, 'w') as archive:
                    archive.writestr('lib/arm64-v8a/libtdjson.so', b'library')
                    archive.writestr('assets/tdlib-notices/tdlib.txt', b'notice')
                    if extra:
                        archive.writestr('lib/x86_64/libtdjson.so', b'other')
            def output(args, **kwargs):
                if 'aapt2' in args[0]:
                    return "package: name='dev.conest.conest.debug'"
                if 'apksigner' in args[0]:
                    return 'Signer #1 certificate SHA-256 digest: ' + 'a' * 64
                return 'report'
            with patch.object(check.staged, 'FILES', files), \
                 patch.object(check.staged, 'ARCHIVE_SHA256', check.sha(artifact.read_bytes())), \
                 patch.object(check.subprocess, 'run'), \
                 patch.object(check.subprocess, 'check_output', side_effect=output), \
                 patch.object(check.build, 'verify_reports', return_value=['libc.so']):
                create_apk()
                self.assertEqual(check.inspect(apk, artifact, root, 'a' * 64)['needed'], ['libc.so'])
                create_apk(extra=True)
                with self.assertRaises(ValueError):
                    check.inspect(apk, artifact, root, 'a' * 64)
                with zipfile.ZipFile(apk, 'w') as archive:
                    archive.writestr('lib/arm64-v8a/libtdjson.so', b'library')
                    archive.writestr('assets/tdlib-notices/tdlib.txt', b'changed')
                with self.assertRaises(ValueError):
                    check.inspect(apk, artifact, root, 'a' * 64)
                create_apk()
                with self.assertRaises(ValueError):
                    check.inspect(apk, artifact, root, 'b' * 64)


if __name__ == '__main__':
    unittest.main()
