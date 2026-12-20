import importlib.util
import io
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location("td_android", Path(__file__).with_name("build_tdlib_android.py"))
td = importlib.util.module_from_spec(spec)
spec.loader.exec_module(td)

HEADER = "Class: ELF64\nType: DYN (Shared object file)\nMachine: AArch64\n"
PROGRAM = "  LOAD 0x000000 0x000000 0x000000 0x010000 0x010000 R E 0x4000\n"
DYNAMIC = " 0x0001 (NEEDED) Shared library: [libc.so]\n 0x0001 (NEEDED) Shared library: [libz.so]\n"
SYMBOLS = "\n".join(f"  {i}: 0000000000001000 8 FUNC GLOBAL DEFAULT 12 {name}"
                    for i, name in enumerate(sorted(td.EXPORTS)))


class AndroidTests(unittest.TestCase):
    def test_requires_arm64_aligned_public_dependencies_and_exports(self):
        self.assertEqual(td.verify_reports(HEADER, PROGRAM, DYNAMIC, SYMBOLS), ["libc.so", "libz.so"])
        variants = [
            (HEADER.replace("AArch64", "X86-64"), PROGRAM, DYNAMIC, SYMBOLS),
            (HEADER, PROGRAM.replace("0x4000", "0x1000"), DYNAMIC, SYMBOLS),
            (HEADER, PROGRAM.replace("0x000000 0x000000", "0x000001 0x000000", 1), DYNAMIC, SYMBOLS),
            (HEADER, PROGRAM, DYNAMIC + "(NEEDED) Shared library: [libcrypto.so]", SYMBOLS),
            (HEADER, PROGRAM, DYNAMIC, SYMBOLS.replace("td_receive", "other")),
            (HEADER, PROGRAM, DYNAMIC, SYMBOLS.replace("FUNC GLOBAL", "OBJECT GLOBAL")),
            (HEADER, PROGRAM, DYNAMIC, SYMBOLS.replace("DEFAULT 12", "DEFAULT ABS")),
            (HEADER, PROGRAM, DYNAMIC + "(NEEDED) malformed", SYMBOLS),
        ]
        for variant in variants:
            with self.subTest(variant=variant), self.assertRaises((RuntimeError, ValueError)):
                td.verify_reports(*variant)

    def test_archive_rejects_traversal_and_escaping_link(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = root / "bad.tar.gz"
            for name, link in (("../escape", None), ("openssl-3.5.10/link", "../../escape")):
                with tarfile.open(archive, "w:gz") as tar:
                    info = tarfile.TarInfo(name)
                    if link:
                        info.type = tarfile.SYMTYPE
                        info.linkname = link
                        tar.addfile(info)
                    else:
                        info.size = 1
                        tar.addfile(info, io.BytesIO(b"x"))
                destination = root / ("dest" + str(len(list(root.iterdir()))))
                destination.mkdir()
                with self.assertRaises((RuntimeError, tarfile.TarError)):
                    td.unpack(archive, destination)
                self.assertFalse((root / "escape").exists())

    def test_download_refuses_wrong_source_and_wrong_digest(self):
        with tempfile.TemporaryDirectory() as temp:
            dest = Path(temp) / "archive"
            with self.assertRaises(RuntimeError): td.download("https://example.invalid", dest, td.OPENSSL_SHA256)
            self.assertFalse(dest.exists())
            class Response(io.BytesIO):
                def geturl(self): return td.OPENSSL_URL
            with mock.patch.object(td.urllib.request, "urlopen", return_value=Response(b"wrong")):
                with self.assertRaises(RuntimeError): td.download(td.OPENSSL_URL, dest, td.OPENSSL_SHA256)

    def test_fake_build_uses_pins_and_publishes_manifest_last(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            sdk = root / "sdk"
            ndk = sdk / "ndk" / td.NDK_VERSION
            tools = ndk / "toolchains/llvm/prebuilt/linux-x86_64/bin"
            tools.mkdir(parents=True)
            (tools / "llvm-readelf").touch()
            (ndk / "source.properties").write_text("Pkg.Revision = " + td.NDK_VERSION + "\n")
            (ndk / "NOTICE").write_text("synthetic NDK notice")
            (sdk / "cmake/3.22.1/bin").mkdir(parents=True)
            (sdk / "cmake/3.22.1/bin/cmake").touch()
            (sdk / "platforms/android-34").mkdir(parents=True)
            (sdk / "platforms/android-34/android.jar").touch()
            output = root / "output"
            commands = []
            def unpack(_, work):
                source = work / ("openssl-" + td.OPENSSL_VERSION)
                source.mkdir()
                (source / "LICENSE.txt").write_text("synthetic OpenSSL notice")
            def run(args, *, cwd=None, env=None):
                commands.append([str(a) for a in args])
                if args[0] == "git" and args[1] == "init":
                    Path(args[-1]).mkdir()
                    (Path(args[-1]) / "LICENSE_1_0.txt").write_text("synthetic TDLib notice")
                if args[0] == "bash":
                    folder = Path(cwd) / "tdlib/libs" / td.ABI
                    folder.mkdir(parents=True)
                    (folder / "libtdjson.so").write_bytes(b"synthetic")
            def output_of(args, **_):
                if args[0] == "git": return td.TD_COMMIT + "\n"
                if "-h" in args: return HEADER
                if "-l" in args: return PROGRAM
                if "-d" in args: return DYNAMIC
                if "--dyn-syms" in args: return SYMBOLS
                raise AssertionError(args)
            with mock.patch.object(td, "download"), mock.patch.object(td, "unpack", unpack), \
                 mock.patch.object(td, "run", run), mock.patch.object(td.subprocess, "check_output", output_of):
                td.build(sdk, output)
            self.assertTrue(any(td.TD_COMMIT in command for command in commands))
            build = next(command for command in commands if command[0] == "bash")
            self.assertEqual(build[-4:], ["c++_static", "JSON", str(td.API), td.ABI])
            import json
            manifest = json.loads((output / "manifest.json").read_text())
            self.assertEqual((manifest["tdlib"], manifest["opensslSha256"], manifest["ndk"]),
                             (td.TD_COMMIT, td.OPENSSL_SHA256, td.NDK_VERSION))
            self.assertTrue((output / "licenses/openssl.txt").is_file())
            with self.assertRaises(RuntimeError): td.build(sdk, output)

    def test_wrong_host_does_not_create_output(self):
        with tempfile.TemporaryDirectory() as temp:
            target = Path(temp) / "output"
            with mock.patch.object(td.sys, "platform", "win32"):
                with self.assertRaises(RuntimeError): td.build(temp, target)
            self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
