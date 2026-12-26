"""Offline source and portable formatting checks; never starts the Windows app."""

import json
import io
from pathlib import Path
import subprocess
import tempfile
import unittest

from tool.filter_lab_frame_observer import filter_stream

ROOT = Path(__file__).resolve().parents[1]
RUNNER = ROOT / 'windows' / 'runner'


class LabFrameObserverTests(unittest.TestCase):
    def test_build_and_runtime_are_separately_opt_in(self):
        cmake = (RUNNER / 'CMakeLists.txt').read_text()
        main = (RUNNER / 'main.cpp').read_text()
        window = (RUNNER / 'flutter_window.cpp').read_text()
        self.assertIn('$ENV{CONEST_LAB_NATIVE_FRAME_OBSERVER}', cmake)
        self.assertIn('$ENV{CONEST_ISOLATED_LAB}', cmake)
        self.assertIn('$<$<CONFIG:Profile>:CONEST_LAB_NATIVE_FRAME_OBSERVER=1>', cmake)
        self.assertIn('#if defined(CONEST_LAB_NATIVE_FRAME_OBSERVER)', main)
        self.assertIn('argument == "--lab-native-frame-observer"', main)
        self.assertLess(main.index('argument == "--lab-native-frame-observer"'),
                        main.index('std::move(command_line_arguments)'))
        self.assertIn('if (!lab_observer_enabled_) return;', window)
        self.assertIn('lab_observer_ticks_ == 6', window)
        self.assertIn('KillTimer', window)
        for disallowed in ('BitBlt(', 'PrintWindow(', 'GetWindowText(', 'GetUserName('):
            self.assertNotIn(disallowed, window)

    def test_bounded_fixed_schema_and_disabled_observer(self):
        code = r'''
#include "lab_frame_observer.h"
#include <cstdio>
int main() {
  LabFrameState state{true, false, false, true, false, true, true};
  char out[384];
  LabFrameObserver disabled(false);
  if (disabled.Format(LabFrameEvent::kCreated, state, out, sizeof(out))) return 1;
  LabFrameObserver enabled(true);
  char small[4];
  if (enabled.Format(LabFrameEvent::kCreated, state, small, sizeof(small))) return 2;
  if (!enabled.Format(LabFrameEvent::kCreated, state, out, sizeof(out))) return 3;
  std::fputs(out, stdout);
  if (!enabled.Format(LabFrameEvent::kNativeCallback, state, out, sizeof(out))) return 4;
  std::fputs(out, stdout);
  for (int i = 0; i < 6; ++i) {
    if (!enabled.Format(LabFrameEvent::kTick, state, out, sizeof(out))) return 5;
    std::fputs(out, stdout);
  }
  if (enabled.Format(LabFrameEvent::kTick, state, out, sizeof(out))) return 6;
}
'''
        with tempfile.TemporaryDirectory(prefix='conest-frame-observer-test-') as tmp:
            source = Path(tmp) / 'probe.cc'
            source.write_text(code)
            binary = Path(tmp) / 'probe'
            subprocess.run(['g++', '-std=c++17', '-Wall', '-Wextra', '-Werror',
                            '-I', str(RUNNER), str(source), '-o', str(binary)],
                           check=True, capture_output=True)
            result = subprocess.run([str(binary)], check=True, capture_output=True, text=True)
        rows = [json.loads(line) for line in result.stdout.splitlines()]
        self.assertEqual(len(rows), 8)
        self.assertEqual(rows[0]['event'], 'created')
        self.assertFalse(rows[0]['nativeCallback'])
        self.assertEqual(rows[1]['event'], 'native_callback')
        self.assertTrue(all(row['nativeCallback'] for row in rows[1:]))
        self.assertEqual(set(rows[0]), {'kind', 'event', 'session', 'topVisible', 'childVisible',
                                       'minimized', 'topNonempty', 'childNonempty',
                                       'nativeCallback'})
        self.assertEqual(rows[0]['session'], 'nonzero')
        self.assertEqual(rows[0]['kind'], 'conest_native_frame_observer_v1')

    def test_filter_discards_noise_oversized_and_extra_fields(self):
        record = {'kind': 'conest_native_frame_observer_v1', 'event': 'tick',
                  'session': 'unknown', 'topVisible': False, 'childVisible': False,
                  'minimized': False, 'topNonempty': True, 'childNonempty': True,
                  'nativeCallback': False}
        valid = json.dumps(record).encode() + b'\n'
        extra = json.dumps({**record, 'unexpected': 'sensitive'}).encode() + b'\n'
        source = io.BytesIO(b'private noise\n' + b'x' * 3000 + b'\n' + extra + valid * 10)
        output = io.StringIO()
        filter_stream(source, output)
        self.assertEqual([json.loads(line) for line in output.getvalue().splitlines()],
                         [record] * 8)


if __name__ == '__main__':
    unittest.main()
