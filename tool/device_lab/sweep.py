"""Aggregate isolated three-device reports. No chat or peer data leaves this module."""
from collections import Counter
import json
import re
from pathlib import Path

if __package__:
    from . import call_evidence, deadlines
else:
    import call_evidence
    import deadlines

DEVICES = ("android", "linux", "windows")
ROUTES = {"lan": {"lanDirect", "lanRelay"}, "iroh": {"irohDirect", "irohRelay"},
          "conestRelay": {"conestRelay", "internetDirect"}, "nostr": {"nostrCarrier"},
          "matrix": {"matrixCarrier"}, "deltaChat": {"emailCarrier"},
          "xmpp": {"xmppCarrier"}, "bitchat": {"bitchat"}, "tor": {"torOnion"},
          "reticulum": {"reticulum"}, "meshtastic": {"meshtastic"},
          "meshCore": {"meshCore"}, "discord": {"discordCarrier"},
          "telegram": {"telegramCarrier"}}
MIB = 1024 * 1024


def _ms(value):
    return type(value) is int and value >= 0


def _result(expected, matched, confirmed, times=(), limit=None, duplicates=0):
    valid = [t for t in times if _ms(t)]
    p50, p95 = (deadlines.percentile(valid, p) for p in (0.50, 0.95))
    if not expected:
        status = "untested"
    elif matched != expected or confirmed != expected or duplicates:
        status = "failed"
    elif limit is not None and len(valid) != expected:
        status = "untested"
    elif limit is not None and p95 > limit:
        status = "slow"
    else:
        status = "passed"
    return dict(status=status, expected=expected, matched=matched, confirmed=confirmed,
                samples=len(valid), p50_ms=p50, p95_ms=p95, limit_ms=limit,
                duplicates=duplicates)


def _delivery(reports, scenario, transport, group, size, limit):
    # Compare every sender/recipient pair, so an extra copy or one busy peer
    # cannot compensate for a missing group member. Only use sender clocks.
    count = 1 if size else 20 if scenario == "burst" else 3
    expected = 6 * count
    ids = {r["deviceId"] for r in reports.values()}
    outgoing, incoming = {}, Counter()
    timed_files = set()
    body = re.compile(r"lab burst ([0-9]+) from " if scenario == "burst"
                      else r"lab ([0-9]+) from ")
    sequence = set()
    duplicates = 0
    pair_counts = Counter()
    for r in reports.values():
        device = r["deviceId"]
        for chat in r.get("chats", []):
            if ("group" in chat) != group:
                continue
            scope = chat.get("groupId") if group else chat.get("deviceId")
            if not scope or (not group and scope not in ids - {device}):
                continue
            for m in chat.get("messages", []):
                if size:
                    if not m.get("file") or m.get("bytes") != size:
                        continue
                else:
                    hit = body.match(m.get("body") or "")
                    if m.get("file") or not hit or not 1 <= int(hit[1]) <= count:
                        continue
                msg = m.get("id")
                if not msg:
                    continue
                if m.get("outbound") is True:
                    marker = (device, scope, size or int(hit[1]))
                    if marker in sequence:
                        duplicates += 1
                    sequence.add(marker)
                    for peer in ids - {device} if group else (scope,):
                        key = (peer, scope if group else device, msg)
                        if key in outgoing:
                            duplicates += 1
                        outgoing[key] = (m, peer)
                        pair_counts[device, peer] += 1
                elif m.get("outbound") is False and (not size or m.get("available") is True):
                    incoming[device, scope, msg] += 1

    matched = confirmed = 0
    times = []
    for key, (m, peer) in outgoing.items():
        copies = incoming[key]
        duplicates += max(0, copies - 1)
        if not copies:
            continue
        matched += 1
        if size:
            samples = m.get("fileConfirmationsMs") or []
            need = 2 if group else 1
            if len(samples) == need and all(_ms(v) for v in samples):
                confirmed += 1
                # File confirmation times have no peer tag. Take the whole
                # list exactly once per file, after every copy is available.
                if key[1:] not in timed_files:
                    timed_files.add(key[1:])
                    times.extend(samples)
        else:
            state = (m.get("recipients") or {}).get(peer) if group else m.get("state")
            if state not in ("delivered", "read"):
                continue
            confirmed += 1
            # Old confirmed marks carry remote-clock time. Only the explicit
            # sender-local receipt observation is suitable for deadline timing.
            hits = [value for t in m.get("traces", [])
                    if t.get("route") in ROUTES[transport]
                    and (t.get("device") == peer or (not group and t.get("device") is None))
                    for value in [t.get("senderReceiptMs") if t.get("mark") == "confirmed"
                                  else t.get("ms") if t.get("mark") == "reachedDevice" else None]
                    if _ms(value)]
            if hits:
                times.append(min(hits))
    result = _result(expected, matched, confirmed, times, limit, duplicates)
    if size:
        # Sender-side time to acknowledgement includes delivery and receipts.
        result["confirmed_mib_per_second_p50"] = deadlines.percentile(
            [round((size / MIB) * 1000 / ms, 3) for ms in times if ms], 0.50)
    if (len(pair_counts) != 6 or set(pair_counts.values()) != {count}
            or set(incoming) - set(outgoing)):
        result["status"] = "failed"
    return result


