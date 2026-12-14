"""Offline checks for bounded, redacted error summaries."""
import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).parent))
import summarize


class ErrorSummaryTest(unittest.TestCase):
    def test_truncated_stages_only_append_fixed_labels(self):
        for stage in summarize.NOSTR_PUBLISH_STAGES:
            line = "2026-12-14T00:00:00.000000Z  " + "prefix " * 40
            line += "PRIVATE-BEFORE " + stage + " PRIVATE-AFTER"
            fragment = summarize.error_fragment(line)
            self.assertTrue(fragment.endswith("[" + stage + "]"))
            self.assertNotIn("PRIVATE", fragment)
            self.assertLessEqual(len(fragment), 172 + len(stage) + 3)

    def test_visible_stage_is_not_duplicated_and_redaction_remains(self):
        for stage in summarize.NOSTR_PUBLISH_STAGES:
            line = "2026-12-14T00:00:00.000000Z  " + stage + " abcdef012345 42"
            fragment = summarize.error_fragment(line)
            self.assertEqual(fragment.count(stage), 1)
            self.assertNotIn("abcdef012345", fragment)
            self.assertNotIn("42", fragment)
            self.assertIn("# #", fragment)

    def test_both_stages_and_long_prefix_reach_real_report_summary(self):
        stages = "; ".join(summarize.NOSTR_PUBLISH_STAGES)
        line = "2026-12-14T00:00:00.000000Z  [send] no route " + "x" * 240
        line += " PRIVATE-BEFORE " + stages + " PRIVATE-AFTER"
        report = {"errorHistory": line + "\n" + line}
        with tempfile.TemporaryDirectory() as temporary:
            Path(temporary, "android.json").write_text(json.dumps(report))
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                summarize.main(temporary)
        text = output.getvalue()
        for stage in summarize.NOSTR_PUBLISH_STAGES:
            self.assertEqual(text.count(stage), 1)
        self.assertIn("2 x", text)
        self.assertNotIn("PRIVATE", text)

    def test_unrecognized_tail_stays_cropped(self):
        line = " " * 28 + "visible" + "x" * 200 + "PRIVATE-AFTER"
        self.assertEqual(summarize.error_fragment(line), line[28:200])


if __name__ == "__main__":
    unittest.main()
