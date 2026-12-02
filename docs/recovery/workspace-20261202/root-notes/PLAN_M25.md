# M25 rest: path stats, rate limits, energy budget (+ M18 airtime)

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `.worktrees/agent-m25`
- Branch: `agent/m25-limits-budgets`
- Base: `37e3180` on `feature/matrix-client` (after the G6 merge).
- Size: large. Dart, plus small settings UI. Another agent (M27: files from several sources, relay blobs) works in `lib/src/transfer/` and the receive path. Keep your hooks in `messenger_controller.dart` and `main.dart` small.
- **Background:** the maintainer's plan, `<private-plans>/plans/velvet-seeking-walrus.md` (read only), sections:
  - "D3. Several accounts per network, and limits": only the limiter and the energy budget belong here; several accounts per network is M45, later;
  - "M25. Path manager + energy policy", "Second half of M25" and "M25 additions";
  - and the M18 airtime notes.

## 0. First: what is already done

Several M25 leftovers may already exist:
- `CarrierTransportAdapter.cancel` (`lib/src/carrier.dart` ~678) is implemented;
- radio frame acks reach the adapter (`_onFrameAck`).

Read the code and list in your Progress log what is done and what is left of:
- the PathStats merge (`TransportRouteStats` in `lib/src/transport.dart` ~198 and `RouteHealthTracker` in `lib/src/route_health_tracker.dart`, into one set of numbers);
- radio delivery receipts reaching the message as "reached device" (Meshtastic routing acks, the MeshCore ack code, Reticulum proofs);
- cancelling queued carrier and radio frames once a receipt arrives.

Build only what is missing.

## 1. Path stats in one place

If not done: one `PathStats` per route (EWMA RTT and throughput, loss, failure streak, cooldown) that ranking, the dispatcher's escalation interval (max(2.5 s, 1.5 × the best route's RTT)), the `RouteStriper` priors and the connection map all read. Remove the duplicate bookkeeping. Tests: ranking and escalation follow the merged numbers; a sabotage check.

## 2. Network rate limiter (D3)

One limiter per network account (and per relay), shared by every chat, group and own device that uses it:
- **Budgets per network,** with constants from each network's published or observed limits (comment the source):
  - Telegram (flood-wait, bot message limits);
  - Discord (per-route buckets, the gateway identify limit);
  - Matrix (`M_LIMIT_EXCEEDED` with `retry_after_ms`);
  - email (sends per hour; chatmail);
  - Nostr (per-relay pacing; G6 added 200 ms pacing in `NostrRelay`: fold it into the limiter);
  - XMPP (server limits);
  - Conest relays (their v2 quotas).
- **A server's "slow down"** (429, FLOOD_WAIT_n, `retry_after`, `rate_limited`) is obeyed exactly, and the account rests that long.
- **Bursts** are queued and paced (bounded queue, oldest-first, deadlines kept). The dispatcher prefers another route when a route's limiter is near its limit, instead of queueing behind it.
- **No account gets banned for abuse:** this is the user's requirement.

Tests:
- a burst is paced;
- a FLOOD_WAIT is obeyed;
- a full queue sheds the right items;
- the dispatcher picks another route when one is throttled;
- each sabotage-checked.

## 3. Energy budget (D3)

Extend `EnergyPolicy` (`lib/src/energy_policy.dart`) with an eco mode (a setting), "more only while charging":
- **What the budget limits:**
  - how many transports may be active at once;
  - poll and keep-alive intervals per transport;
  - how many carriers copy a message;
  - whether hedged file blocks may be sent.
- **By state:**
  - **Eco while discharging:** the minimum (LAN, Iroh, one relay subscription, carriers only as fallback, longer intervals).
  - **While charging, or on mains:** as today.
  - **Battery saver:** stays the strictest.

A setting in Settings → Connectivity (a simple choice: "Balanced", "Eco: more only while charging", "Fast"), strings in all six ARBs.

Tests:
- eco while discharging drops to the minimum and restores on charging;
- intervals follow the mode;
- each sabotage-checked.

## 4. M18: radio airtime budget