def _routes(reports, transport):
    peers = {r["deviceId"] for r in reports.values()}
    pairs, times = set(), []
    for r in reports.values():
        me = r["deviceId"]
        for contact in r.get("contacts", []):
            peer = contact.get("deviceId")
            if peer not in peers - {me} or (me, peer) in pairs:
                continue
            exchange = contact.get("report") or {}
            sides = []
            for side, device in (("local", me), ("remote", peer)):
                data = exchange.get(side) or {}
                samples = [v["ms"] for v in data.get("results", [])
                           if v.get("family") in ROUTES[transport] and _ms(v.get("ms"))]
                if samples and data.get("deviceId") == device:
                    sides.append(min(samples))
            if len(sides) == 2:
                pairs.add((me, peer))
                times.append(max(sides))
    return _result(6, len(pairs), len(pairs), times)


def _offsets(folder, reports):
    # Offset is the device clock minus the reference clock. Use the
    # union of both measured bounds rather than assuming linear drift.
    path = Path(folder) / "clock.json"
    if path.is_symlink() or path.stat().st_size > 8192:
        raise ValueError()
    snapshots = json.loads(path.read_bytes())
    bounds = {}
    for name in DEVICES:
        lo, hi = [], []
        for phase in ("start", "end"):
            data = snapshots[phase][name]
            shift, error = data["offset_ms"], data["uncertainty_ms"]
            if (type(shift) is not int or abs(shift) > 3000 or not _ms(error)
                    or error > 3000 or (name == "linux" and (shift or error))):
                raise ValueError()
            lo.append(shift - error)
            hi.append(shift + error)
        bounds[reports[name]["deviceId"]] = (min(lo), max(hi))
    return bounds


