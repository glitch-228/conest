import importlib.util
from pathlib import Path
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('prepare_smoke', HERE / 'prepare_windows_smoke.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PreparationTest(unittest.TestCase):
    def test_only_unused_rust_dependencies_are_removed(self):
        original = (HERE / '../windows/CMakeLists.txt').read_text()
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'windows').mkdir()
            cmake = root / 'windows/CMakeLists.txt'
            cmake.write_text(original)
            module.prepare(root)
            result = cmake.read_text()
            self.assertNotIn('find_program(CARGO_EXECUTABLE', result)
            self.assertNotIn('${CONEST_UPDATER_BINARY}', result)
            self.assertNotIn('${CONEST_NATIVE_LIBRARY}', result)
            self.assertIn('add_subdirectory("runner")', result)
            self.assertIn('include(flutter/generated_plugins.cmake)', result)
            self.assertIn('install(FILES "${AOT_LIBRARY}"', result)
            cmake.write_text(original + '\n# changed\n')
            with self.assertRaises(ValueError):
                module.prepare(root)
            self.assertEqual(cmake.read_text(), original + '\n# changed\n')


if __name__ == '__main__':
    unittest.main()
