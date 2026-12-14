"""Offline command-stub checks for the lab's actual EXIT handler."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SOURCE = Path(__file__).with_name("lab.sh").read_text()
FUNCTIONS = SOURCE[SOURCE.index("cleanup_step() {"):SOURCE.index("trap cleanup_lab EXIT")]


class LabCleanupTest(unittest.TestCase):
    def run_cleanup(self, failure="", workload=0, body=None, unchanged=False):
        with tempfile.TemporaryDirectory(prefix="conest-cleanup-") as temporary:
            root = Path(temporary)
            trace = root / "trace"
            (root / ".energy-on").touch()
            energy = root / "energy.sh"
            energy.write_text("""#!/usr/bin/env bash
printf 'energy\n' >>"$TRACE_PATH"
[ "$FAIL_STAGE" != energy ] || exit 29
""")
            energy.chmod(0o700)
            fixture = root / "fixture.sh"
            fixture.write_text("""#!/usr/bin/env bash
set -euo pipefail
screen_timeout=1
screen_timeout2=2
stay_on=3
stay_on2=4
bluetooth2=0
ANDROID2=stub
ENERGY=1
tunnel_pid=stub
tunnel_ports=4242
out=$FIXTURE_ROOT
adb() {
  case "$*" in
    *'reverse --remove'*) stage=reverse ;;
    *screen_off_timeout*) stage=screen ;;
    *stay_on_while_plugged_in*) stage=stay ;;
    *bluetooth*) stage=bluetooth ;;
    *) stage=unexpected ;;
  esac
  if [[ "$*" == *'settings get'* ]]; then
    printf '%s_get\n' "$stage" >>"$TRACE_PATH"
    [ "$FAIL_STAGE" != "${stage}_get" ] || return 251
    if [ "$SETTINGS_MATCH" = 1 ]; then
      case "$*" in
        *'-s stub'*screen_off_timeout*) printf '2\r\n' ;;
        *screen_off_timeout*) printf '1\r\n' ;;
        *'-s stub'*stay_on_while_plugged_in*) printf '4\r\n' ;;
        *stay_on_while_plugged_in*) printf '3\r\n' ;;
      esac
    else
      printf 'changed\r\n'
    fi
    return 0
  fi
  printf '%s\n' "$stage" >>"$TRACE_PATH"
  printf 'SENSITIVE-COMMAND-OUTPUT\n' >&2
  [ "$FAIL_STAGE" != "$stage" ] || return 255
}
kill() {
  printf 'tunnel\n' >>"$TRACE_PATH"
  [ "$FAIL_STAGE" != tunnel ] || return 23
}
""" + FUNCTIONS + (body if body is not None else
                "trap cleanup_lab EXIT\nexit " + str(workload) + "\n"))
            environment = dict(os.environ, TRACE_PATH=str(trace),
                               FIXTURE_ROOT=str(root), FAIL_STAGE=failure,
                               SETTINGS_MATCH="1" if unchanged else "0")
            result = subprocess.run(["bash", str(fixture)], env=environment,
                                    capture_output=True, text=True, timeout=5)
            return result, trace.read_text().splitlines() if trace.exists() else []

    def test_success_and_trap_registration(self):
        self.assertIn("trap cleanup_lab EXIT", SOURCE)
        self.assertEqual(SOURCE.count("trap cleanup_lab EXIT"), 1)
        result, calls = self.run_cleanup()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, ["tunnel", "reverse", "reverse", "screen_get", "screen",
                                 "screen_get", "screen", "stay_get", "stay",
                                 "stay_get", "stay", "bluetooth", "energy"])
        self.assertNotIn("SENSITIVE", result.stderr)

    def test_each_failed_stage_keeps_later_cleanup_running(self):
        for stage, status in [("tunnel", 23), ("reverse", 255), ("screen", 255),
                              ("stay", 255), ("bluetooth", 255), ("energy", 29)]:
            with self.subTest(stage=stage):
                result, calls = self.run_cleanup(stage)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual(len(calls), 13)
                self.assertEqual(calls[-1], "energy")
                self.assertIn("LAB_CLEANUP_FAILURE stage=", result.stderr)
                self.assertIn("status=" + str(status), result.stderr)
                self.assertNotIn("SENSITIVE", result.stderr)
                self.assertNotIn("stub", result.stderr)

    def test_unchanged_settings_skip_denied_writes(self):
        for failure in ("screen", "stay"):
            with self.subTest(failure=failure):
                result, calls = self.run_cleanup(failure, unchanged=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(calls, ["tunnel", "reverse", "reverse",
                                         "screen_get", "screen_get", "stay_get",
                                         "stay_get", "bluetooth", "energy"])
                self.assertNotIn("LAB_CLEANUP_FAILURE", result.stderr)

    def test_failed_setting_read_still_fails_and_continues_cleanup(self):
        for stage in ("screen_get", "stay_get"):
            with self.subTest(stage=stage):
                result, calls = self.run_cleanup(stage, unchanged=True)
                self.assertEqual(result.returncode, 251, result.stderr)
                self.assertEqual(calls[-1], "energy")
                self.assertNotIn("screen", calls)
                self.assertNotIn("stay", calls)
                self.assertIn("status=251", result.stderr)

    def test_original_workload_failure_wins(self):
        result, calls = self.run_cleanup("reverse", workload=42)
        self.assertEqual(result.returncode, 42)
        self.assertEqual(calls[-1], "energy")
        self.assertIn("stage=android_reverse status=255", result.stderr)

    def test_unguarded_function_failures_cannot_be_masked(self):
        for command, status in [("false", 1), ("exit 77", 77)]:
            with self.subTest(command=command):
                body = """
bad_cleanup() {
  printf 'entered\n' >>"$TRACE_PATH"
  COMMAND
  printf 'masked\n' >>"$TRACE_PATH"
}
set +e
cleanup_status=0
cleanup_step synthetic bad_cleanup
printf 'later\n' >>"$TRACE_PATH"
exit "$cleanup_status"
""".replace("COMMAND", command)
                result, calls = self.run_cleanup(body=body)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual(calls, ["entered", "later"])
                self.assertIn("stage=synthetic status=" + str(status), result.stderr)


if __name__ == "__main__":
    unittest.main()
