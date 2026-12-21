"""Remove unused Rust build dependencies only in the hosted smoke source copy."""
import hashlib
import os
from pathlib import Path
import sys

EXPECTED = '510b4840e139e01aa299734b75472362d1966358c315e51e0df589a3ab76b77e'


def prepare(root):
    cmake = root / 'windows' / 'CMakeLists.txt'
    source = cmake.read_text(encoding='utf-8')
    if hashlib.sha256(source.encode()).hexdigest() != EXPECTED:
        raise ValueError('unexpected Windows CMake source')
    start = source.index('find_program(CARGO_EXECUTABLE cargo REQUIRED)')
    end = source.index('# Generated plugin build rules', start)
    source = source[:start] + source[end:]
    for stanza in (
        'install(PROGRAMS "${CONEST_UPDATER_BINARY}" DESTINATION "${CMAKE_INSTALL_PREFIX}"\n'
        '  COMPONENT Runtime)\n\n',
        'install(FILES "${CONEST_NATIVE_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"\n'
        '  COMPONENT Runtime)\n\n',
    ):
        if source.count(stanza) != 1:
            raise ValueError('unexpected install stanza')
        source = source.replace(stanza, '')
    cmake.write_text(source, encoding='utf-8', newline='\n')


if __name__ == '__main__':
    if os.name != 'nt' or os.environ.get('GITHUB_ACTIONS') != 'true' or len(sys.argv) != 2:
        raise SystemExit('hosted Windows smoke only')
    root = Path(sys.argv[1]).resolve(strict=True)
    temp = Path(os.environ['RUNNER_TEMP']).resolve(strict=True)
    if not root.is_relative_to(temp) or root == temp or not (root / '.conest-smoke-copy').is_file():
        raise SystemExit('expected owned temporary source copy')
    prepare(root)
    print('Removed only unused Rust targets from temporary smoke source.')
