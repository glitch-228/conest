# M38: stealth for heavily censored networks

Read `PLAN_AGENTS.md` in full first. It holds the shared rules: Lanes, Design note first, Known pitfalls 1–20, Strict fakes, and "Transports and networks follow one design".

- **Worktree:** `.worktrees/agent-m38`
- **Branch:** `agent/m38-stealth`
- **Base:** `integration/g7-g8` (04d70fb).
- **Lanes:**
  - **Careful:** everything on the wire (handshakes, framing, the relay's outer layer, TLS behaviour, probing and fallbacks) and the security of the relay.
  - **Fast:** the settings UI and texts.
- **Start with the design note** in this file. It covers the approach, the invariants checked against Known pitfalls 1–20, the failure cases, and the tests with their strict fakes. Then stop and report. Implement only after the design review passes.

## Background (read only)

The maintainer's plan is `<private-plans>/plans/velvet-seeking-walrus.md`. The relevant sections:
- **"M38. Stealth transports"**, under "Update 2026-10-13". It lists the five options:
  - TLS 443 with a decoy;
  - a Reality-like handshake;
  - Hysteria2-like QUIC;
  - SSH;
  - Conest's own variant.
- **"Group 2 (agent A): M26, then M38"**, under "Order from v0.4.1". It covers the relay outer layer, client-side anti-DPI (DoH, ClientHello fragmentation, ECH, a browser-like fingerprint), and less obvious signatures (the beacon, the relay's UDP JSON and odd headers).
- **The 2026-10-30 order, Group B item 3:** "M38: stealth … as far as it goes without a significant performance cost … Anything heavy moves to M57 (regional)."
- **The censored-network gate** (memory and plan "Update 2026-10-19"): most transports must work on the lab phone's censored Wi-Fi.

## Today (inventory first, with file:line evidence)

Part of M38 already exists from M26 and G2. Find out exactly what does:
- **Relay v2:** Noise_NK, `native/conest_relay/src/outer.rs` (TLS on 443, a WebSocket on a secret path, a decoy page), and `lib/src/relay_v2/`.
- **Circumvention:** the censorship-circumvention connector (DoH, split greeting) used by email, XMPP and others.
- **The LAN beacon:** encrypted or not, and whether it is "quiet LAN".
- **Relay UDP and v1 JSON on 7667:** what is still in the clear.
- **ECH and fingerprints:** whether any exist.

Then list what is missing against the plan's list.

## Must follow

- **Performance:** no significant cost on the normal path. Stealth switches on automatically only when probes show blocking ("blocked here" in network history), or by the user's choice. Measure the handshake and throughput cost.
- **Rust:** builds and tests run in CI only (`rust-tests.yml`). The relay is security-relevant, so active probes must get the decoy, and nothing must make an open proxy.
- **Licences:** check them before using any crate or idea (for example a uTLS-like fingerprint library). `conest_native` is MPL-2.0.
- **Compatibility:** old relays and old apps keep working. New relay features need operator opt-in, and new behaviour needs a capability.
- **Heavy work goes to M57:** anything with a significant cost or of regional value only. List those items.

## Design note

(agent)

## Handoff

(agent)

## Progress log

(agent)
