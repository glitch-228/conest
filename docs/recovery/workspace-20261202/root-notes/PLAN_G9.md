# G9: gate regressions on build 308 (integration/g7-g8)

First read `PLAN_AGENTS.md` in full. It holds the shared rules, including Lanes, Known pitfalls 1–20 and Strict fakes.

- **Worktree:** `.worktrees/agent-g9`
- **Branch:** `agent/g9-gate-308`
- **Base:** `integration/g7-g8` (f389855), which contains G7, G8, canary and the lab fixes.
- **Lane:** careful (delivery, retries, limiters). Find the root cause first, using evidence from the reports. Then write a failing test with a strict fake, then the fix, then a sabotage check.
- **Never touch devices or lab scripts.** Lab reports are read only.

## The gate result (2026-11-04, build 308, against the October 30 pass)

Report folders are in `<private-lab>/device-lab-reports/`. To summarize one:

```
python3 tool/device_lab/summarize.py <dir>
```

Each folder has `android.json`, `linux.json` and `windows.json` debug reports, plus `linux.log`. The baseline is `<private-lab>/gate/quick-last-pass.json`.

| Run | Folder | Result |
|---|---|---|
| all-normal, all-reverse, relay, Nostr, calls | 20261104T182952Z, T183742Z, T184416Z, T185128Z, T192109Z | ok |
| **matrix-normal-burst** | **20261104T190000Z** | Every text eventually arrives, but **message p50 54.5 s, p95 116.6 s, against a 30 s deadline**. The last pass met it. Android handling p95 2234 ms (was 768). |
| **deltaChat-normal-burst** (email) | **20261104T190411Z** | Texts confirmed 136/180 (was 180/180), received 207 (was 240). The chatmail server answered "SMTP … Too much mail from …". |
| iroh-normal-burst | 20261104T184833Z | Files 14/30 (was 15/34). Same share; probably noise. Only look at it if items 1 and 2 are done. |

## 1. Matrix messages are slow (primary)

**Evidence:** the Matrix-only run logs, per device:
- about 40× `direct_message to lab-… found no route: Bad state: No eligible transport route.`;
- about 30× `Group catch-up waiting: TimeoutException`;
- a few `Rate limit: wouldWait`.

The carrier was ready the whole run.

**Suspects** (check each against the code and logs; do not assume):
- **G7's store rule:** `_storedOn` / `excludeRouteKeys` / `_storeRefresh`, 30 min. Matrix is a store-and-forward carrier. If a retry excludes the only route (Matrix), the send finds no eligible route and waits until something else moves it. Check whether "only stores left" correctly counts as handed off for a single-carrier contact, and whether the first send (not the retry) is affected.
- **G8's lazy seal and turn tokens** on carriers.
- **Receipt batching** (`ReceiptSendQueue`, `batchedAcksV1`). The text arrives fast but the ack comes late, and the deadline measures delivered-ack time.
- **The limiter's `maxWait`** for the Matrix account (`lib/src/matrix_carrier.dart` ~348).

**Where the delay comes from:** reconstruct the timeline of a few slow messages from the reports, using `sentAt`, `handedOffAt`, `deliveredAt` and the receiver's `receivedAt`. Report whether the delay is in sending, in the carrier, or in the ack.

**Also:** Android handling p95 went up 3×. Find which handler. The report's `activity` section and `performance` may help.

## 2. Email burst under the server's limit

The chatmail server refuses with "Too much mail". G8 set our email budget to a burst of 20, then 50 per minute. Check:
- whether acks, group copies, `group_history` and `route_update` all count against the same budget;
- whether a server refusal (SMTP 4xx/5xx "Too much mail") is treated like a "slow down": back off and retry later, never counted as a route failure, never dropped;
- whether anything is lost after a refusal, compared with merely being late. The run lingers 600 s, so anything still missing at the end is a loss or a stuck retry.

Fix by root cause. If the server's real limit is lower than our budget, lower the default and make it adapt when the server refuses.

## Tests

Use strict fakes:
- a Matrix fake that stores messages;
- an SMTP fake that refuses with "Too much mail" after N messages per minute.

Each test is sabotage-checked. Run the focused tests, then the full suite under:

```
timeout 90m flock <private-lab>/flutter-test.lock
```

with a unique log, then `cp <private-lab>/pubspec.lock.mine pubspec.lock`. Push the branch and run `gh workflow run debug.yml --ref agent/g9-gate-308`.

## Handoff

(agent)

## Progress log

(agent)
