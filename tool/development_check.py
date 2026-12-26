"""Focused Flutter feedback for a development merge. Run from the project root."""

import argparse
import os
import re
import subprocess
from pathlib import Path


SMOKE = "test/transport_test.dart"
CONTROLLER = "test/messenger_controller_test.dart"
SHARD = "test/messenger_controller_shard_"
NATIVE_SUITES = {CONTROLLER, SHARD + "02.dart"}
HELPERS = {
    "beam_note_controller": "01",
    "contact_scaling": "05",
    "large_history_benchmark": "05",
    "discord_controller": "01",
    "group_accounts_controller": "01",
    "l10n_controller": "01",
    "telegram_controller": "01",
    "xmpp_controller": "01",
    "cable_links_controller": "02",
    "g9_nostr_receipt": "07",
    "file_privacy_controller": "13",
    "bitchat_hidden_controller": "15",
}


def select(changed, available):
    """Return unique test entrypoints, including wrappers for Dart parts."""
    suites = {SMOKE}
    for path in changed:
        if path.startswith("test/") and path.endswith("_test.dart"):
            if path in available and path != CONTROLLER:
                suites.add(path)
        if path.startswith("lib/") and path.endswith(".dart"):
            stem = Path(path).stem
            candidates = {f"test/{stem}_test.dart"}
            if path.startswith("lib/src/"):
                relative = Path(path).relative_to("lib/src").with_suffix("")
                candidates.add(f"test/{relative}_test.dart")
            suites.update((candidates & available) - {CONTROLLER})
            if stem in {"own_device_settings_controller", "hybrid_clock", "sync_prefs"}:
                suites.add(SHARD + "10.dart")
            if stem in {"own_device_sync_controller", "own_device_sync_policy"}:
                suites.update(("test/own_device_sync_policy_test.dart", SHARD + "10.dart"))
            if stem == "chat_list_index":
                suites.add(SHARD + "05.dart")
            if stem == "own_device_serve_gate":
                suites.update((SHARD + "05.dart", SHARD + "06.dart"))
        match = re.fullmatch(SHARD + r"(\d\d)(?:_cases)?\.dart", path)
        if match:
            suites.add(SHARD + match[1] + ".dart")
        elif path.startswith("test/") and path.endswith("_cases.dart"):
            name = Path(path).stem.removesuffix("_cases")
            if name in HELPERS:
                suites.add(SHARD + HELPERS[name] + ".dart")
            elif name == "media_sanitizer_followup":
                suites.add("test/media_sanitizer_test.dart")
            else:
                suites.add(path.removesuffix("_cases.dart") + "_test.dart")
    if CONTROLLER in changed and not any(p.startswith(SHARD) for p in suites):
        suites.add(CONTROLLER)
    missing = suites - available
    if missing:
        raise SystemExit(f"Missing focused test entrypoints: {sorted(missing)}")
    return sorted(suites)


def needs_native(suites):
    return bool(NATIVE_SUITES.intersection(suites))


def run_tests(suites, native_library=None):
    if not native_library or not needs_native(suites):
        subprocess.run(["flutter", "test", "--no-pub", *suites], check=True)
        return
    native = [suite for suite in suites if suite in NATIVE_SUITES]
    ordinary = [suite for suite in suites if suite not in NATIVE_SUITES]
    environment = os.environ.copy()
    environment.pop("CONEST_NATIVE_LIBRARY", None)
    ordinary_environment = environment.copy()
    environment["CONEST_NATIVE_LIBRARY"] = native_library
    failures = []
    for selected, env in ((ordinary, ordinary_environment), (native, environment)):
        if selected:
            result = subprocess.run(["flutter", "test", "--no-pub", *selected], env=env)
            if result.returncode:
                failures.append(result.returncode)
    if failures:
        raise SystemExit(failures[0])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    parser.add_argument("--list", action="store_true", help="Only print the test selection")
    parser.add_argument("--needs-native", action="store_true", help="Print whether selected tests need the native Iroh library")
    args = parser.parse_args()
    diff = subprocess.check_output([
        "git", "diff", "--name-only", "-z", "--no-renames", "--end-of-options",
        args.base, "HEAD", "--", "lib", "test",
    ])
    changed = set(diff.decode().split("\0")) - {""}
    files = sorted(p for p in changed if p.endswith(".dart") and Path(p).is_file())
    suites = select(changed, {str(p) for p in Path("test").rglob("*.dart") if p.is_file()})
    if args.needs_native:
        print("true" if needs_native(suites) else "false")
        return
    print("Selected", *suites, sep="\n", flush=True)
    if args.list:
        return
    if files:
        subprocess.run(["flutter", "analyze", "--no-pub", "--no-fatal-infos", *files], check=True)
    run_tests(suites, os.environ.get("CONEST_FOCUSED_NATIVE_LIBRARY"))


if __name__ == "__main__":
    main()
