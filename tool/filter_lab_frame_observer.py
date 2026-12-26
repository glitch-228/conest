"""Keep only fixed native-observer records from an ephemeral stderr pipe."""

import json
import sys

BOOL_FIELDS = frozenset(('topVisible', 'childVisible', 'minimized',
                         'topNonempty', 'childNonempty', 'nativeCallback'))
KEYS = BOOL_FIELDS | {'kind', 'event', 'session'}


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('duplicate key')
        result[key] = value
    return result


def safe_record(line):
    try:
        value = json.loads(line, object_pairs_hook=unique_pairs)
    except (ValueError, UnicodeDecodeError, RecursionError):
        return None
    if not isinstance(value, dict) or set(value) != KEYS:
        return None
    if value['kind'] != 'conest_native_frame_observer_v1':
        return None
    if value['event'] not in ('created', 'tick', 'native_callback'):
        return None
    if value['session'] not in ('zero', 'nonzero', 'unknown'):
        return None
    if any(type(value[key]) is not bool for key in BOOL_FIELDS):
        return None
    return value


def filter_stream(source, target):
    emitted = 0
    skipping = False
    while True:
        line = source.readline(2049)
        if not line:
            return
        complete = line.endswith(b'\n')
        if skipping:
            skipping = not complete
            continue
        if len(line) > 2048 or not complete:
            skipping = not complete
            continue
        record = safe_record(line)
        if record is not None and emitted < 8:
            target.write(json.dumps(record, separators=(',', ':')) + '\n')
            target.flush()
            emitted += 1


if __name__ == '__main__':
    filter_stream(sys.stdin.buffer, sys.stdout)
