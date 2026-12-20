#!/usr/bin/env python3
"""Probe only the reviewed DLL from a validated, test-only package on Windows."""
import argparse
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile

import prepare_tdlib_windows_debug_check as package

HASHES = {
    'tdjson.dll': '644fdf222220367c1ef42482a5a478071b8de090dbaf662890a7689461b033f6',
    'licenses/tdlib/manifest.json': 'e92792292e1719cdecffd3d5db6fe8e81a6db236a1ed469d0c7231e9c1e0b842',
    'licenses/tdlib/tdlib.txt': 'beb8e42e9d6b4284e03304d05a81a0755200a965fc8d0a5e0aea1e84cf805d6e',
    'licenses/tdlib/x64-windows-gperf.txt': '8ceb4b9ee5adedde47b31e975c1d90c73ad27b6b165a1dcd80c7c545eb65b903',
    'licenses/tdlib/x64-windows-static-md-openssl.txt': '7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a',
    'licenses/tdlib/x64-windows-static-md-zlib.txt': '845efc77857d485d91fb3e0b884aaa929368c717ae8186b66fe1ed2495753243',
    'licenses/tdlib/x64-windows-vcpkg-cmake-config.txt': '04b60f99a43bfd7fefdc8364b24aac704a2160cef969b75ba6a38b62dc4c4b70',
    'licenses/tdlib/x64-windows-vcpkg-cmake-get-vars.txt': '1ee376fc340e0aa6ad6a3581c94126e741468705096ac92263048a21daa86460',
    'licenses/tdlib/x64-windows-vcpkg-cmake.txt': '1ee376fc340e0aa6ad6a3581c94126e741468705096ac92263048a21daa86460',
    'licenses/tdlib/x64-windows-vcpkg-make.txt': 'a016cb0f66f4aca928d93608f34ba342ecaff292c652793113c8b007bb7b1ad9',
}


def probe(path, expected):
    if sys.platform != 'win32' or not re.fullmatch(r'[0-9a-f]{64}', expected):
        raise ValueError('Windows and the exact package digest are required')
    with Path(path).open('rb') as stream:
        package.checked(stream, expected)
        with zipfile.ZipFile(stream) as archive:
            entries = package.inventory(archive, canonical_only=True)
            marker = f'{package.ROOT}/TDLIB_VALIDATION_ONLY.txt'.casefold()
            if marker not in entries or archive.read(entries[marker][1]) != package.MARKER:
                raise ValueError('Validation marker missing')
            for name, expected_hash in HASHES.items():
                full = f'{package.ROOT}/{name}'
                entry = entries.get(full.casefold())
                if entry is None or entry[0] != full or package.stream_digest(archive, entry[1]) != expected_hash:
                    raise ValueError('Packaged TDLib or notice mismatch')
            library = entries[f'{package.ROOT}/tdjson.dll'.casefold()][1]
            with tempfile.TemporaryDirectory(prefix='tdlib-probe-') as tmp:
                target = Path(tmp) / 'tdjson.dll'
                with archive.open(library) as source, target.open('xb') as output:
                    while block := source.read(1024 * 1024):
                        output.write(block)
                if package.digest(target) != HASHES['tdjson.dll']:
                    raise ValueError('Extracted library mismatch')
                helper = Path(__file__).with_name('build_tdlib_windows.py').resolve()
                subprocess.run([sys.executable, '-I', str(helper), '--probe', str(target)],
                               cwd=tmp, check=True, timeout=30)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('package')
    parser.add_argument('sha256')
    args = parser.parse_args()
    probe(args.package, args.sha256)
