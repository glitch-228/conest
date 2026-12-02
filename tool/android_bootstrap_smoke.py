#!/usr/bin/env python3
"""Bounded cold-start qualification of only the isolated Conest Debug app."""
import argparse
import json
import subprocess
import time
from urllib.parse import unquote

PACKAGE = "dev.conest.conest.debug"
ACTIVITY = f"{PACKAGE}/dev.conest.conest.MainActivity"
REPORT = "files/android-bootstrap-report.json"


def check_invite(payload):
    fields = payload.strip().split("|")
    if len(fields) < 15 or fields[0] not in {"ci6", "ci7"}:
        raise AssertionError("Expected a signed Conest invite")
    if not unquote(fields[11]):
        raise AssertionError("Invite has no Iroh endpoint")


def check_report(payload):
    report = json.loads(payload)
    if report.get("deadlineReached"):
        raise AssertionError("Startup reached the lab deadline")
    if report.get("nativeIrohStarted") is not True:
        raise AssertionError("Native Iroh adapter did not successfully start")
    steps = report.get("steps", [])
    if not any(step.get("step") == "invite" and step.get("ok") for step in steps):
        raise AssertionError("Startup did not complete its invite step")


def safe_startup_evidence(report_payload, log_text):
    """Fixed labels only: raw reports/logs may contain invites and identities."""
    try:
        report = json.loads(report_payload)
    except (ValueError, TypeError):
        report = {}
    if not isinstance(report, dict):
        report = {}
    failures = [line.lower() for line in log_text.splitlines()
                if "Native transport startup failed:" in line]
    patterns = {
        "address_in_use": ("address already in use", "os error 98"),
        "address_unavailable": ("cannot assign requested address", "os error 99"),
        "permission_denied": ("permission denied", "operation not permitted"),
        "android_context_missing": ("android context was not initialized",),
        "identity_mismatch": ("endpoint identity does not match",),
        "symbol_missing": ("failed to lookup symbol", "undefined symbol"),
        "timeout": ("timeoutexception", "timed out"),
        "dns": ("dns", "failed host lookup", "name resolution"),
    }
    categories = sorted({name for name, needles in patterns.items()
                         if any(needle in line for line in failures for needle in needles)})
    if failures and not categories:
        categories = ["unclassified"]
    return {
        "reportPresent": bool(report),
        "nativeIrohStarted": report.get("nativeIrohStarted") is True,
        "deadlineReached": report.get("deadlineReached") is True,
        "nativeContextLogSeen": "Android application context installed" in log_text,
        "nativeStartupFailureSeen": bool(failures),
        "nativeStartupFailureCategories": categories,
    }


def read_debug_file(adb, path):
    # exec-out can merge the remote error stream and report success for a
    # missing file. The shell protocol preserves the remote exit status.
    result = adb("shell", "run-as", PACKAGE, "cat", path, check=False)
    return result.stdout if result.returncode == 0 else ""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--serial", required=True)
    parser.add_argument("--allow-lab-device", action="store_true")
    parser.add_argument("--activity-only", action="store_true")
    args = parser.parse_args()

    def adb(*command, check=True):
        return subprocess.run(["adb", "-s", args.serial, *command],
                              capture_output=True, text=True, timeout=20,
                              check=check)

    def read(path):
        return read_debug_file(adb, path)

    emulator = adb("shell", "getprop", "ro.kernel.qemu").stdout.strip() == "1"
    if not emulator and not args.allow_lab_device:
        raise SystemExit("Refusing a physical device without explicit lab-only authorization")
    if read("files/crash/native-crash.txt"):
        raise SystemExit("Preserve and clear the previous debug-app native report before this smoke")

    def healthy():
        if read("files/crash/native-crash.txt"):
            raise AssertionError("Fresh native panic during Android bootstrap")

    try:
        # The second pass uses the persisted identity; every pass starts a
        # new process, rather than relying on an earlier activity's context.
        for attempt in range(2):
            adb("shell", "am", "force-stop", PACKAGE)
            adb("shell", "run-as", PACKAGE, "rm", "-f", REPORT, f"{REPORT}.invite")
            started = time.monotonic()
            options = ("--debug-run=none --debug-name=android-bootstrap --debug-approve --debug-power=balanced "
                       "--debug-wait=0 --debug-idle=0 --debug-linger=0 --debug-deadline=1 "
                       f"--debug-report=/data/user/0/{PACKAGE}/{REPORT}")
            adb("shell", "am", "start", "-n", ACTIVITY, "--es", "conestDebugArgs", f"'{options}'")
            deadline = started + 90
            while time.monotonic() < deadline:
                if read("files/crash/native-crash.txt"):
                    raise AssertionError("Fresh native panic during Android bootstrap")
                report, invite = read(REPORT), read(f"{REPORT}.invite")
                if report and invite:
                    check_invite(invite)
                    check_report(report)
                    break
                time.sleep(1)
            else:
                raise AssertionError("Cold-start invite/report did not complete in 90 seconds")
            pid = adb("shell", "pidof", PACKAGE).stdout.strip()
            if not pid:
                raise AssertionError("Android app exited during startup")
            healthy()
            print(f"cold start {attempt + 1}: invite and native context ready in "
                  f"{time.monotonic() - started:.1f}s (no invite or identity logged)")

        if args.activity_only:
            return
        if not emulator:
            raise AssertionError("Headless broadcast smoke is restricted to the CI emulator")
        # Reproduce the system package-replaced entry on the disposable
        # emulator. Root is needed to send this protected system broadcast;
        # never export the private service merely to make a smoke test work.
        adb("root")
        adb("wait-for-device")
        adb("shell", "am", "force-stop", PACKAGE)
        adb("shell", "am", "broadcast", "--include-stopped-packages",
            "-a", "android.intent.action.MY_PACKAGE_REPLACED",
            "-n", f"{PACKAGE}/dev.conest.conest.ConestBootReceiver")
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            pid = adb("shell", "pidof", PACKAGE, check=False).stdout.strip()
            if pid:
                break
            time.sleep(1)
        else:
            raise AssertionError("Headless process did not initialize the application context")
        time.sleep(2)
        healthy()
        services = adb("shell", "dumpsys", "activity", "services", PACKAGE).stdout
        if "ConestBackgroundService" not in services:
            raise AssertionError("The restored private background service did not remain active")
        print("headless service: native application context ready")
    except BaseException:
        # Never publish the raw report/logcat: both can contain private ids.
        try:
            pid = adb("shell", "pidof", PACKAGE, check=False).stdout.strip()
            log = (adb("logcat", "--pid=" + pid, "-d", "-t", "2000", "-s",
                       "flutter:I", "ConestNative:I", check=False).stdout
                   if pid.isdigit() else "")
            print("bootstrap failure evidence: " + json.dumps(safe_startup_evidence(read(REPORT), log)))
        except Exception:
            print("bootstrap failure evidence: unavailable")
        raise
    finally:
        adb("shell", "am", "force-stop", PACKAGE, check=False)


if __name__ == "__main__":
    main()
