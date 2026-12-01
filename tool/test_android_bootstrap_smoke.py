import json
import unittest
from types import SimpleNamespace
from android_bootstrap_smoke import check_invite, check_report, read_debug_file


class AndroidBootstrapSmokeTest(unittest.TestCase):
    def test_missing_remote_file_error_is_not_a_crash_report(self):
        def missing(*args, **kwargs):
            self.assertEqual(args[0], "shell")
            return SimpleNamespace(returncode=1, stdout="cat: no such file")
        self.assertEqual(read_debug_file(missing, "files/crash/native-crash.txt"), "")
        def present(*args, **kwargs):
            return SimpleNamespace(returncode=0, stdout="Rust panic: missing context")
        self.assertIn("Rust panic", read_debug_file(present, "files/crash/native-crash.txt"))

    def test_requires_native_endpoint_and_signed_invite(self):
        fields = ["ci6"] + ["x"] * 14
        check_invite("|".join(fields))
        fields[11] = ""
        with self.assertRaises(AssertionError):
            check_invite("|".join(fields))
        with self.assertRaises(AssertionError):
            check_invite("a stale or incomplete invite")

    def test_requires_completed_invite_not_deadline_or_failure(self):
        report = {"nativeIrohStarted": True, "steps": [{"step": "invite", "ok": True}]}
        check_report(json.dumps(report))
        for bad in [{**report, "nativeIrohStarted": False}, {"steps": []}, {"steps": [{"step": "invite", "ok": False}]},
                    {**report, "deadlineReached": True}]:
            with self.assertRaises(AssertionError):
                check_report(json.dumps(bad))


if __name__ == "__main__":
    unittest.main()
