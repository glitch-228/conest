import json
import unittest
from types import SimpleNamespace
from android_bootstrap_smoke import check_invite, check_report, read_debug_file, safe_startup_evidence


class AndroidBootstrapSmokeTest(unittest.TestCase):
    def test_failure_evidence_is_fixed_labels_not_private_log_text(self):
        report = json.dumps({"nativeIrohStarted": False, "deviceId": "private-device",
                             "steps": [{"result": "ci7|private-invite"}]})
        log = ("Android application context installed\n"
               "Native transport startup failed: SocketException: Address already in use "
               "private-host private-invite private-device\n")
        evidence = safe_startup_evidence(report, log)
        self.assertEqual(evidence["nativeStartupFailureCategories"], ["address_in_use"])
        self.assertTrue(evidence["nativeContextLogSeen"])
        self.assertFalse(evidence["nativeIrohStarted"])
        self.assertNotIn("private", json.dumps(evidence))

    def test_failure_evidence_keeps_unclassified_failure_visible(self):
        evidence = safe_startup_evidence("invalid report", "Native transport startup failed: private-error")
        self.assertFalse(evidence["reportPresent"])
        self.assertTrue(evidence["nativeStartupFailureSeen"])
        self.assertEqual(evidence["nativeStartupFailureCategories"], ["unclassified"])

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