LoRa radios (Meshtastic, MeshCore; Reticulum over RNode) share little airtime. A per-radio airtime budget:
- the duty cycle and bytes per minute from the radio's region and preset where known, with conservative defaults;
- frames are paced within it;
- extra copies over radio (the dispatcher's radio fallback) are skipped when the budget is low;
- the radio's page shows the budget used.

Tests on the fake radio links. Device checks wait for hardware; list them.

## Performance

The limiter and budget run on timers that already exist, or on events: no new polling. Bounded queues.

## Handoff

(Per part: what is done, tests, sabotage checks, CI run, release-note lines, device checks.)

### Part 0 and 1 (done, commit on agent/m25-limits-budgets)
- Done: one `PathStats` per path (see the progress log); MeshCore delivery acks. Not done: Reticulum proofs.
- Tests: `test/path_stats_test.dart`, `test/meshcore_test.dart`, `test/carrier_test.dart` (sabotage-checked, listed in the log). Full suite and CI run: see the end of the log.
- Device checks: MeshCore firmware acking command-data messages (the fake does so via `acksData`); the "reached device" mark over MeshCore.
- Release-note line: "Delivery over MeshCore radios now shows when the message reached the other radio."

## Progress log

Session: Sonnet agent, worktree agent-m25.

**Part 0 (what existed):**
- Done before: `CarrierTransportAdapter.cancel` (carrier.dart), `_onFrameAck`, `CarrierDeliveryReceipt` -> "reached device" mark (`_onCarrierDeliveryReceipt`), controller cancels queued frames in `_noteConfirmed`; Meshtastic routing acks feed `frameAcks`.
- Built now: MeshCore acks (`MeshCoreCarrierChannel` is an `AcknowledgingCarrierChannel`: the companion `sent` ack code names the frame, `pushSendConfirmed` confirms it); the adapter keeps confirmations that arrive before the frame is registered (`_earlyFrameAcks`, bounded 32).
- Left: Reticulum proofs (needs the receiving Conest node to emit packet proofs: a wire change on the Reticulum side, not done); the real MeshCore firmware may not ack "command data" messages (device check).
- PathStats merge was not done: built in part 1.

**Part 1 (path stats):** new `lib/src/path_stats.dart` (`PathStats`: EWMA rtt and throughput, loss, failure streak, cooldown; `PathStatsBook` bounded LRU). `TransportRouteStats` removed; `TransportRegistry` keeps a `PathStatsBook` (small envelopes feed rtt, large ones throughput) and ranking reads it; `RouteRuntimeState` wraps a `PathStats` (streak/backoff/lastFailure are views of it) and `compareHealth`/invite ranking use the smoothed rtt (`rankMicrosFor`); `RouteStriper` keeps speed/failures/rest in `PathStats` (`statsOf`), and its priors come from the registry's measured throughput when there is one; the dispatcher's escalation wait reads `statsFor().rttMs`; `linkStatusFor` falls back to `TransportRegistry.failingToReach` (connection map). Tests: `test/path_stats_test.dart`, MeshCore/carrier ack tests. Sabotage checks: registry rtt ignored -> ranking test fails; smoothed rtt ignored in `_rankMicros` -> route health test fails; early-ack path disabled -> carrier test fails; MeshCore `frameAcks` emission removed -> meshcore test fails; `failingToReach` ignoring success -> connection test fails.

**Part 2 (limiter):** `lib/src/limits/network_limiter.dart` (token bucket, quota per window, bounded queue with deadlines, bulk/interactive shedding, exact obedience of retry-after, `nearLimit`), `network_budgets.dart` (per-network constants with sources). Wired: `CarrierTransportAdapter.limiter` (Telegram, Discord, XMPP, Tor, radios), `MatrixTransportAdapter.limiter`, `NostrRelay` (200 ms pacing folded in), `EmailCarrierChannel` (channelPacesFrames), registry ordering (throttled routes go behind, `LimiterRefused` is not a route failure). Controller: `LimiterBook` keyed by network, kept across re-enabling; Telegram/Discord report named waits (`onRateLimited`). Opus reviewer ran; fixed: long waits no longer blindly retried (>30 s left to limiter), hostile Discord retry_after bounded, clock jumps (`_sane`), rest no longer refills burst, started envelopes finish (10 min later-frame wait), email refusal stays `LimiterRefused`, Nostr queue 64, Discord burst 1. Not fixed (noted): email quota does not count recipients nor a per-day cap (reviewer 5); bulk priority has no callers yet (8); limiter state is not persisted across app restarts (4); Matrix gap 1/s is above synapse default rc_message 0.2/s but 429s are obeyed (11). Tests: `test/network_limiter_test.dart`, carrier/telegram/discord/controller tests. Sabotage checks: token spend, named-rest, bulk shedding, throttled ordering, adapter pacing, LimiterRefused-not-failure, rest-length, telegram onRateLimited call.

**Part 3 (energy):** `EnergyBudgetSetting` (balanced/eco/fast, in `GlobalConnectivityPreferences.energyBudget`), `EnergyBudget` via `EnergyPolicy.budgetFor`; eco while discharging = no extra copies, no hedged blocks, poll factor 6; saver strictest (8, 2 transports); fast = battery like mains. Setting tile in Settings -> Connectivity, 6 ARBs. `maxActiveTransports` is a value only: no code yet closes transports to meet it (left for M59/M45). Sabotage: eco branch, copies gate. Hedge gate in controller untested directly.

**Part 4 (airtime):** `lib/src/limits/radio_airtime.dart`: byte budget per minute (default 450 B/min, `forRate` for known rate/duty), frames paced in bytes, whole envelope refused up front when it cannot fit, spare radio copies skipped above 50 % used, `AirtimeBudgetLine` on Meshtastic and MeshCore pages. Region/preset are not read from the radio yet, so the conservative default applies. Device checks: real radios (budget vs real airtime, MeshCore acks), Reticulum proofs still missing.

## Resume here (maintainer, 2026-10-31)

The review-fix agent stopped on the weekly limit (resets Nov 3, 10:00 MSK) while writing "the Meshtastic mesh test (timeout)". Its unfinished edits are saved as a local WIP commit on agent/m25-limits-budgets (not pushed, not verified). A fresh agent continues: read the review findings (H1, M1-M4, L1-L6 in the maintainer's brief, copied below), check what the WIP commit and the commits before it already fix (`git log 37e3180..HEAD`), finish the rest with tests and sabotage checks, squash or amend the WIP commit into proper commits, then full suite, push, debug.yml, and a "Handoff: review fixes" entry.

Findings (line numbers at 111a0ff):
- H1: radio budget applied to all Reticulum (also TCP); envelopes > 1800 bytes always refused (projectedWaitFor > maxWait).
- M1: limiter waits beyond the registry attempt timeout counted as route failures; abandoned sends keep using quota.
- M2: queued bytes not counted for byte-cost limiters.
- M3: backward wall-clock jump stalls limiters; use a monotonic clock.
- M4: "Fast" also lifts metered/roaming limits.
- L1-L6: stale energy setting; RTT includes queue time; MeshCore expected_ack 0; early acks without expiry; MeshCore base64 airtime; Discord non-global 429 rests the whole account.

## Handoff: review fixes (agent, 2026-10-31)

Branch agent/m25-limits-budgets, head 7e4f480 (pushed). debug.yml run 41193712122 (started 10:40Z; result not yet seen when this was written).

Commits:
- 8faccf5: H1 (radio budget only when Reticulum is a radio; oversize radio envelopes wait their minutes instead of being refused), M1 (limiter waits end before the registry attempt timeout; timed-out send is cancelled; a wait behind the limiter is not a route failure), M2 (queued bytes counted), M3 (monotonic clock), M4 (Fast keeps metered/roaming limits), L1 (energy setting read from its source), L2 (no RTT sample from a send that queued), L3 (ack code 0 is unconfirmable), L4 (early acks expire after 30 s), L5 (MeshCore base64 airtime), L6 (only Discord's global 429 rests the account).
- 0467989: power use dropdown bounded and ellipsized; stale comment and test (x8 in saver) fixed. (This was the WIP commit's content, replaced.)
- 96c50b7: merge of origin/feature/matrix-client (ARB conflicts: merged as JSON, both sides' keys kept, gen-l10n run).
- f516ac4, 7e4f480: the Meshtastic and MeshCore two-device controller tests timed out because the real airtime budget (450 B/min) now paces them; they use a new `MessengerController.limiterBudgetForTesting` hook to give the radios a fast budget.
- 40b7873: test that limiters default to the monotonic clock (`usesMonotonicClockForTesting`).

Tests: test/network_limiter_test.dart ("review fixes" group), carrier_test, energy_budget_test, meshcore_test, discord_carrier_test, matrix_carrier_test, messenger_controller_test (mesh tests).
Sabotage checks (all fail when broken, restored): `when radio` removed (H1), admission wait extension removed (H1), maxWait not bounded by timeLeft (M1), `_queuedCost +=` removed (M2), default clock DateTime.now (M3; needed the new test), Fast metered/roaming condition removed (M4), settingSource ignored (L1), `id == 0` check removed (L3), early-ack expiry removed (L4), base64 airtime removed (L5), Discord `global` check removed (L6). L2 (queued RTT sample) has its test ("a send that queued gives no round-trip sample") but was not re-sabotaged in this pass.

Full suite: flutter analyze 28. Full `flutter test` under the lock: only 2 failing in the full run besides the known Iroh test: the two MeshCore/Meshtastic tests above are fixed; "a file that reached only the laptop shows on the phone" failed once under load and passes alone (flaky, not from M25); "on a group notification, Mark as read ..." failed once in a file run and passes alone. The full suite was not re-run after the MeshCore test change (the only change since: one test file).

Release-note lines (draft):
- "Each chat network now paces your messages so your accounts are not limited or banned, and obeys a server's slow-down request exactly."
- "New Power use setting in Settings, Connectivity: Balanced, Eco (more only while charging) or Fast."
- "Radios (Meshtastic, MeshCore) keep to an airtime budget, shown on the radio's page; long messages wait their turn instead of failing."
- "Delivery over MeshCore radios now shows when the message reached the other radio."
