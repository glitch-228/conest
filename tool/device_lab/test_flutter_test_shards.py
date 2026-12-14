"""Checks that the accelerated full-suite command selects every suite once."""

import importlib.util
import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "flutter_test_shards", ROOT / "tool" / "flutter_test_shards.py"
)
SHARDS = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SHARDS)


class FlutterTestShardSelectionTest(unittest.TestCase):
    def test_selects_all_discovered_suites_and_each_controller_shard_once(self):
        selected = SHARDS.test_files()
        discovered = sorted(
            path
            for path in SHARDS.TEST_ROOT.rglob("*_test.dart")
            if path != SHARDS.COMPAT_ENTRYPOINT
        )
        controller_shards = sorted(
            SHARDS.TEST_ROOT.glob("messenger_controller_shard_[0-9][0-9].dart")
        )

        self.assertEqual(selected, discovered + controller_shards)
        self.assertNotIn(SHARDS.COMPAT_ENTRYPOINT, selected)
        self.assertEqual(len(selected), len(set(selected)))
        self.assertEqual(len(controller_shards), 17)
        self.assertTrue(all(path.suffix == ".dart" for path in controller_shards))
        self.assertFalse(any(path.name.endswith("_test.dart") for path in controller_shards))

        source = (SHARDS.TEST_ROOT / "messenger_controller_test.dart").read_text()
        calls = re.findall(r"^  registerMessengerControllerShard(\d{2})\(\);$",
                           source, re.MULTILINE)
        self.assertEqual(calls, [f"{index:02d}" for index in range(1, 18)])
        parts = []
        for index in range(1, 18):
            part = SHARDS.TEST_ROOT / f"messenger_controller_shard_{index:02d}_cases.dart"
            wrapper = SHARDS.TEST_ROOT / f"messenger_controller_shard_{index:02d}.dart"
            part_text = part.read_text()
            parts.append(part_text)
            self.assertIn(f"void registerMessengerControllerShard{index:02d}()", part_text)
            self.assertIn(
                f"controller.registerMessengerControllerShard{index:02d}()",
                wrapper.read_text(),
            )

        registrations = "\n".join(parts)
        for name in (
            "deltaContentControllerTests",
            "_localizationControllerTests",
            "_xmppControllerTests",
            "_telegramControllerTests",
            "_discordControllerTests",
        ):
            self.assertEqual(registrations.count(f"{name}();"), 1)
        g9_part = SHARDS.TEST_ROOT / "g9_nostr_receipt_cases.dart"
        if g9_part.exists():
            self.assertEqual(registrations.count("_g9NostrReceiptTests();"), 1)


if __name__ == "__main__":
    unittest.main()
