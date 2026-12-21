"""Generate verified source pairs, then run only on a hosted Windows worker."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
BEFORE = '9065f31ccf746cf8b390121f958f9e959033af864aed779597066625ed56bc36'
AFTER = '9ca6090e2e329597e596d1cffd217e034149847a36282038485b6ca27a8603c9'


def prepare(directory):
    source = (HERE / '../../windows/runner/win32_window.cpp').read_text(encoding='utf-8')
    start = source.index('    case WM_ACTIVATE:\n')
    end = source.index('        SetFocus(child_content_);', start)
    old = source[:start] + '    case WM_ACTIVATE:\n      if (child_content_ != nullptr) {\n' + source[end:]
    for name, body, expected in [('original', old, BEFORE), ('guarded', source, AFTER)]:
        raw = body.encode('utf-8')
        if hashlib.sha256(raw).hexdigest() != expected:
            raise ValueError(f'Unexpected runner source for {name}')
        dest = directory / name
        dest.mkdir()
        (dest / 'subject.cpp').write_bytes(raw)
    # The sole Flutter symbol in this source belongs to unused window creation.
    (directory / 'flutter_windows.h').write_text(
        'inline UINT FlutterDesktopGetDpiForMonitor(HMONITOR) { return 96; }\n',
        encoding='ascii',
    )


def main():
    if os.name != 'nt' or os.getenv('GITHUB_ACTIONS') != 'true':
        raise RuntimeError('Hosted Windows check only')
    with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as scratch:
        samples = Path(scratch)
        prepare(samples)
        build = samples / 'build'
        subprocess.run(['cmake', '-S', HERE, '-B', build, '-G', 'Visual Studio 17 2022',
                        '-A', 'x64', f'-DSAMPLES={samples.as_posix()}'], check=True)
        subprocess.run(['cmake', '--build', build, '--config', 'Release'], check=True)
        for name in ('original', 'guarded'):
            subprocess.run([build / 'Release' / (name + '.exe')], check=True, timeout=10)


if __name__ == '__main__':
    main()
