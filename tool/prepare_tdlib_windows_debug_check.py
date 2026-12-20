#!/usr/bin/env python3
"""Create a separately named, non-release validation copy of debug 367."""
import hashlib
from pathlib import Path, PurePosixPath
import shutil
import zipfile

BASE_SHA = '44f10d220ee82dd1622a3b87c17665a577a5b5c9ec9fea72ebc0a092c50df920'
TD_SHA = '3c5a87c03431287050aa29b1a0d12628da3cfdc4c4d84f81832bcbf6350afdb1'
ROOT = 'conest-debug-windows-x64'
ADDED = {
    'tdjson.dll': 'tdjson.dll',
    'manifest.json': 'licenses/tdlib/manifest.json',
    'licenses/tdlib.txt': 'licenses/tdlib/tdlib.txt',
    'licenses/x64-windows-gperf.txt': 'licenses/tdlib/x64-windows-gperf.txt',
    'licenses/x64-windows-static-md-openssl.txt': 'licenses/tdlib/x64-windows-static-md-openssl.txt',
    'licenses/x64-windows-static-md-zlib.txt': 'licenses/tdlib/x64-windows-static-md-zlib.txt',
    'licenses/x64-windows-vcpkg-cmake-config.txt': 'licenses/tdlib/x64-windows-vcpkg-cmake-config.txt',
    'licenses/x64-windows-vcpkg-cmake-get-vars.txt': 'licenses/tdlib/x64-windows-vcpkg-cmake-get-vars.txt',
    'licenses/x64-windows-vcpkg-cmake.txt': 'licenses/tdlib/x64-windows-vcpkg-cmake.txt',
    'licenses/x64-windows-vcpkg-make.txt': 'licenses/tdlib/x64-windows-vcpkg-make.txt',
}
MARKER = b'Validation only. Derived from debug 367. This is not the original debug artifact.\n'


def digest(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def checked(stream, expected):
    actual = hashlib.file_digest(stream, 'sha256').hexdigest()
    if actual != expected:
        raise ValueError('Unrecognized input')
    stream.seek(0)


def inventory(archive, *, canonical_only=False):
    result = {}
    total = 0
    if len(archive.infolist()) > 2000:
        raise ValueError('Too many members')
    for info in archive.infolist():
        raw = info.filename.replace('\\', '/')
        parts = PurePosixPath(raw).parts
        if not parts or parts[0] != ROOT or '..' in parts or ':' in raw or raw.startswith('/'):
            raise ValueError('Unsafe member')
        name = '/'.join(parts) + ('/' if raw.endswith('/') else '')
        if canonical_only and info.filename != name:
            raise ValueError('Noncanonical output member')
        key = name.rstrip('/').casefold()
        if key in result or info.file_size > 512 * 1024 * 1024:
            raise ValueError('Duplicate or oversized member')
        mode = (info.external_attr >> 16) & 0o170000
        if mode not in (0, 0o100000, 0o040000):
            raise ValueError('Nonregular member')
        if not name.endswith('/') and (mode == 0o040000 or info.external_attr & 0x10):
            raise ValueError('Directory flag on file')
        total += info.file_size
        if total > 1024 * 1024 * 1024:
            raise ValueError('Archive too large')
        result[key] = (name, info)
    return result


def prepare(base, td, output):
    base, td, output = Path(base), Path(td), Path(output)
    if output.exists() or output.is_symlink():
        raise ValueError('Output exists')
    with base.open('rb') as base_stream, td.open('rb') as td_stream:
        checked(base_stream, BASE_SHA)
        checked(td_stream, TD_SHA)
        _prepare_checked(base_stream, td_stream, output)


def _prepare_checked(base_stream, td_stream, output):
    with zipfile.ZipFile(base_stream) as original, zipfile.ZipFile(td_stream) as library:
        existing = inventory(original)
        if len(library.infolist()) != len(ADDED) or set(library.namelist()) != set(ADDED):
            raise ValueError('Unexpected TDLib inventory')
        additions = {f'{ROOT}/{target}': source for source, target in ADDED.items()}
        additions[f'{ROOT}/TDLIB_VALIDATION_ONLY.txt'] = None
        if any(name.casefold() in existing for name in additions):
            raise ValueError('Output member already exists')
        with output.open('xb') as output_stream, zipfile.ZipFile(output_stream, 'w', compression=zipfile.ZIP_DEFLATED, allowZip64=True) as result:
            for name, info in existing.values():
                if name.endswith('/'):
                    result.writestr(name, b'')
                else:
                    with original.open(info) as source, result.open(name, 'w') as target:
                        shutil.copyfileobj(source, target, 1024 * 1024)
            for name, source in additions.items():
                if source is None:
                    result.writestr(name, MARKER)
                else:
                    with library.open(source) as incoming, result.open(name, 'w') as target:
                        shutil.copyfileobj(incoming, target, 1024 * 1024)


def stream_digest(archive, info):
    with archive.open(info) as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def verify(base, td, output):
    with Path(base).open('rb') as base_stream, Path(td).open('rb') as td_stream, Path(output).open('rb') as result_stream:
        checked(base_stream, BASE_SHA)
        checked(td_stream, TD_SHA)
        _verify_checked(base_stream, td_stream, result_stream)


def _verify_checked(base_stream, td_stream, result_stream):
    with zipfile.ZipFile(base_stream) as original, zipfile.ZipFile(td_stream) as library, zipfile.ZipFile(result_stream) as result:
        before, after = inventory(original), inventory(result, canonical_only=True)
        additions = {f'{ROOT}/{target}'.casefold(): (f'{ROOT}/{target}', source) for source, target in ADDED.items()}
        marker = f'{ROOT}/TDLIB_VALIDATION_ONLY.txt'.casefold()
        if set(after) != set(before) | set(additions) | {marker} or set(before) & set(additions):
            raise ValueError('Unexpected packaged inventory')
        for key, (name, info) in before.items():
            actual_name, new = after[key]
            if name != actual_name or name.endswith('/') != actual_name.endswith('/') or info.file_size != new.file_size or stream_digest(original, info) != stream_digest(result, new):
                raise ValueError('Original member changed')
        for key, (name, source) in additions.items():
            if after[key][0] != name or name.endswith('/') or stream_digest(library, source) != stream_digest(result, after[key][1]):
                raise ValueError('TDLib member changed')
        if after[marker][0] != f'{ROOT}/TDLIB_VALIDATION_ONLY.txt' or result.read(after[marker][1]) != MARKER:
            raise ValueError('Missing validation marker')


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base')
    parser.add_argument('tdlib')
    parser.add_argument('output')
    args = parser.parse_args()
    prepare(args.base, args.tdlib, args.output)
    verify(args.base, args.tdlib, args.output)
