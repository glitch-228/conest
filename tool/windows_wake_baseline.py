"""Swap one exact Dart source only in an owned hosted smoke-source copy."""
import hashlib
import os
from pathlib import Path
import sys

BASE = '5621e2f6f45b20cf71b7d4ff32fe7c2b413cc3c0febdf0447ab5897cfeed0c24'
NEW = 'e4eb73402026c722ea6f4e1961686c55c498ce30584a371af0d4fe67634b6435'


def sha(value):
    return hashlib.sha256(value).hexdigest()


def canonical(value):
    normalized = value.replace(b'\r\n', b'\n')
    if b'\r' in normalized:
        raise ValueError('unexpected line endings')
    return normalized


def baseline_bytes(candidate):
    candidate = canonical(candidate)
    candidate_block = (
        b'    // Windows checks the parent and child before sending this ticket.\n'
        b'    // The first lifecycle notification may not have reached Dart yet.\n'
        b'    if (!_pendingRedraw ||\n'
        b'        (state != null &&\n'
        b'            state != AppLifecycleState.resumed &&\n'
        b'            state != AppLifecycleState.inactive)) {'
    )
    baseline_block = (
        b'    if (!_pendingRedraw ||\n'
        b'        (state != AppLifecycleState.resumed &&\n'
        b'            state != AppLifecycleState.inactive)) {'
    )
    if sha(candidate) != NEW or candidate.count(candidate_block) != 1:
        raise ValueError('unexpected candidate source')
    old = candidate.replace(candidate_block, baseline_block)
    if sha(old) != BASE:
        raise ValueError('unexpected baseline source')
    return old


if __name__ == '__main__':
    if os.name != 'nt' or os.environ.get('GITHUB_ACTIONS') != 'true' or len(sys.argv) != 3:
        raise SystemExit('hosted Windows smoke only')
    root = Path(sys.argv[1]).resolve(strict=True)
    temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    if not root.is_relative_to(temp) or root == temp or not (root / '.conest-smoke-copy').is_file():
        raise SystemExit('expected owned temporary source copy')
    path = root / 'lib/src/desktop_tray.dart'
    backup = root / '.candidate-desktop-tray'
    if sys.argv[2] == 'baseline':
        candidate = path.read_bytes()
        old = baseline_bytes(candidate)
        if backup.exists():
            raise SystemExit('candidate backup already exists')
        backup.write_bytes(candidate)
        path.write_bytes(old)
    elif sys.argv[2] == 'restore':
        if sha(canonical(path.read_bytes())) != BASE or sha(canonical(backup.read_bytes())) != NEW:
            raise SystemExit('source changed during baseline test')
        path.write_bytes(backup.read_bytes())
        backup.unlink()
    else:
        raise SystemExit('unknown operation')
