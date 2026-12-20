#!/usr/bin/env python3
"""Check TDLib and notices in an opt-in Android debug APK, without running it."""
import argparse
import hashlib
import io
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

import build_tdlib_android as build
import stage_tdlib_android_debug as staged


def sha(data):
    return hashlib.sha256(data).hexdigest()


def inspect(apk, artifact, sdk, signer):
    artifact, apk, sdk = Path(artifact), Path(apk), Path(sdk)
    if not re.fullmatch(r'[0-9a-f]{64}', signer):
        raise ValueError('Invalid expected signer')
    with artifact.open('rb') as stream:
        artifact_bytes = stream.read(64 * 1024 * 1024 + 1)
    if len(artifact_bytes) > 64 * 1024 * 1024 or sha(artifact_bytes) != staged.ARCHIVE_SHA256:
        raise ValueError('Unrecognized source artifact')
    tools = sdk / 'ndk' / build.NDK_VERSION / 'toolchains/llvm/prebuilt/linux-x86_64/bin'
    with zipfile.ZipFile(io.BytesIO(artifact_bytes)) as source, zipfile.ZipFile(apk) as package:
        if len(source.infolist()) != len(staged.FILES) or set(source.namelist()) != set(staged.FILES):
            raise ValueError('Unexpected source inventory')
        names = package.namelist()
        if len(names) != len(set(names)):
            raise ValueError('Duplicate APK member')
        libs = [n for n in names if n.startswith('lib/') and n.endswith('/libtdjson.so')]
        if libs != ['lib/arm64-v8a/libtdjson.so']:
            raise ValueError('Unexpected TDLib ABI inventory')
        notices = {'assets/tdlib-notices/' + Path(n).name for n in staged.FILES if n != 'libtdjson.so'}
        if {n for n in names if n.startswith('assets/tdlib-notices/') and not n.endswith('/')} != notices:
            raise ValueError('Unexpected APK notice inventory')
        if any(package.getinfo(n).file_size > 32 * 1024 * 1024 for n in [*libs, *notices]):
            raise ValueError('APK member too large')
        raw = source.read('libtdjson.so')
        if sha(raw) != staged.FILES['libtdjson.so'][1]:
            raise ValueError('Source library mismatch')
        actual = package.read(libs[0])
        for name, (_, expected) in staged.FILES.items():
            if name == 'libtdjson.so':
                continue
            member = 'assets/tdlib-notices/' + Path(name).name
            if member not in names or sha(package.read(member)) != expected:
                raise ValueError('APK notice mismatch')
        with tempfile.TemporaryDirectory(prefix='tdandroid-apk-') as tmp:
            path = Path(tmp) / 'libtdjson.so'
            path.write_bytes(raw)
            subprocess.run([str(tools / 'llvm-strip'), '--strip-unneeded', str(path)], check=True, timeout=30)
            if actual != raw and actual != path.read_bytes():
                raise ValueError('Packaged TDLib differs from reviewed source and strip output')
            path.write_bytes(actual)
            def report(flag):
                return subprocess.check_output([str(tools / 'llvm-readelf'), '-W', flag, str(path)], text=True, timeout=30)
            needed = build.verify_reports(report('-h'), report('-l'), report('-d'), report('--dyn-syms'))
    tools = sdk / 'build-tools/36.1.0'
    badging = subprocess.check_output([str(tools / 'aapt2'), 'dump', 'badging', str(apk)], text=True, timeout=30)
    if not re.search(r"^package: name='dev\.conest\.conest\.debug'", badging, re.M):
        raise ValueError('Unexpected package')
    cert = subprocess.check_output([str(tools / 'apksigner'), 'verify', '--print-certs', str(apk)], text=True, timeout=60)
    if re.findall(r'Signer #\d+ certificate SHA-256 digest: ([0-9a-f]+)', cert) != [signer]:
        raise ValueError('Unexpected signer')
    return {'librarySha256': sha(actual), 'needed': needed}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sdk', required=True)
    parser.add_argument('--signer', required=True, help='independently approved debug signer SHA-256')
    parser.add_argument('artifact')
    parser.add_argument('apk')
    args = parser.parse_args()
    print(inspect(args.apk, args.artifact, args.sdk, args.signer))
