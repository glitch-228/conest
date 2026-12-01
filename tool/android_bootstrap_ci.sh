#!/usr/bin/env bash
# One process: android-emulator-runner executes separate script lines alone.
set -euo pipefail
python3 -m unittest discover -s tool -p test_android_bootstrap_smoke.py
adb install -r /tmp/conest-bootstrap-negative.apk
if python3 tool/android_bootstrap_smoke.py --serial emulator-5554 --activity-only > /tmp/conest-bootstrap-negative.log 2>&1; then
  echo "Missing-context sabotage unexpectedly passed"
  exit 1
fi
grep -F 'Fresh native panic during Android bootstrap' /tmp/conest-bootstrap-negative.log
adb shell run-as dev.conest.conest.debug rm -f files/crash/native-crash.txt
adb install -r build/app/outputs/flutter-apk/app-debug.apk
python3 tool/android_bootstrap_smoke.py --serial emulator-5554
