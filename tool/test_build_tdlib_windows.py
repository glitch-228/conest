import importlib.util
import json
import os
from pathlib import Path
import struct
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location("td_windows", Path(__file__).with_name("build_tdlib_windows.py"))
td = importlib.util.module_from_spec(spec)
spec.loader.exec_module(td)


def pe(machine=0x8664, dll=True, magic=0x20b):
    data = bytearray(128)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 60, 64)
    data[64:68] = b"PE\0\0"
    struct.pack_into("<H", data, 68, machine)
    struct.pack_into("<H", data, 86, 0x2000 if dll else 0)
    struct.pack_into("<H", data, 88, magic)
    return bytes(data)


class TdWindowsTests(unittest.TestCase):
    def test_pe_requires_x64_dll_and_valid_header(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "tdjson.dll"
            for blob in (b"", pe(machine=0x14c), pe(dll=False), pe(magic=0x10b)):
                path.write_bytes(blob)
                with self.assertRaises(RuntimeError): td.verify_pe_x64(path)
            path.write_bytes(pe())
            td.verify_pe_x64(path)

    def test_probe_identity_is_exact(self):
        td.verify_response(json.dumps({"@type": "optionValueString", "value": td.TD_VERSION}), td.TD_VERSION)
        for value in ("1.8.68", None, 1869):
            with self.assertRaises(RuntimeError):
                td.verify_response(json.dumps({"@type": "optionValueString", "value": value}), td.TD_VERSION)
        with self.assertRaises(RuntimeError):
            td.verify_response(json.dumps({"@type": "error", "value": td.TD_VERSION}), td.TD_VERSION)

    def test_status_requires_each_pinned_triplet_and_unique_ports(self):
        def line(name, arch):
            return f"Package: {name}\nVersion: 1\nArchitecture: {arch}\nStatus: install ok installed"
        status = "\n\n".join((line("gperf", "x64-windows"),
            line("openssl", "x64-windows-static-md"), line("zlib", "x64-windows-static-md")))
        self.assertEqual(len(td.installed_ports(status)), 3)
        feature = "Package: openssl\nFeature: tools\nArchitecture: x64-windows-static-md\nStatus: install ok installed"
        parsed = td.installed_ports(status + "\n\n" + feature)
        self.assertEqual(next(p for p in parsed if p["name"] == "openssl")["features"], ["tools"])
        with self.assertRaises(RuntimeError): td.installed_ports(status + "\n\n" + feature + "\n\n" + feature)
        with self.assertRaises(RuntimeError): td.installed_ports(status.replace("x64-windows-static-md", "x64-windows"))
        with self.assertRaises(RuntimeError): td.installed_ports(status + "\n\n" + line("zlib", "x64-windows-static-md"))

    def test_fake_build_pins_sources_and_publishes_only_after_probe(self):
        calls = []
        def checkout(repo, commit, dest):
            calls.append((repo, commit))
            dest.mkdir()
            if repo == td.TD_REPO:
                (dest / "LICENSE_1_0.txt").write_text("synthetic notice")
        def run(args, *, cwd=None, env=None):
            args = list(args)
            if len(args) > 1 and str(args[1]) == "install":
                root = Path(next(str(a).split("=", 1)[1] for a in args if str(a).startswith("--x-install-root=")))
                (root / "x64-windows/tools/gperf").mkdir(parents=True)
                (root / "x64-windows/tools/gperf/gperf.exe").touch()
                (root / "vcpkg").mkdir()
                (root / "vcpkg/status").write_text("\n\n".join(
                    f"Package: {name}\nVersion: 1.0\nArchitecture: {arch}\nStatus: install ok installed"
                    for name, arch in (("gperf", "x64-windows"),
                        ("openssl", "x64-windows-static-md"), ("zlib", "x64-windows-static-md"))))
                for name in ("openssl", "zlib"):
                    folder = root / "x64-windows-static-md/share" / name
                    folder.mkdir(parents=True)
                    (folder / "copyright").write_text("synthetic notice")
                self.assertEqual(env["VCPKG_BINARY_SOURCES"], "clear")
                self.assertNotIn("VCPKG_OVERLAY_PORTS", env)
            if len(args) > 1 and str(args[1]) == "--build":
                folder = Path(args[2]) / "Release"
                folder.mkdir(parents=True)
                (folder / "tdjson.dll").write_bytes(pe())
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "output"
            with mock.patch.object(td.sys, "platform", "win32"), mock.patch.object(td, "checkout", checkout), \
                 mock.patch.object(td, "run", run), mock.patch.object(td.subprocess, "run") as probe, \
                 mock.patch.dict(os.environ, {"SYSTEMROOT": "C:\\Windows", "VCPKG_OVERLAY_PORTS": "untrusted"}):
                probe.side_effect = td.subprocess.CalledProcessError(1, 'probe')
                with self.assertRaises(td.subprocess.CalledProcessError): td.build(output)
                self.assertFalse(output.exists())
                calls.clear()
                probe.reset_mock(side_effect=True)
                td.build(output)
                self.assertEqual(calls, [(td.TD_REPO, td.TD_COMMIT), (td.VCPKG_REPO, td.VCPKG_COMMIT)])
                self.assertEqual(probe.call_count, 1)
                self.assertEqual((output / "tdjson.dll").read_bytes(), pe())
                self.assertTrue((output / "licenses/tdlib.txt").is_file())
                manifest = json.loads((output / "manifest.json").read_text())
                self.assertEqual(manifest["tdlib"], td.TD_COMMIT)
                self.assertEqual({p["name"] for p in manifest["ports"]}, {"gperf", "openssl", "zlib"})
                with self.assertRaises(RuntimeError): td.build(output)

    def test_unsupported_host_does_not_create_output(self):
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "missing"
            with mock.patch.object(td.sys, "platform", "linux"):
                with self.assertRaises(RuntimeError): td.build(output)
            self.assertFalse(output.exists())


if __name__ == "__main__":
    unittest.main()
