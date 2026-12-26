"""Offline shell-level checks for release-gate lab status handling."""

import json
import os
import sys
import pathlib
import shutil
import subprocess
import tempfile
import unittest


HERE = pathlib.Path(__file__).parent
sys.path.insert(0, str(HERE))
from test_call_evidence import call_reports  # noqa: E402


class ReleaseGateShellTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="conest-release-gate-")
        self.root = pathlib.Path(self.temp.name)
        self.tools = self.root / "tool" / "device_lab"
        self.tools.mkdir(parents=True)
        shutil.copy2(HERE / "release_gate.sh", self.tools / "release_gate.sh")
        shutil.copy2(HERE / "gate.py", self.tools / "gate.py")
        shutil.copy2(HERE / "deadlines.py", self.tools / "deadlines.py")
        shutil.copy2(HERE / "call_evidence.py", self.tools / "call_evidence.py")
        for device, report in call_reports().items():
            (self.root / (device + ".calls")).write_text(json.dumps(report))
        lab = self.tools / "lab.sh"
        lab.write_text(
            """#!/usr/bin/env bash
set -eu
count=0
[ ! -f "$LAB_RUN_COUNT_FILE" ] || count=$(cat "$LAB_RUN_COUNT_FILE")
count=$((count + 1))
printf '%s' "$count" > "$LAB_RUN_COUNT_FILE"
run=$(printf 'run-%02d' "$count")
mkdir -p "device-lab-reports/$run"
for device in android linux windows; do
  printf '{"steps": [], "chats": []}\\n' > "device-lab-reports/$run/$device.json"
  if [ "$RUN" = "calls" ]; then
    cp "$device.calls" "device-lab-reports/$run/$device.json"
  fi
done
[ "${FAIL_LAB_RUN:-}" != "$count" ] || exit 255
"""
        )
        lab.chmod(0o755)

    def tearDown(self):
        self.temp.cleanup()

    def run_gate(self, **extra_env):
        env = os.environ.copy()
        env.update(
            GATE_DIR=str(self.root / "gate-state"),
            LAB_RUN_COUNT_FILE=str(self.root / "lab-runs"),
            **extra_env,
        )
        return subprocess.run(
            ["bash", str(self.tools / "release_gate.sh"), "quick"],
            cwd=self.root,
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_records_baseline_when_every_lab_run_succeeds(self):
        result = self.run_gate()

        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "lab-runs").read_text(), "8")
        self.assertTrue((self.root / "gate-state" / "quick-last-pass.json").is_file())
        self.assertIn("gate passed", result.stdout)

    def test_nonzero_after_complete_reports_is_visible_and_does_not_record(self):
        result = self.run_gate(FAIL_LAB_RUN="1")

        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "lab-runs").read_text(), "8")
        reports = self.root / "device-lab-reports" / "run-01"
        self.assertTrue(all((reports / f"{device}.json").is_file()
                            for device in ("android", "linux", "windows")))
        self.assertIn("all-normal-burst: lab.sh exited 255", result.stderr)
        self.assertIn("reports retained", result.stderr)
        self.assertIn("no baseline recorded", result.stderr)
        self.assertFalse((self.root / "gate-state" / "quick-last-pass.json").exists())


if __name__ == "__main__":
    unittest.main()
