import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from . import sweep, transport_matrix


class SweepTests(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.reports = {me: dict(deviceId=me, build="369", onlyTransport="lan", contacts=[],
                                 chats=[], timings=[], events=[], steps=[]) for me in sweep.DEVICES}
        self.chats = {}
        for me, report in self.reports.items():
            for peer in self.reports:
                if me == peer:
                    continue
                def side(device):
                    return dict(deviceId=device, results=[dict(family="lanDirect", ms=42)])
                report["contacts"].append(dict(deviceId=peer, report=dict(local=side(me), remote=side(peer))))
                self.chats[me, peer] = []
                report["chats"].append(dict(deviceId=peer, messages=self.chats[me, peer]))
            self.chats[me, "g"] = []
            report["chats"].append(dict(group="fixture", groupId="g", messages=self.chats[me, "g"]))

    def evaluate(self, scenario="messages"):
        for name, report in self.reports.items():
            (self.folder / (name + ".json")).write_text(json.dumps(dict(report, kind=scenario)))
        return sweep.evaluate(self.folder, scenario)

    def send(self, sizes=(), ms=200):
        for (me, chat), messages in self.chats.items():
            peers = set(self.reports) - {me} if chat == "g" else {chat}
            for i, size in enumerate(sizes or (None,) * 3, 1):
                payload = dict(id=f"{me}-{chat}-{i}", body=f"lab {i} from private-text",
                               file="lab-file" if size else None, bytes=size)
                messages.append(dict(payload, outbound=True, state="delivered",
                                     recipients={peer: "delivered" for peer in peers},
                                     fileConfirmationsMs=[ms] * len(peers),
                                     traces=[dict(device=peer, route="lanDirect", ms=ms, mark="reachedDevice")
                                             for peer in peers]))
                for peer in peers:
                    self.chats[peer, "g" if chat == "g" else me].append(
                        dict(payload, outbound=False, available=True))

    def test_remote_clock_confirmation_is_not_a_timing_sample(self):
        self.send()
        for chats in self.chats.values():
            for message in chats:
                for trace in message.get("traces", []):
                    trace["mark"] = "confirmed"
        next(m for m in self.chats["linux", "android"] if m["outbound"])["traces"][0]["ms"] = -1
        result = self.evaluate("messages")
        for name in ("direct_text", "group_text"):
            op = result["operations"][name]
            self.assertEqual(op["confirmed"], op["expected"])
            self.assertEqual(op["samples"], 0)
            self.assertEqual(op["status"], "untested")

    def test_sender_local_receipts_are_timed_per_recipient(self):
        self.send()
        for chats in self.chats.values():
            for message in chats:
                for trace in message.get("traces", []):
                    trace.update(mark="confirmed", ms=-900, senderReceiptMs=200)
        result = self.evaluate("messages")
        self.assertEqual(result["status"], "passed")
        self.assertEqual(result["operations"]["group_text"]["samples"], 18)
        trace = next(m for m in self.chats["linux", "g"] if m["outbound"])["traces"][0]
        trace["senderReceiptMs"] = -1
        self.assertEqual(self.evaluate("messages")["operations"]["group_text"]["status"], "untested")

    def test_delivery_needs_receiver_and_sender(self):
        self.send()
        summary = self.evaluate()
        self.assertEqual(summary["status"], "passed")
        self.assertNotIn("private-text", json.dumps(summary))
        self.assertEqual(summary["operations"]["group_text"]["samples"], 18)
        rows = self.chats["linux", "g"]
        item = next(m for m in rows if not m["outbound"])
        rows.remove(item)
        self.assertEqual(self.evaluate()["status"], "failed")
        rows.extend([item, item])
        self.assertEqual(self.evaluate()["status"], "failed")

    def test_wrong_recipient_confirmation(self):
        self.send()
        m = next(m for m in self.chats["linux", "g"] if m["outbound"])
        m["recipients"] = {"android": "delivered", "linux": "read"}
        self.assertEqual(self.evaluate()["status"], "failed")

    def test_missed_deadline_and_absent_route_proof(self):
        self.send(ms=501)
        self.assertEqual(self.evaluate()["status"], "slow")
        self.chats["android", "windows"][0]["traces"][0]["route"] = "irohRelay"
        self.assertEqual(self.evaluate()["status"], "untested")

    def test_both_route_reports_required(self):
        self.assertEqual(self.evaluate("routes")["status"], "passed")
        self.reports["android"]["contacts"][0]["report"]["remote"]["deviceId"] = "android"
        self.assertEqual(self.evaluate("routes")["status"], "failed")

    def test_completed_file_requires_all_copies_and_receipts(self):
        self.send([65536, sweep.MIB, 8*sweep.MIB], 1000)
        data = self.evaluate("files")
        self.assertEqual(data["status"], "passed")
        op = data["operations"]["group_file_1048576"]
        self.assertEqual((op["samples"], op["confirmed_mib_per_second_p50"]), (6, 1.0))
        m = next(m for m in self.chats["linux", "g"] if not m["outbound"])
        m["available"] = False
        self.assertEqual(self.evaluate("files")["status"], "failed")
        m["available"] = True
        next(m for m in self.chats["android", "g"] if m["outbound"])["fileConfirmationsMs"].pop()
        self.assertEqual(self.evaluate("files")["status"], "failed")

    def test_incomplete_or_wrong_reports(self):
        self.assertEqual(sweep.evaluate(self.folder, "messages")["status"], "untested")
        self.reports["linux"]["build"] = "other"
        self.assertEqual(self.evaluate()["status"], "untested")
        self.reports["linux"]["build"] = "369"
        self.reports["linux"]["deviceId"] = "android"
        self.assertEqual(self.evaluate()["status"], "untested")

    def test_failed_step_does_not_expose_details(self):
        self.send()
        self.reports["windows"]["steps"].append(dict(ok=False, error="never publish this"))
        data = self.evaluate()
        self.assertEqual(data["status"], "failed")
        self.assertNotIn("never publish", json.dumps(data))

    def test_interactions_require_every_step(self):
        self.send()
        self.assertEqual(self.evaluate("interactions")["status"], "failed")
        for r in self.reports.values():
            r["steps"] = [dict(step=a + " fixture", ok=True) for a in
                          (["read", "edit", "reply", "react", "delete"]*3 + ["read", "cancel", "cancel"])]
        for (_, chat), rows in self.chats.items():
            rows[0]["reactions"] = {"thumb": 1}
            for _ in range(2 if chat == "g" else 1):
                rows.append(dict(outbound=False, replyTo=rows[0]["id"], body="lab reply from a"))
                rows.append(dict(outbound=False, edited=True, body="lab edited from a"))
        self.assertEqual(self.evaluate("interactions")["status"], "passed")
        self.reports["android"]["steps"].pop()
        self.assertEqual(self.evaluate("interactions")["status"], "failed")

    def test_contacts_match_observed_events(self):
        def event(me, peer, group=False):
            for task, name in ([("remove-member", "member-gone"), ("add-member", "member")]
                               if group else [("remove", "contact-gone")]):
                self.reports[me]["timings"].append(dict(task=task, deviceId=peer, group="g",
                                                         at="2026-01-01T00:00:00Z"))
                self.reports[peer]["events"].append(dict(event=name, deviceId=me, group="g",
                                                         at="2026-01-01T00:00:03Z"))
            if not group:
                for task in ("add-back", "message-after-add-back"):
                    self.reports[me]["timings"].append(dict(task=task, deviceId=peer, ms=50))
        for me in self.reports:
            for peer in self.reports:
                if peer < me:
                    event(me, peer)
                if me == "windows" and peer != me:
                    event(me, peer, True)
        self.assertEqual(self.evaluate("contacts")["status"], "untested")
        clock = self.folder / "clock.json"
        sample = {name: dict(offset_ms=0, uncertainty_ms=0) for name in self.reports}
        clock.write_text(json.dumps(dict(start=sample)))
        self.assertEqual(self.evaluate("contacts")["status"], "untested")
        sample["windows"] = dict(offset_ms=1000, uncertainty_ms=20)
        sample["android"] = dict(offset_ms=-600, uncertainty_ms=80)
        clock.write_text(json.dumps(dict(start=sample, end=sample)))
        result = self.evaluate("contacts")
        self.assertEqual(result["operations"]["group_contacts"]["p95_ms"], 4600)
        sample["android"]["uncertainty_ms"] = 3100
        clock.write_text(json.dumps(dict(start=sample, end=sample)))
        self.assertEqual(self.evaluate("contacts")["status"], "untested")
        sample["android"]["uncertainty_ms"] = 80
        clock.write_text(json.dumps(dict(start=sample, end=sample)))
        event = self.reports["android"]["events"][-1]
        event["at"] = "2026-01-01T00:00:13.400Z"
        self.assertEqual(self.evaluate("contacts")["status"], "untested")
        event["at"] = "2026-01-01T00:00:14Z"
        self.assertEqual(self.evaluate("contacts")["status"], "slow")
        event["at"] = "2026-01-01T00:00:03Z"
        self.assertEqual(self.evaluate("contacts")["status"], "passed")
        self.reports["linux"]["events"].pop()
        self.assertEqual(self.evaluate("contacts")["status"], "failed")

    def test_matrix_has_no_raw_conversation_or_device_data(self):
        self.send(ms=701)
        self.evaluate()
        rendered = transport_matrix.render([('lan', 'messages', self.folder)], simulated=True)
        self.assertIn('Synthetic rehearsal', rendered)
        self.assertIn('| LAN | Pending | Slow | Slow |', rendered)
        self.assertIn('18/18', rendered)
        self.assertNotIn('private-text', rendered)
        self.assertNotIn('linux', rendered)
        self.assertNotIn(str(self.folder), rendered)

    def test_matrix_refuses_mixed_builds(self):
        self.send()
        self.evaluate()
        previous = self.folder
        self.folder = self.folder / 'other'
        self.folder.mkdir()
        for r in self.reports.values():
            r['build'] = 'another'
        self.evaluate()
        with self.assertRaises(ValueError):
            transport_matrix.render([('lan', 'messages', previous),
                                     ('lan', 'messages', self.folder)])

    def test_matrix_missing_reports_cannot_imply_success(self):
        text = transport_matrix.render([('lan', 'files', self.folder)])
        self.assertIn('| LAN | Pending | Pending | Pending | Pending |', text)
        self.assertIn('excluded from totals — 1', text)
        self.assertIn('| Discord | Pending | Pending | Pending | N/A | N/A |', text)
