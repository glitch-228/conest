import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from tool import stage_tdlib_android_debug as stage


class StageTests(unittest.TestCase):
    def test_exact_input_and_no_overwrite(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = root / 'source.zip'
            with zipfile.ZipFile(source, 'w') as archive:
                archive.writestr('libtdjson.so', b'synthetic')
            files = {'libtdjson.so': ('jni/arm64-v8a/libtdjson.so', hashlib.sha256(b'synthetic').hexdigest())}
            with patch.object(stage, 'ARCHIVE_SHA256', stage.sha(source.read_bytes())), patch.object(stage, 'FILES', files):
                output = root / 'stage'
                stage.stage(source, output)
                self.assertEqual((output / files['libtdjson.so'][0]).read_bytes(), b'synthetic')
                with self.assertRaises(ValueError):
                    stage.stage(source, output)

    def test_rejects_bad_digest_and_unexpected_member_without_output(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = root / 'source.zip'
            with zipfile.ZipFile(source, 'w') as archive:
                archive.writestr('libtdjson.so', b'synthetic')
                archive.writestr('extra', b'extra')
            output = root / 'stage'
            with self.assertRaises(ValueError):
                stage.stage(source, output)
            with patch.object(stage, 'ARCHIVE_SHA256', stage.sha(source.read_bytes())):
                with self.assertRaises(ValueError):
                    stage.stage(source, output)
            self.assertFalse(output.exists())


if __name__ == '__main__':
    unittest.main()
