#!/usr/bin/env python3
"""Build the pinned TDLib JSON DLL on Windows in an isolated work directory.

This explicit developer helper is not wired into release or debug builds.
See tool/TDLIB_WINDOWS.md for prerequisites and redistribution requirements.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile

TD_VERSION = "1.8.69"
TD_COMMIT = "4c6377aa7386c39217878a9a56d581922ad37ca4"
VCPKG_COMMIT = "c3867e714dd3a51c272826eea77267876517ed99"
TD_REPO = "https://github.com/tdlib/td.git"
VCPKG_REPO = "https://github.com/microsoft/vcpkg.git"
EXPORTS = ("td_create_client_id", "td_send", "td_receive", "td_execute")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def verify_pe_x64(path):
    """Reject non-PE and non-x64 outputs before loading any native code."""
    with path.open("rb") as stream:
        header = stream.read(64)
        require(len(header) == 64 and header[:2] == b"MZ", "Not a PE file")
        offset = struct.unpack_from("<I", header, 60)[0]
        require(64 <= offset <= 1024 * 1024, "Invalid PE header")
        stream.seek(offset)
        data = stream.read(26)
        require(len(data) == 26 and data[:4] == b"PE\0\0" and
                struct.unpack_from("<H", data, 4)[0] == 0x8664 and
                struct.unpack_from("<H", data, 22)[0] & 0x2000 and
                struct.unpack_from("<H", data, 24)[0] == 0x20b, "Not an x64 PE DLL")


def verify_response(raw, expected):
    obj = json.loads(raw)
    require(isinstance(obj, dict) and obj.get("@type") == "optionValueString" and
            obj.get("value") == expected, "TDLib identity mismatch")


def probe(path):
    require(sys.platform == "win32", "Windows is required")
    verify_pe_x64(path)
    # The DLL directory and System32 only. No current-directory or PATH lookup.
    dll = ctypes.CDLL(str(path.resolve(strict=True)), winmode=0x00000100 | 0x00000800)
    for name in EXPORTS:
        require(getattr(dll, name, None) is not None, "Missing TDLib export")
    execute = dll.td_execute
    execute.argtypes = [ctypes.c_char_p]
    execute.restype = ctypes.c_char_p
    for key, expected in (("version", TD_VERSION), ("commit_hash", TD_COMMIT)):
        raw = execute(json.dumps({"@type": "getOption", "name": key}).encode("ascii"))
        require(raw is not None and len(raw) < 4096, "Invalid TDLib response")
        verify_response(raw, expected)


def run(args, *, cwd=None, env=None):
    subprocess.run([str(arg) for arg in args], cwd=cwd, env=env, check=True)


def checkout(repo, commit, dest):
    run(["git", "init", "--quiet", dest])
    run(["git", "-C", dest, "fetch", "--quiet", "--depth", "1", repo, commit])
    run(["git", "-C", dest, "checkout", "--quiet", "--detach", "FETCH_HEAD"])
    actual = subprocess.check_output(["git", "-C", str(dest), "rev-parse", "HEAD"], text=True).strip()
    require(actual == commit, "Source checkout mismatch")


def installed_ports(status):
    """Record installed base ports and their features."""
    require(len(status) <= 1024 * 1024, "vcpkg status is too large")
    ports = {}
    features = []
    for paragraph in status.split("\n\n"):
        fields = {}
        for line in paragraph.splitlines():
            if not line or line[0].isspace():
                continue
            key, separator, value = line.partition(":")
            require(separator and key not in fields, "Invalid vcpkg status")
            fields[key] = value.strip()
        if fields.get("Status") != "install ok installed":
            continue
        name, arch = (fields.get(k, "") for k in ("Package", "Architecture"))
        require(name and arch, "Invalid installed port")
        key = (name, arch)
        feature = fields.get("Feature")
        if feature is not None:
            require(feature, "Invalid installed feature")
            features.append((key, feature, fields.get("Version")))
            continue
        version = fields.get("Version", "")
        require(version and key not in ports, "Invalid installed port")
        ports[key] = {"name": name, "triplet": arch, "version": version,
                      "portVersion": fields.get("Port-Version", "0"), "features": []}
    for key, feature, version in features:
        require(key in ports and (version is None or version == ports[key]["version"]) and
                feature not in ports[key]["features"], "Invalid installed feature")
        ports[key]["features"].append(feature)
    require({("gperf", "x64-windows"), ("openssl", "x64-windows-static-md"),
             ("zlib", "x64-windows-static-md")} <= ports.keys(), "Required ports are missing")
    for item in ports.values():
        item["features"].sort()
    return sorted(ports.values(), key=lambda item: (item["triplet"], item["name"]))


def build(output):
    require(sys.platform == "win32", "Windows is required")
    output = Path(output).absolute()
    require(not output.exists(), "Output already exists")
    with tempfile.TemporaryDirectory(prefix="conest-tdlib-") as temp:
        work = Path(temp)
        # cmd.exe is needed only for vcpkg bootstrap. Never let a shell parse
        # metacharacters from a user-controlled temporary directory.
        require(not any(c in str(work) for c in "&|<>^()%!\""), "Unsafe temporary directory")
        td, vcpkg, installed = work / "td", work / "vcpkg", work / "installed"
        checkout(TD_REPO, TD_COMMIT, td)
        checkout(VCPKG_REPO, VCPKG_COMMIT, vcpkg)
        env = {key: value for key, value in os.environ.items()
               if not key.upper().startswith("VCPKG_")}
        env["VCPKG_BINARY_SOURCES"] = "clear"
        env["VCPKG_DOWNLOADS"] = str(work / "downloads")
        run(["cmd.exe", "/d", "/c", "bootstrap-vcpkg.bat", "-disableMetrics"],
            cwd=vcpkg, env=env)
        run([vcpkg / "vcpkg.exe", "install", "gperf:x64-windows",
             "openssl:x64-windows-static-md", "zlib:x64-windows-static-md",
             "--x-install-root=" + str(installed), "--x-buildtrees-root=" + str(work / "buildtrees"),
             "--x-packages-root=" + str(work / "packages")], cwd=vcpkg, env=env)
        ports = installed_ports((installed / "vcpkg" / "status").read_text(encoding="utf-8"))
        gperf = installed / "x64-windows" / "tools" / "gperf" / "gperf.exe"
        require(gperf.is_file(), "gperf was not installed")
        env["PATH"] = str(gperf.parent) + os.pathsep + env.get("PATH", "")
        build_dir = work / "build"
        run(["cmake", "-S", td, "-B", build_dir, "-G", "Visual Studio 17 2022", "-A", "x64",
             "-DCMAKE_TOOLCHAIN_FILE=" + str(vcpkg / "scripts" / "buildsystems" / "vcpkg.cmake"),
             "-DVCPKG_TARGET_TRIPLET=x64-windows-static-md",
             "-DVCPKG_INSTALLED_DIR=" + str(installed), "-DTD_ENABLE_LTO=OFF"], env=env)
        run(["cmake", "--build", build_dir, "--config", "Release", "--target", "tdjson"], env=env)
        dll = build_dir / "Release" / "tdjson.dll"
        require(dll.is_file(), "TDLib DLL is missing")
        verify_pe_x64(dll)
        # Probe a lone DLL in a fresh directory, so adjacent build artifacts
        # cannot accidentally satisfy missing runtime dependencies.
        isolated = work / "probe"
        isolated.mkdir()
        candidate = isolated / "tdjson.dll"
        shutil.copyfile(dll, candidate)
        clean = {key: os.environ[key] for key in ("SYSTEMROOT", "WINDIR") if key in os.environ}
        require("SYSTEMROOT" in clean, "SystemRoot is missing")
        clean.update({"PATH": str(Path(clean["SYSTEMROOT"]) / "System32"), "TEMP": str(isolated), "TMP": str(isolated)})
        subprocess.run([sys.executable, "-I", str(Path(__file__).resolve()), "--probe", str(candidate)],
                       cwd=isolated, env=clean, check=True, timeout=30)
        notices = sorted(installed.glob("*/share/*/copyright"))
        require((td / "LICENSE_1_0.txt").is_file() and
                all((installed / "x64-windows-static-md" / "share" / name / "copyright").is_file()
                    for name in ("openssl", "zlib")), "License notices are missing")
        output.mkdir(parents=False, exist_ok=False)
        shutil.copyfile(candidate, output / "tdjson.dll")
        licenses = output / "licenses"
        licenses.mkdir()
        shutil.copyfile(td / "LICENSE_1_0.txt", licenses / "tdlib.txt")
        for notice in notices:
            name = notice.parent.parent.parent.name + "-" + notice.parent.name + ".txt"
            shutil.copyfile(notice, licenses / name)
        import hashlib  # Keep OpenSSL out of the separate loader probe process.
        with (output / "tdjson.dll").open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        (output / "manifest.json").write_text(json.dumps({"tdlib": TD_COMMIT, "version": TD_VERSION,
            "vcpkg": VCPKG_COMMIT, "ports": ports, "target": "windows-x64", "sha256": digest}, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", help="new output directory")
    parser.add_argument("--probe", type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.probe is not None:
        require(args.output is None, "Unexpected output")
        probe(args.probe)
    else:
        require(args.output is not None, "An output directory is required")
        build(args.output)


if __name__ == "__main__":
    main()
