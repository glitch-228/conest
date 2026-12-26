"""Validate the three-party isolated call report without exposing peer identifiers."""


def _positive(value):
    return type(value) is int and value > 0


def _audio(event):
    stats = event.get("stats") or {}
    return all(_positive(stats.get(key)) for key in ("sent", "received", "played_frames"))


def problems(reports):
    devices = {r.get("deviceId") for r in reports.values()}
    if (len(reports) != 3 or len(devices) != 3 or
            not all(isinstance(d, str) and d for d in devices)):
        return ["calls: three distinct devices required"]
    if any(r.get("kind") != "calls" or r.get("deadlineReached") for r in reports.values()):
        return ["calls: missing or interrupted scenario"]
    by_id = {r["deviceId"]: r for r in reports.values()}
    hosts = [device for device, r in by_id.items()
             if any(t.get("task") == "group-call" for t in r.get("timings", []))]
    if len(hosts) != 1:
        return ["calls: expected one group call initiator"]
    host = hosts[0]
    timings = by_id[host]["timings"]
    direct = [t for t in timings if t.get("task") == "call"]
    groups = [t for t in timings if t.get("task") == "group-call"]
    why = []
    if (len(direct) != 2 or {t.get("deviceId") for t in direct} != devices - {host}
            or len({t.get("call") for t in direct}) != 2):
        why.append("calls: expected two distinct direct calls")
    else:
        for t in direct:
            peer = by_id[t["deviceId"]]
            answer = [c for c in peer.get("calls", []) if c.get("call") == t.get("call")]
            if (not t.get("call") or len(answer) != 1 or type(t.get("ms")) is not int
                    or not 0 <= t["ms"] <= 30000 or not _audio(t) or not _audio(answer[0])):
                why.append("calls: direct connection or two-way audio missing")
                break
    if len(groups) != 1 or not groups[0].get("groupCall") or not groups[0].get("groupId"):
        return why + ["calls: group session missing"]
    group = groups[0]
    if group.get("mostParticipants") != len(devices):
        why.append("calls: incomplete simultaneous group membership")
    for device, report in by_id.items():
        events = [group] if device == host else [
            c for c in report.get("calls", []) if c.get("groupCall") == group["groupCall"]
            and c.get("group") == group["groupId"]]
        if len(events) != 1:
            why.append("calls: missing or duplicate group session")
            break
        frames = events[0].get("frames") or {}
        # Legacy reports include pings, pongs and forwarded datagrams in
        # these counters. Those cannot establish per-speaker media.
        if frames.get("scope") != "audio-payloads-v1":
            why.append("calls: missing audio-only group counters")
            break
        sent = frames.get("sent") or {}
        heard = frames.get("heard") or {}
        peers = devices - {device}
        # A forwarder may be the only next hop. Each original speaker
        # must nevertheless be heard by both other participants.
        if (not any(_positive(sent.get(peer)) for peer in peers)
                or not all(_positive(heard.get(peer)) for peer in peers)
                or not _audio(events[0])):
            why.append("calls: incomplete group audio")
            break
    return why
