#!/usr/bin/env python3
"""Validate bounded output from the disposable no-login Android probe."""
import json
import sys


def check(data):
    if len(data) > 8192:
        raise ValueError('Probe output too long')
    lines = data.decode('utf-8').splitlines()
    if len(lines) != 3 or lines[2] != 'tdlib_android_smoke_ok':
        raise ValueError('Invalid probe output')
    for line, expected in zip(lines, ('1.8.69', '4c6377aa7386c39217878a9a56d581922ad37ca4')):
        result = json.loads(line)
        if not isinstance(result, dict) or result.get('@type') != 'optionValueString' or result.get('value') != expected:
            raise ValueError('Unexpected TDLib option')


if __name__ == '__main__':
    check(sys.stdin.buffer.read(8193))
    print('TDLib no-login Android options verified')
