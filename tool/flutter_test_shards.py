"""Run the full Flutter suite with the controller tests split into shards.

`messenger_controller_test.dart` remains the all-cases compatibility
entrypoint for existing targeted commands and plain `flutter test`. The
accelerated CI run excludes that aggregator and explicitly runs the same
registrations through independent shard entrypoints instead.
"""

import argparse
import pathlib
import subprocess
import sys


ROOT = pathlib.Path(__file__).resolve().parents[1]
TEST_ROOT = ROOT / "test"
COMPAT_ENTRYPOINT = TEST_ROOT / "messenger_controller_test.dart"


def test_files():
    discovered = sorted(
        path
        for path in TEST_ROOT.rglob("*_test.dart")
        if path != COMPAT_ENTRYPOINT
    )
    controller_shards = sorted(
        TEST_ROOT.glob("messenger_controller_shard_[0-9][0-9].dart")
    )
    if not controller_shards:
        raise SystemExit("No messenger controller test shards were found.")
    return discovered + controller_shards


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--reporter", choices=("compact", "expanded", "json"))
    parser.add_argument("--flutter", default="flutter")
    parser.add_argument("--no-pub", action="store_true")
    args = parser.parse_args(argv)
    if args.workers < 1:
        parser.error("--workers must be at least 1")

    command = [
        args.flutter,
        "test",
        f"--concurrency={args.workers}",
    ]
    if args.reporter:
        command.append(f"--reporter={args.reporter}")
    if args.no_pub:
        command.append("--no-pub")
    command.extend(str(path.relative_to(ROOT)) for path in test_files())
    return subprocess.run(command, cwd=ROOT, check=False).returncode


if __name__ == "__main__":
    sys.exit(main())
