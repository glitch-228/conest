# M33: full sync between own devices

Read `PLAN_AGENTS.md` in full first. It holds the shared rules: Lanes, Design note first, Known pitfalls 1–20 and Strict fakes.

- **Worktree:** `.worktrees/agent-m33`
- **Branch:** `agent/m33-own-device-sync`
- **Base:** `integration/g7-g8` (d794362).
  - M29 (groups by account, branch `agent/m29-groups-by-account`) is reviewed and merges into integration after the next nightly. You merge it into your branch when the main session says so.
  - Read M29's design, but do not depend on its unmerged code without saying so.
- **Lanes:**
  - **Careful:** the sync protocol and wire, storage and migrations, delivery and acks, and trust (which device may send what).
  - **Fast:** Settings → Devices UI, progress and texts.
- **Start with the design note** in this file: approach, invariants checked against Known pitfalls 1–20, failure cases, tests with strict fakes, and phases. Then stop and report. Implement only after the design review passes.

## Background (read only)

The maintainer's plan is `<private-plans>/plans/velvet-seeking-walrus.md`. Read these sections:
- **"M33. Peer-to-peer sync between own devices (after M32)"**: swarm sync, the speed policies (steady, fast after confirmation, paused) and per-type filters.
- **"5. M29e: one account on several devices"**, parts B and C: `rx`/`seen`/`reach`, digests and history pages, which already exist in part.
- **"Group 1"** item 2 (M27a: one scheduler for every transfer) and item 3 (M33 on the scheduler). Also the answer to the side question at the end of "M50": M33 reuses the group file swarm (`GroupFileScheduler` and `lib/src/transfer/`).
- **"D2. Own-device mesh"**, for what M45 adds later. Keep M33 to sync; leave transport sharing to M45.
- **The order list:** Slot A is M29 → **M33** → M45 → M30.

## Goal (user decisions, earlier)

Full own-device sync of messages, contacts, files and settings, configurable as already planned:
- `syncMode`: full, contacts only, or independent;
- per category: messages, media, files, contacts, settings, Saved;
- **Saved** has its own setting, so it can sync in full while contacts stay limited;
- **speed policies:**
  - steady by default, especially on battery;
  - fast only on unmetered networks and after the user confirms each time;
  - paused.

Files come piece by piece from every own device that has them (the swarm), over LAN, Iroh and relays, with content routing deciding which transports carry what.

## Today (verify, don't trust)

Partly built already:
- **Own-device sync:** `account_sync` events (`sent`, `rx`, `seen`, `reach`, `prefs`, `digest`, history pages), `OwnDeviceSyncPreferences`, sync speed in Settings → Devices.
- **Files through own devices:** M29e P4.
- **The transfer scheduler:** `lib/src/transfer/` from M27.

In the note's first section, find out exactly what exists and what is missing, with file:line evidence, so the design builds on it instead of rebuilding it.

## Must follow

- **Group parity:** groups sync too.
- **Battery and data:** cold mode and the energy policy apply. Nothing heavy runs in the background on metered networks. Budgets stay within bounds.
- **Performance is a release rule:** bounded work per event, no polling where events exist, and no full rescans on every change (digests).
- **Compatibility:** persisted enums are append-only. New behaviour sits behind a capability. Old own devices keep working at the old level.
- **The temporary session (M65) comes later:** keep the policy layer able to say "this device gets only a recent window, nothing heavy".

## Design note

(agent)

## Handoff

(agent)

## Progress log

(agent)
