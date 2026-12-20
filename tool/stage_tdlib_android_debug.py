#!/usr/bin/env python3
"""Stage the reviewed CI 50663851900 Android library for an opt-in debug APK."""
import argparse
import hashlib
import io
from pathlib import Path
import zipfile

ARCHIVE_SHA256 = '0664bf8fcb201bd82d08852b15e6f9d7db192aeb1d670be23df8147842c36ba3'
FILES = {
    'libtdjson.so': ('jni/arm64-v8a/libtdjson.so', '4130e05fcf2f4ec2e23987b7f085b19d1457c2a0e140743c36aa430be3308e8c'),
    'licenses/openssl.txt': ('assets/tdlib-notices/openssl.txt', '7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a'),
    'licenses/android-ndk.txt': ('assets/tdlib-notices/android-ndk.txt', 'faf0dc52cf6ce9ab09a04b0c074a378dd2565ee1ed9bc1179d83793bcdba012e'),
    'licenses/tdlib.txt': ('assets/tdlib-notices/tdlib.txt', 'c9bff75738922193e67fa726fa225535870d2aa1059f91452c411736284ad566'),
    'manifest.json': ('assets/tdlib-notices/manifest.json', '2712fe4e0829e9b1dc31a9dbe2881175d9e1ecf5564bd1dbaae4514b31d63101'),
}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def stage(archive, output):
    archive, output = Path(archive), Path(output)
    if output.exists() or output.is_symlink():
        raise ValueError('Stage already exists')
    with archive.open('rb') as stream:
        data = stream.read(64 * 1024 * 1024 + 1)
    if len(data) > 64 * 1024 * 1024 or sha(data) != ARCHIVE_SHA256:
        raise ValueError('Unrecognized artifact')
    with zipfile.ZipFile(io.BytesIO(data)) as source:
        if len(source.infolist()) != len(FILES) or set(source.namelist()) != set(FILES):
            raise ValueError('Unexpected artifact inventory')
        files = {}
        for info in source.infolist():
            if info.file_size > 32 * 1024 * 1024:
                raise ValueError('Artifact member too large')
            content = source.read(info)
            target, expected = FILES[info.filename]
            if sha(content) != expected:
                raise ValueError('Artifact member mismatch')
            files[target] = content
    output.mkdir(parents=False, exist_ok=False)
    for name, content in files.items():
        path = output / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('xb') as stream:
            stream.write(content)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('artifact', help='exact reviewed CI artifact ZIP')
    parser.add_argument('stage', help='new build/app/tdlibDebugStage directory')
    args = parser.parse_args()
    stage(args.artifact, args.stage)
