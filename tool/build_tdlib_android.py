#!/usr/bin/env python3
"""Build a pinned arm64 TDLib JSON library for Android, without packaging it."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

TD_VERSION = "1.8.69"
TD_COMMIT = "4c6377aa7386c39217878a9a56d581922ad37ca4"
TD_REPO = "https://github.com/tdlib/td.git"
OPENSSL_VERSION = "3.5.10"
OPENSSL_SHA256 = "809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03"
OPENSSL_URL = "https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz"
NDK_VERSION = "28.2.13676358"
API = 24
ABI = "arm64-v8a"
EXPORTS = {"td_create_client_id", "td_send", "td_receive", "td_execute"}
# Android public system libraries only. libc++ and OpenSSL must be static.
NEEDED = {"libc.so", "libm.so", "libdl.so", "liblog.so", "libz.so", "libandroid.so"}


def require(value, message):
    if not value:
        raise RuntimeError(message)


def verify_reports(header, program, dynamic, symbols):
    require(re.search(r"Class:\s+ELF64\b", header) and
            re.search(r"Machine:\s+AArch64\b", header) and
            re.search(r"Type:\s+DYN\b", header), "Not an arm64 ELF shared library")
    loads = [line.split() for line in program.splitlines() if line.strip().startswith("LOAD ")]
    require(loads, "No ELF load segments")
    for row in loads:
        require(len(row) >= 8, "Invalid load segment")
        offset, address, alignment = int(row[1], 16), int(row[2], 16), int(row[-1], 16)
        require(alignment >= 16384 and alignment & (alignment - 1) == 0 and
                offset % alignment == address % alignment, "ELF is not 16 KiB aligned")
    needed_lines = [line for line in dynamic.splitlines() if "(NEEDED)" in line]
    needed = set()
    for line in needed_lines:
        match = re.search(r"\(NEEDED\).*?\[([^\]]+)\]", line)
        require(match is not None, "Invalid ELF dependency")
        needed.add(match.group(1))
    require("libc.so" in needed and needed <= NEEDED, "Unexpected ELF dependencies")
    found = set()
    for line in symbols.splitlines():
        row = line.split()
        if (len(row) >= 8 and row[3] == "FUNC" and row[4] == "GLOBAL" and
                row[5] == "DEFAULT" and row[6].isdigit() and int(row[6]) > 0):
            found.add(row[7].split("@", 1)[0])
    require(EXPORTS <= found, "Missing TDLib exports")
    return sorted(needed)


def download(url, dest, expected):
    require(url == OPENSSL_URL and expected == OPENSSL_SHA256, "Unexpected source")
    digest = hashlib.sha256()
    total = 0
    with urllib.request.urlopen(url, timeout=60) as response, dest.open("xb") as out:
        require(response.geturl().startswith("https://"), "Non-HTTPS download")
        while block := response.read(1024 * 1024):
            total += len(block)
            require(total <= 100 * 1024 * 1024, "Archive too large")
            digest.update(block)
            out.write(block)
    require(total > 0 and digest.hexdigest() == expected, "Archive digest mismatch")


def unpack(archive, dest):
    require(hasattr(tarfile, "data_filter"), "Safe tar extraction is unavailable")
    with tarfile.open(archive, "r:gz") as tar:
        members = tar.getmembers()
        require(len(members) <= 100000, "Too many archive members")
        names = set()
        total = 0
        for member in members:
            name = PurePosixPath(member.name)
            canonical = str(name)
            require(not name.is_absolute() and ".." not in name.parts and name.parts and
                    name.parts[0] == "openssl-" + OPENSSL_VERSION and
                    canonical == member.name.rstrip("/") and canonical not in names,
                    "Invalid archive member")
            require(member.isfile() or member.isdir() or member.issym(),
                    "Unsupported archive member")
            names.add(canonical)
            total += member.size if member.isfile() else 0
            require(total <= 1024 * 1024 * 1024, "Archive expands beyond its limit")
        tar.extractall(dest, members=members, filter="data")


def run(args, *, cwd=None, env=None):
    subprocess.run([str(a) for a in args], cwd=cwd, env=env, check=True)


def build(sdk, output):
    require(sys.platform.startswith("linux"), "Linux build host required")
    sdk, output = Path(sdk).resolve(strict=True), Path(output).absolute()
    require(not output.exists(), "Output already exists")
    require(not re.search(r"[\s\x00-\x1f;&|<>$`\\(){}\[\]*?!\"\x27]", str(sdk)), "Unsafe SDK path")
    ndk = sdk / "ndk" / NDK_VERSION
    props = (ndk / "source.properties").read_text(encoding="utf-8")
    require(re.search(r"(?m)^Pkg.Revision\s*=\s*" + re.escape(NDK_VERSION) + r"\s*$", props), "NDK mismatch")
    tools = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
    readelf = tools / "llvm-readelf"
    require(readelf.is_file() and (sdk / "cmake/3.22.1/bin/cmake").is_file() and
            (sdk / "platforms/android-34/android.jar").is_file(), "Android toolchain is incomplete")
    with tempfile.TemporaryDirectory(prefix="conest-tdlib-android-") as temp:
        work = Path(temp)
        # Upstream helper contains unquoted work paths. Refuse ambiguous paths.
        require(not re.search(r"[\s\x00-\x1f;&|<>$`\\(){}\[\]*?!\"\x27]", str(work)), "Unsafe temporary directory")
        archive = work / "openssl.tar.gz"
        download(OPENSSL_URL, archive, OPENSSL_SHA256)
        unpack(archive, work)
        openssl = work / ("openssl-" + OPENSSL_VERSION)
        td = work / "td"
        run(["git", "init", "--quiet", td])
        run(["git", "-C", td, "fetch", "--quiet", "--depth", "1", TD_REPO, TD_COMMIT])
        run(["git", "-C", td, "checkout", "--quiet", "--detach", "FETCH_HEAD"])
        actual = subprocess.check_output(["git", "-C", str(td), "rev-parse", "HEAD"], text=True).strip()
        require(actual == TD_COMMIT, "TDLib source mismatch")
        env = {key: value for key, value in os.environ.items() if not key.upper().startswith(
            ("CMAKE_", "OPENSSL_", "PKG_CONFIG_", "ANDROID_NDK_")) and
            key.upper() not in {"CFLAGS", "CXXFLAGS", "CPPFLAGS", "LDFLAGS", "CC", "CXX", "AR", "AS", "LD", "RANLIB", "STRIP", "NM", "LD_LIBRARY_PATH", "LD_PRELOAD"}}
        env.update({"ANDROID_HOME": str(sdk), "ANDROID_SDK_ROOT": str(sdk),
                    "ANDROID_NDK_ROOT": str(ndk), "ANDROID_NDK_HOME": str(ndk),
                    "PATH": str(tools) + os.pathsep + env.get("PATH", "")})
        prefix = work / "openssl-install" / ABI
        run(["./Configure", "android-arm64", "no-shared", "no-tests", "-fPIC",
             "-D__ANDROID_API__=" + str(API), "--prefix=" + str(prefix), "--libdir=lib"], cwd=openssl, env=env)
        run(["make", "-j2"], cwd=openssl, env=env)
        run(["make", "install_sw"], cwd=openssl, env=env)
        # Official helper generates host sources first, then cross-compiles JSON.
        example = td / "example/android"
        run(["bash", "build-tdlib.sh", sdk, NDK_VERSION, work / "openssl-install",
             "c++_static", "JSON", str(API), ABI], cwd=example, env=env)
        dll = example / "tdlib/libs" / ABI / "libtdjson.so"
        require(dll.is_file(), "TDLib ELF is missing")
        def report(*flags):
            output = subprocess.check_output([str(readelf), "-W", *flags, str(dll)], text=True, timeout=30)
            require(len(output) < 10 * 1024 * 1024, "ELF report too large")
            return output
        needed = verify_reports(report("-h"), report("-l"), report("-d"), report("--dyn-syms"))
        notices = [td / "LICENSE_1_0.txt", openssl / "LICENSE.txt", ndk / "NOTICE"]
        require(all(p.is_file() for p in notices), "License notices are missing")
        output.mkdir(parents=False, exist_ok=False)
        shutil.copyfile(dll, output / "libtdjson.so")
        licenses = output / "licenses"
        licenses.mkdir()
        for src, name in zip(notices, ("tdlib.txt", "openssl.txt", "android-ndk.txt")):
            shutil.copyfile(src, licenses / name)
        with (output / "libtdjson.so").open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        (output / "manifest.json").write_text(json.dumps({"tdlib": TD_COMMIT, "version": TD_VERSION,
            "openssl": OPENSSL_VERSION, "opensslSha256": OPENSSL_SHA256, "ndk": NDK_VERSION,
            "api": API, "abi": ABI, "needed": needed, "sha256": digest}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", required=True, help="Android SDK root with pinned NDK and CMake")
    parser.add_argument("output", help="new output directory")
    args = parser.parse_args()
    build(args.sdk, args.output)


if __name__ == "__main__":
    main()
