"""Validate only the allowlisted output of the isolated Windows wake smoke."""

from __future__ import annotations

import re
import sys

_LINE = re.compile(
    rb"wake=1 posted=([01]) pump=([01]) "
    rb"visible=(unknown|hidden|minimized|visible) "
    rb"dart=([01]) frame=([01]) "
    rb"phase=(idle|dispatch|resize|focus|tray|menu|show|plugins)"
)


def verify_trace(data: bytes, scenario: str) -> None:
    if len(data) > 512 or not data.endswith(b"\r\n"):
        raise ValueError("incomplete or oversized trace")
    lines = data.split(b"\r\n")
    if len(lines) != 3 or lines[-1]:
        raise ValueError("expected exactly two trace records")
    records = [_LINE.fullmatch(line) for line in lines[:-1]]
    if any(record is None for record in records):
        raise ValueError("unexpected trace fields")
    second = records[1]
    if second is None:
        raise ValueError('missing final trace')
    posted, pump, visible, dart, frame, phase = second.groups()
    if scenario == "responsive":
        accepted = (posted, pump, visible, dart, frame) == (
            b"1", b"1", b"visible", b"1", b"1"
        )
    elif scenario == "hidden":
        # A hidden window need not send Dart or render a frame.
        accepted = (posted, pump, visible) == (b"1", b"1", b"hidden")
    elif scenario == "blocked":
        accepted = (posted, pump, dart, frame, phase) == (
            b"1", b"0", b"0", b"0", b"dispatch"
        )
    else:
        raise ValueError("unknown scenario")
    if not accepted:
        raise ValueError("trace did not establish the requested scenario")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("expected trace file and scenario")
    try:
        with open(sys.argv[1], "rb") as source:
            content = source.read(513)
        verify_trace(content, sys.argv[2])
    except (OSError, ValueError):
        raise SystemExit("trace verification failed") from None
    print("Trace scenario verified:", sys.argv[2])
