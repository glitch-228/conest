"""Offline stubs execute the lab's actual three platform launch functions."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = Path(__file__).with_name("lab.sh").read_text()


def function(name):
    start = SOURCE.index(name + "() {")
    return SOURCE[start:SOURCE.index("\n}\n", start) + 3]


FUNCTIONS = "\n".join(function(name) for name in
                      ("carrier_args", "start_phone", "start_linux", "start_windows"))
FLAG = "--debug-nostr-route-diagnostics"


class NostrRouteArgsTest(unittest.TestCase):
    def test_strict_opt_in_on_actual_android_linux_windows_paths(self):
        for value in (None, "", "0", "true", "01", "1;touch injected", "1"):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                executable = root / "conest"
                executable.write_text("""#!/usr/bin/env python3
import json, os, pathlib, sys
root = pathlib.Path(os.environ['FIXTURE_ROOT'])
(root/'linux.args').write_text(json.dumps(sys.argv[1:]))
report = next(a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--debug-report='))
pathlib.Path(report+'.invite').write_text('fixture-invite')
""")
                executable.chmod(0o700)
                script = root / "fixture.sh"
                script.write_text("""set -euo pipefail
out=$FIXTURE_ROOT
LINUX_BUNDLE=$FIXTURE_ROOT
EMAIL_DIR=$FIXTURE_ROOT
linux_report=$FIXTURE_ROOT/linux.json
win_report='C:\\fixture\\windows.json'
WINDOWS_DIR='C:\\fixture'
WINDOWS=fixture
RUN=none
POWER=balanced
LINGER=0
DEADLINE=60
IDLE=0
WAIT=0
PACKAGE=fixture.debug
android_report=files/report.json
contacts_each=2
CARRIERS=nostr
RETICULUM=
CHATMAIL=
MATRIX_URL=
MATRIX_PASSWORD=
ONLY=nostr
BACKGROUND=foreground
SCREEN=on
relay_arg=()
adb_root() { :; }
adb() {
  if [[ "$*" == *'am start'* ]]; then printf '%s\\n' "$@" >"$FIXTURE_ROOT/android.args"; fi
  if [[ "$*" == *'exec-out'* ]]; then printf 'fixture-invite'; fi
}
win() { :; }
sshpass() { :; }
cmd_escape() { printf '%s' "$1"; }
wait_for() {
  if [ -n "${linux_pid:-}" ]; then wait "$linux_pid"; linux_pid=; fi
  return 0
}
""" + FUNCTIONS + "\nstart_phone fixture lab-android ''\nstart_linux ''\nstart_windows ''\n")
                env = dict(os.environ, FIXTURE_ROOT=str(root))
                env.pop("NOSTR_ROUTE_DIAGNOSTICS", None)
                if value is not None:
                    env["NOSTR_ROUTE_DIAGNOSTICS"] = value
                result = subprocess.run(["bash", str(script)], env=env,
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                android = (root / "android.args").read_text()
                linux = json.loads((root / "linux.args").read_text())
                windows = (root / "start-windows.cmd").read_text()
                expected = 1 if value == "1" else 0
                self.assertEqual(android.count(FLAG), expected)
                self.assertEqual(linux.count(FLAG), expected)
                self.assertEqual(windows.count(FLAG), expected)
                self.assertIn("conestDebugArgs", android)
                self.assertIn("--debug-run=none", linux)
                self.assertIn("conest.exe", windows)
                self.assertFalse((root / "injected").exists())


if __name__ == "__main__":
    unittest.main()
