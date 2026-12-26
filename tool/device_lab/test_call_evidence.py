"""Three-party media proof, including failures formerly invisible to the gate."""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import call_evidence  # noqa: E402
import gate  # noqa: E402


def call_reports():
    names = ("android", "linux", "windows")
    stats = dict(sent=21, received=18, played_frames=14)
    reports = {}
    for device in names:
        peers = {p: 9 for p in names if p != device}
        group = dict(groupCall="room", group="lab", stats=stats.copy(),
                     frames=dict(scope="audio-payloads-v1", sent=peers.copy(), heard=peers.copy()))
        report = reports[device] = dict(deviceId=device, kind="calls", calls=[], timings=[])
        if device == "windows":
            group.update(task="group-call", mostParticipants=3, groupId="lab")
            report["timings"] = [group] + [
                dict(task="call", call=p, deviceId=p, ms=12, stats=stats.copy()) for p in peers]
        else:
            report["calls"] = [group, dict(call=device, stats=stats.copy())]
    return reports


class CallEvidenceTest(unittest.TestCase):
    def test_complete_match(self):
        self.assertEqual(call_evidence.problems(call_reports()), [])

    def test_missing_initiator_and_empty_runs(self):
        for reports in ({}, {n: {} for n in gate.DEVICES}, call_reports()):
            with self.subTest(devices=len(reports)):
                if "windows" in reports:
                    reports["windows"]["timings"] = []
                self.assertTrue(call_evidence.problems(reports))

    def test_old_mixed_counters_cannot_prove_audio(self):
        for name in gate.DEVICES:
            reports = call_reports()
            report = reports[name]
            group = (report["timings"] or report["calls"])[0]
            del group["frames"]["scope"]
            self.assertTrue(call_evidence.problems(reports))

    def test_bad_evidence(self):
        for mutation in (
                lambda r: r["windows"]["timings"][0].update(mostParticipants=2),
                lambda r: r["android"]["calls"][0].update(groupCall="prior-room"),
                lambda r: r["android"]["calls"][0]["frames"]["heard"].update(linux=0),
                lambda r: r["android"]["calls"][0]["frames"].update(sent={}),
                lambda r: r["linux"]["calls"][1]["stats"].update(sent=0),
                lambda r: r["windows"]["timings"][1].update(ms=None),
                lambda r: r["windows"]["timings"][1]["stats"].update(received=0),
                lambda r: r["windows"]["timings"][1]["stats"].update(played_frames=False),
                lambda r: r["linux"].update(deadlineReached=True),
                lambda r: r["linux"].update(deviceId="android")):
            reports = call_reports()
            mutation(reports)
            self.assertTrue(call_evidence.problems(reports))

    def test_missing_media_cannot_replace_baseline(self):
        with tempfile.TemporaryDirectory() as root:
            base = pathlib.Path(root).parent / (pathlib.Path(root).name + ".baseline")
            self.addCleanup(base.unlink, missing_ok=True)
            args = [str(base), "all-normal-calls=" + root]
            for name, report in call_reports().items():
                (pathlib.Path(root) / (name + ".json")).write_text(json.dumps(report))
            self.assertEqual(gate.main(["record", *args]), 0)
            original = base.read_bytes()
            (pathlib.Path(root) / "android.json").write_text("{}")
            self.assertEqual(gate.main(["check", *args]), 1)
            self.assertEqual(gate.main(["record", *args]), 1)
            self.assertEqual(base.read_bytes(), original)