def _contacts(reports, group, transport, bounds):
    tasks = {"add-member", "remove-member"} if group else {"remove", "add-back", "message-after-add-back"}
    required = 2 if group else 3
    by_id = {r["deviceId"]: r for r in reports.values()}
    pairs, times = set(), []
    uncertain = False
    tier = deadlines.TRANSPORT_GROUPS.get(transport)
    limit = deadlines.DEADLINES_MS["contact"].get(tier)
    for me, report in by_id.items():
        for timing in report.get("timings", []):
            task, peer = timing.get("task"), timing.get("deviceId")
            if task not in tasks or peer not in by_id or peer == me:
                continue
            if task in ("add-back", "message-after-add-back"):
                ms = timing.get("ms")
            else:
                event = {"remove": "contact-gone", "remove-member": "member-gone",
                         "add-member": "member"}[task]
                field = "group" if group else "deviceId"
                target = timing.get("group") if group else me
                start = deadlines._at(timing["at"])
                if not target or start.tzinfo is None:
                    raise ValueError()
                delays = [(deadlines._at(e["at"]) - start).total_seconds() * 1000
                          for e in by_id[peer].get("events", [])
                          if e.get("event") == event and e.get(field) == target]
                low = bounds[me][0] - bounds[peer][1]
                high = bounds[me][1] - bounds[peer][0]
                candidates = [int(d) for d in delays if d + high >= 0]
                ms = None
                if candidates:
                    delta = min(candidates)
                    ms = max(0, delta + (low + high) // 2)
                    if delta + low < 0 or (limit is not None and
                                            delta + low <= limit < delta + high):
                        uncertain = True
            if _ms(ms) and (task, me, peer) not in pairs:
                pairs.add((task, me, peer))
                times.append(ms)
    expected = len(tasks) * required
    result = _result(expected, len(pairs), len(pairs), times, limit)
    if uncertain and result["status"] != "failed":
        result["status"] = "untested"
    if (len({(me, peer) for _, me, peer in pairs}) != required or
            not group and len({frozenset((me, peer)) for _, me, peer in pairs}) != required):
        result["status"] = "failed"
    return result


def _interaction_steps(report):
    steps = Counter(step["step"].split()[0] for step in report.get("steps", [])
                    if step.get("ok") is True and step.get("step"))
    return (all(steps[action] == 3 for action in ("reply", "react", "edit", "delete"))
            and steps["read"] >= 4 and steps["cancel"] == 2)


def _interactions(reports, group):
    done = 0
    for report in reports.values():
        if not _interaction_steps(report):
            continue
        for chat in report.get("chats", []):
            if ("group" in chat) != group:
                continue
            messages = chat.get("messages", [])
            inbound = [m for m in messages if m.get("outbound") is False]
            targets = {m["id"] for m in messages if m.get("id")}
            required = 2 if group else 1
            if (sum(m.get("replyTo") in targets for m in inbound) == required and
                    sum(bool(m.get("edited")) and m.get("body", "").startswith("lab edited ")
                        for m in inbound) == required
                    and any(m.get("reactions") for m in messages)
                    and not any(m.get("body", "").startswith("lab delete-me ") for m in inbound)
                    and not any(m.get("file") == "lab-cancel.bin" and m.get("available") for m in inbound)):
                done += 1
    expected = 3 if group else 6
    return _result(expected, done, done)


def evaluate(folder, scenario, transport="lan"):
    """Fail closed on mismatched or absent inputs. Caller attests the kit and run."""
    issues, operations = [], {}
    try:
        if transport not in ROUTES:
            raise ValueError()
        reports = {}
        for name in DEVICES:
            path = Path(folder) / (name + ".json")
            if path.is_symlink() or path.stat().st_size > 32 * MIB:
                raise ValueError()
            r = json.loads(path.read_bytes())
            if (r.get("kind") != scenario or r.get("onlyTransport") != transport
                    or not r.get("deviceId") or not r.get("build") or r.get("deadlineReached")):
                raise ValueError()
            reports[name] = r
            if any(step.get("ok") is not True for step in r.get("steps", [])):
                issues.append(name + " reported a failed step")
        if (len({r["deviceId"] for r in reports.values()}) != 3
                or len({r["build"] for r in reports.values()}) != 1):
            raise ValueError()
        tier = deadlines.TRANSPORT_GROUPS.get(transport)
        if scenario == "routes":
            operations["routes"] = _routes(reports, transport)
        elif scenario == "calls":
            failures = call_evidence.problems(reports)
            issues.extend(failures)
            operations["calls"] = _result(1, int(not failures), int(not failures))
        elif scenario in ("messages", "files", "burst", "interactions", "contacts"):
            if scenario == "contacts":
                bounds = _offsets(folder, reports)
            for group in (False, True):
                prefix = "group_" if group else "direct_"
                if scenario in ("messages", "burst", "interactions"):
                    limit = 500 if transport == "lan" else deadlines.DEADLINES_MS["message"].get(tier)
                    operations[prefix + "text"] = _delivery(
                        reports, scenario, transport, group, None, limit)
                if scenario in ("files", "burst") and transport in ("lan", "iroh", "tor", "conestRelay"):
                    sizes = (65536, MIB, 8*MIB) if scenario == "files" else (MIB, 10*MIB, 50*MIB)
                    for size in sizes:
                        limit = None
                        if size == MIB:
                            limit = 2000 if transport == "lan" else deadlines.DEADLINES_MS["file 1 MB"].get(tier)
                        operations[prefix + "file_" + str(size)] = _delivery(
                            reports, scenario, transport, group, size, limit)
                if scenario == "contacts":
                    operations[prefix + "contacts"] = _contacts(reports, group, transport, bounds)
                if scenario == "interactions":
                    operations[prefix + "interactions"] = _interactions(reports, group)
        else:
            raise ValueError()
    except (OSError, KeyError, ValueError, TypeError, AttributeError, OverflowError, RecursionError):
        return dict(status="untested", issues=["Incomplete or mismatched reports"], operations={})
    states = {op["status"] for op in operations.values()}
    if not operations:
        states.add("untested")
    if issues:
        states.add("failed")
    status = next(s for s in ("failed", "untested", "slow", "passed") if s in states)
    return dict(status=status, issues=issues, operations=operations)
