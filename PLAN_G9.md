# G9: gate regressions on build 308 (integration/g7-g8)

First read `/home/glitch/Documents/conest/PLAN_AGENTS.md` in full. It holds the shared rules, including Lanes, Known pitfalls 1–20 and Strict fakes.

- **Worktree:** `/home/glitch/Documents/conest/.worktrees/agent-g9`
- **Branch:** `agent/g9-gate-308`
- **Base:** `integration/g7-g8` (f389855), which contains G7, G8, canary and the lab fixes.
- **Lane:** careful (delivery, retries, limiters). Find the root cause first, using evidence from the reports. Then write a failing test with a strict fake, then the fix, then a sabotage check.
- **Never touch devices or lab scripts.** Lab reports are read only.

## The gate result (2026-11-04, build 308, against the October 30 pass)

Report folders are in `~/conest-lab/device-lab-reports/`. To summarize one:

```
python3 tool/device_lab/summarize.py <dir>
```

Each folder has `android.json`, `linux.json` and `windows.json` debug reports, plus `linux.log`. The baseline is `~/conest-lab/gate/quick-last-pass.json`.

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
timeout 90m flock ~/conest-lab/flutter-test.lock
```

with a unique log, then `cp ~/conest-lab/pubspec.lock.mine pubspec.lock`. Push the branch and run `gh workflow run debug.yml --ref agent/g9-gate-308`.

## Handoff

### Cause found (Matrix, primary), with the evidence

The delay is in the sender, in the account's own limiter. Not in the carrier, not in the server, not in the receiver.

Evidence (report `20261104T190000Z`, matrix-normal-burst, build 308; compared with `20261104T142055Z`, build 306, p50 4.3 s p95 6.5 s, and `20261030T190634Z`, the last pass, p50 0.5 s):
- Transit (receiver's `arrivedAt` minus the sender's `at`, both clocks NTP-synced) of the first message of each chat: 0.1 to 0.5 s. Then it grows by about 2.5 s per message index: 2.8, 4.7, 9.7, 14.7, 17.8 ... 44.6 s, and stays at 44.6 to 45.3 s for the next ones (the limiter's `maxWait` is 45 s). Android to Linux, DMs 1..20, made 19:01:06 to 19:01:43, arrived after 0.1, 2.8, 4.7, 9.7, 14.7, 17.8, 21.7, 24.7, 28.7, 31.6, 32.6, 36.3, 38.3, 41.3, 43.3, 71.3, 44.6, 44.7, 45.0, 75.1 s.
- No server pushback anywhere in the three devices' logs (no 429, no `M_LIMIT_EXCEEDED`, no `retry_after`). The refusals in the logs are the app's own: `Rate limit: wouldWait (turn in 45 s)` (46 in the first minute, always 45 or 46, i.e. the queue stood at `maxWait`).
- Slow messages, three timelines:
  1. Android to Linux, DM "burst 4": written 19:01:11.878, arrived +9.7 s, receipt back +33.8 s. 9.7 s in the sender's queue, then 24.1 s for the receipt, which waited in the receiver's queue behind its own messages.
  2. Android to Linux, DM "burst 16": written 19:01:36.338. Android logged `direct_message to lab-linux found no route: Rate limit: wouldWait (turn in 45 s)` at 19:01:36.474 (refused at once, queue full), so it waited for the 5 s retry tick and re-entered behind a full queue: arrived +71.3 s, receipt at once.
  3. Android group "burst 17", written 19:01:39.043: both members got it at +98 s, receipts +98.7 and +101.4 s. Group copies went through the same refusals.
- The load: from the reports, each device wrote 80 sends (20 rounds of 2 DMs and 2 group copies) in 33 to 38 s: 2.1 to 2.4 sends a second, plus receipts. The Matrix budget (`NetworkBudgets.matrix`) was gap 1 s, burst 10, one FIFO for messages, group copies, receipts and control. The queue grows by 1 to 1.5 a second, hence the linear growth above.
- Why 306 was fine: commit 60c27f6 ("a burst message is on its way once made") stopped the lab from waiting for each send. In 306 a device made 80 sends over 283 s (0.28 a second; the report took 7 min, not 3.5); in 308 over 33 to 38 s. The budget did not change; the lab now offers more than it carries. So it is not a G7/G8 logic regression, it is a capacity limit that the self-throttled lab hid.
- Synapse applies no rate limit to to-device messages of a custom type (read in its source: `send_device_message` limits only `m.room_key_request` to other users; the `sendToDevice` servlet has no limiter). The old comment ("rc_message 0.2 a second") was about room events. So 1 a second was a guess, not a server limit.

Suspects from the plan, checked:
- G7's store rule (`_storedOn`, `excludeRouteKeys`, 30 min): not a delay. The ~40 `direct_message ... found no route: No eligible transport route` per device are forced retry passes (`retryUnacknowledgedMessagesNow`, a message from the contact flushes the contact) over messages Matrix already stored; the pass correctly leaves them, and logged it as a send error each time. Fixed as noise (quiet), no behaviour change. A first send is not affected (nothing is excluded then).
- G8's lazy seal and turn tokens: not involved (the adapter seals after its turn; the frames are one each).
- Receipt batching: receipts are part of the delay (case 1: 24 s of 34) because they queue in the same FIFO behind messages; with the queue short they do not. Not changed (see Design questions).
- The limiter's `maxWait`: it is the plateau (45 s) and the cause of the 71 to 125 s tail (refused at once, retried on the 5 s tick behind a full queue), but a symptom of the capacity.
- "Group catch-up waiting: TimeoutException after 30 s" (28 a device): group history requests queued in the same limiter and timed out; they follow from the saturation.

Android handling p95 (2234 ms, was 768): no handler regression found. In this run the app was rendering (716 frames, 71% slow, the chat list rebuilt 1163 times in 215 s) while the 306 run had 0 frames and handling p95 352 ms. The same build shows the same on non-Matrix runs (Nostr 2079 ms, Conest relay 3979 ms) and build 305's Matrix run had 5354 ms. It is the debug build on the phone competing with the UI on the main isolate, varying with whether the screen was drawing. I changed nothing for it; the chat-list rebuild rate (5.4 a second on a burst) is a perf item for the UI owner.

### Cause found (email), with the evidence

Report `20261104T190411Z`. Two causes, both in how the account is paced; nothing was dropped.
1. The lab's accounts used the ordinary-provider budget. The lab keeps each device's chatmail account and hands it back with `--debug-email=MAIL,PASSWORD,IMAP,SMTP`; that went through `enableOwnEmailCarrier`, which made a config without `chatmail: true`. `NetworkBudgets.email(chatmail: false)` is gap 1.2 s, burst 10, quota 150 an hour. A device sent about 150 mails in the first 2 minutes (messages, group copies, receipts, offers, history), used the whole hour, and from 19:08:44 every send and receipt was refused with `Rate limit: wouldWait (turn in 3441 s)` (Windows; 3419 at 19:09:01 and 2776 at 19:19:43: a fixed moment, 20:06, when the first mails of the burst age out). The 600 s linger cannot outlast that. I reproduced the exact pattern with `NetworkLimiter` and the non-chatmail budget (45 s refusals for 117 s, then about 3500 s); with the chatmail budget it never goes above about 65 s.
   - This is why 44 of the 180 acks never came (the messages arrived: 207 received) and why Windows' group copies 2 to 9 were never sent (state pending for 13 minutes, nobody received them).
2. The server's own limit: `450 4.7.1 Too much mail from <...>, rate-limited until Instant{...}` (Android, 11 times, at 19:06:37, 19:07:37, 19:08:37 ... one a minute). It was treated as a failing route: `All transport routes failed: SMTP 450`, a route failure mark (`_recordFailure`), back-off and an attempt counted against the message. The channel already doubled its gap (`pushedBack()`), but the registry did not see it as a slow-down. Nothing was dropped: the messages stayed pending and were sent again, late.

Answers to the plan's questions:
- Acks, group copies, `group_history` and `route_update` all go through the same account limiter (every one is a carrier `sendEnvelope`, `channelPacesFrames` takes the turn first): yes, one budget.
- A server refusal: before, a route failure; now a wait (see fixes). Never dropped.
- Late or lost: nothing lost; everything missing at the end was stuck behind the hour's quota (1) or waiting for a retry after a refusal (2).
- The chatmail budget (burst 20, 50 a minute) is under the published 60 a minute and was not changed. The only refusals came on the ordinary budget (burst 10 plus 1.2 s gap is about 60 a minute, with the setup traffic before it). The gap still doubles after a refusal and eases after each mail that goes through (existing behaviour, kept).

### Fixes

1. `NetworkBudgets.matrix`: gap 200 ms (was 1 s), burst 10. Five sends a second, still under any limit seen; a server that does limit answers 429 with `retry_after`, which the limiter obeys exactly. (`lib/src/limits/network_budgets.dart`)
2. A server's slow-down is a wait, not a failing route: `SmtpException` is a `ServerSlowDown` (a temporary refusal that says too much / rate / limit / quota), and the transport registry treats any `ServerSlowDown` (this, Matrix 429, Telegram, Discord) like the limiter's own refusal: no failure mark, no back-off, and the result is `LimiterRefused(wouldWait)` with the server's wait if it named one, so the caller does not count the attempt. (`lib/src/email/smtp.dart`, `lib/src/email_carrier.dart`, `lib/src/transport.dart`)
3. Own email accounts: `enableOwnEmailCarrier(chatmail:)`; an account on one of `defaultChatmailDomains` is a chatmail account even when entered by hand, and an own account is never "picked by the app" (`serverPicked: false`, so it is never moved to another server). The lab file gets an optional fifth field `chatmail` (written after a sign-up, read back); the four-field files the lab already holds work through the domain rule (tarpit.fun and delta.disobey.net are in the list). (`lib/src/messenger_controller.dart`, `lib/src/debug_auto_run.dart`)
4. Noise: a retry pass that leaves out the stores holding a message and finds no other route no longer writes a `send` error (`quietWithoutOtherRoute` in `_deliverToContact`, set by `_deliverRetryPass`'s first call only). Other failures in that pass are still logged.

### Commits

- 5c47a2e Matrix budget, slow-down classification, strict Matrix server, tests
- 8475f25 chatmail own accounts, quiet retry pass, tests
- the handoff commit, then: Limiter test judged against the Matrix budget's own gap

### Tests (strict fakes) and sabotage checks

- `test/support/strict_matrix_server.dart` (new): a `MatrixCarrierChannel` that stores frames with the time they came (store and forward), can limit the account (token bucket, `M_LIMIT_EXCEEDED` with a whole-second `retry_after`), counts sends that came before a named wait was over, and treats a repeated transaction id as a retry. Plus `StepClock`.
- `test/matrix_burst_test.dart` (new): the gate's burst from one device (20 rounds, 2 s apart: 2 DMs, 2 group copies, 2 receipts) on a fake clock with the real `NetworkBudgets.matrix`:
  - unlimited server (as Synapse): every send handed off, p50 < 3 s, p95 < 10 s, max < 20 s. Red before (the `wouldWait (turn in 46 s)` refusals of the lab, reproduced exactly).
  - server at 10 a second: no refusals, nothing lost. Red before.
  - server at 2 a second with whole-second `retry_after`: the wait it names is kept (0 sends before it is over), every frame taken once or refused for a retry. Sabotage: `NetworkLimiter.run` no longer calls `pushedBack` on a server slow-down: 38 early sends, red.
- `test/server_slow_down_test.dart` (new): registry given an SMTP "Too much mail" or a Matrix 429: `LimiterRefused`, `onOutcome(false)` never called, the named wait passed on; a full mailbox (452) is still a failing route; one route's slow-down does not hide another's failure. Red before (4 failures), green after.
- `test/messenger_controller_test.dart` (existing file, 3 tests): the lab's kept account stays chatmail and gets the per-minute budget (red before: `chatmail` false); a known chatmail server entered as an own account is chatmail, `serverPicked` false, an ordinary provider keeps the hourly quota (sabotage: domain rule removed, red); a retry pass over a stored message with Matrix-like single carrier writes no `No eligible` send error and does not store it again (red before: 3 errors for 3 passes).
- Budget sabotage: the old gap (1 s) turns the first two burst tests red (that is the "red before"). Transport sabotage: the old `limiterHeld` line turns `server_slow_down_test` red (the "red before").
- Full suite: see Progress log. `flutter analyze`: 28 issues, the baseline.

### Known pitfalls checked

1 (no awaits on inbound): not touched; no new await anywhere on the inbound path. 2 (encrypt at the last queue): not touched. 3 (no timers/polling): none added. 4 (no lease held): not touched. 5 (limiter refusal is not a route failure): this is the fix, extended to a server's own slow-down. 6 and 12 (state cleared, bounded): no new state. 7 (hold expiry): none. 8 (a store is not delivery): the store rule is unchanged; only its log is quieter. 9, 10, 11: not touched. 13 (vault bytes): none. 14 (capability): no wire change. 15 (rank by receipts): a slow-down no longer demotes a route. 16 (seal at the last queue): not touched. 17 (a failing head must not block): a slow-down on the head is now a LimiterRefused, retried without counting an attempt. 18 (migrations never delete): existing accounts and vaults unchanged; the budget change is global and more generous; `serverPicked: false` applies to own accounts set up from now on. 19 (no parsing in hot paths): the SMTP slow-down regex is static and runs on a refusal only. 20 (date bombs): the burst tests use one fake clock for everything; the controller tests use the same clock pattern as their neighbours.
Group parity: the budget and the registry rule apply to every envelope, group copies included (the burst test sends group copies as separate envelopes, as the controller does).

### Lab check needed

Transports and delivery are touched. Please run on the first green debug build:
1. matrix-normal-burst (and reverse): message p95 under 30 s; no `Rate limit: wouldWait` lines; note any 429 or `retry_after` in the logs (the first sign that the lab's homeserver or a public one limits to-device).
2. deltaChat-normal-burst: texts confirmed 180/180 and received 240 by the end of the 600 s linger; no `turn in 3xxx s` anywhere; the `Too much mail` lines, if any, must not be followed by a route marked failing (the report's routes stay `emailCarrier`). The kept accounts in `~/conest-lab/email/` have four fields; the domain rule covers delta.disobey.net and tarpit.fun. If a kept account is on a server outside `defaultChatmailDomains`, append `,chatmail` to its file. Note that a run's mails count in the server's minute and the hour: do not run two email bursts back to back.
3. Android handling p95 on a Matrix or Nostr run with the screen off and on, to tell the UI from the handlers.
4. iroh-normal-burst files (14/30 vs 15/34): not looked at (items 1 and 2 first); the share is the same, as the plan said.

### Release note (plain text)

Messages over Matrix keep up with a burst: the app now allows five sends a second per Matrix account instead of one, so a run of messages and their receipts no longer queues for a minute or more. A server that asks to slow down (Matrix, email) is waited out without marking the route as failing. Email accounts on chatmail servers are paced by the server's per-minute limit even when you entered the account yourself.

### Design questions for the maintainer (not done)

- Receipts queue behind messages in the account's FIFO. Putting them first is easy in the limiter but, with one receipt per message, they could take the whole capacity from messages under a burst; they would need their own coalescing window first. With capacity above the load the queue is short and this does not show.
- A group message to N members is N requests. One `sendToDevice` can carry several users and devices, so a group copy set could be one request (about a third fewer requests on the burst). It needs a coalescing layer in the Matrix adapter that seals at the last queue; not attempted.
- An ordinary provider's hourly quota (150) stops receipts too, for the rest of the hour. Receipts are small; consider reserving a share of the quota for them.
- A send refused with `wouldWait` is retried on the 5 s tick behind whatever queued meanwhile. An event-driven retry at `retryIn - maxWait` would remove that tail; the capacity change makes it rare.
- Android: the chat list rebuilt 5.4 times a second during the burst (`activity.rebuilds`).

### Blocked

Nothing. No separate reviewer agent was run from this session (the changes are budget numbers, error classification, a log condition and a lab flag; no parsing of network data beyond a static regex on a refusal line); the maintainer's review applies.

## Progress log

- Read PLAN_AGENTS.md and this file. Worktree clean at f389855.
- Evidence first, from `~/conest-lab/device-lab-reports/20261104T190000Z` (Matrix), `...T190411Z` (email), compared with 306 (`20261104T142055Z`) and the last pass (`20261030T190634Z`). Scripts only read the reports. Findings are in the Handoff.
- Matrix: transit and receipt delay split per message from `at`, `arrivedAt` and the confirmed trace; offered load counted (2.1 to 2.4 sends a second per device in 308, 0.28 in 306, from commit 60c27f6); no server pushback in any log; Synapse source read through raw GitHub files (devicemessage.py: only `m.room_key_request` is limited; sendtodevice.py: no limiter).
- Email: the 3441 s `wouldWait` is the 150 an hour quota of the ordinary budget; reproduced in a scratch fake-clock simulation of `NetworkLimiter` (scratch file removed; not committed). Why the ordinary budget: kept lab accounts come back through `enableOwnEmailCarrier`, which made `chatmail: false`.
- Decision: raise the Matrix budget (200 ms gap, burst 10) rather than add priority ordering or group fan-out in this round: it is the smallest change that removes the cause, the server limit is not the reason for the old number, and 429 stays obeyed exactly. The other two are in Design questions.
- Decision: the server's slow-down becomes a wait in the registry for every `ServerSlowDown` (not only SMTP), because pitfall 5 applies to all of them; Telegram and Discord already carried the interface and were failing the route on a 429 too.
- Decision: own accounts on a known chatmail server are chatmail (domain list), so the lab's existing four-field files need no edit; fifth field kept for servers outside the list.
- Tests first (red): `matrix_burst_test` (wouldWait turn in 46 s as in the lab), `server_slow_down_test` (4 red), the kept-account test (chatmail false), the quiet retry (3 errors). Then fixes (green).
- The first version of the "server at 2 a second" test passed under sabotage (its sends came in clusters 1 s apart, shorter than the 0.5 s wait). Made the fake's `retry_after` a whole 2 s minimum, like a real header; now the sabotage (no `pushedBack` on a slow-down) gives 38 early sends and goes red.
- `flutter analyze`: 28 issues (baseline). New files formatted with `dart format`; hunks in existing files formatted by hand, checked against `dart format` output on copies (one line wrapped in debug_auto_run.dart); `git diff -w` clean of formatter changes. `fmt_mine.py` not run on the two big files.
- Focused tests green: matrix_burst, server_slow_down, email_carrier, transport, the Email carrier group and the new controller tests.
- Full suite (`~/conest-lab/g9-1793971086.log`, exit 0): 4 failures.
  - "native Iroh direct contact adding works without LAN or any relay": the known local-only one.
  - "relay blobs (M27 tier 2) a tampered blob is refused...": `_waitForIroh` timing under load; passes alone, nothing of mine in its path.
  - "the problem report built from a controller holds no message text...": fails alone and on the base f389855 too (checked in a temporary worktree, removed): the crash-record line for the fixed 2026-11-03 clock is not shown with today's date (pitfall 20, a date bomb in that test). Not touched.
  - "network_limiter_test: a rest does not hand out the whole burst when it ends": mine. It asserted 2 s between four turns (three gaps of the old 1 s). Now judged against the budget's own gap (3 gaps), so it still fails if the burst is handed out at once. Green now (39 pass in that file); pubspec.lock restored from `pubspec.lock.mine`.
- CI: `debug.yml` run 42224604300 on agent/g9-gate-308 (head before the limiter-test commit): all jobs green, including the real Synapse and the real mail server carrier jobs, Android, Linux and Windows builds.


## Handoff, round 2: Linux handling p95 on builds 312 to 316

Read-only analysis of the existing reports (`20261104T182952Z`, `T183742Z` as the 308 base; `20261107T091425Z`, `T092350Z`, `T111903Z`, `T112650Z`, `T191029Z`, `T192434Z`, and the Iroh run `T194221Z`). No lab run was started. Head after merging `origin/integration/g7-g8` (04d70fb): db7d366.

### What the reports show

1. **Not the Matrix budget.** In every one of these runs, the 308 base included, all three devices report `matrix NOT READY` at start and end and no message used a Matrix route. The Matrix adapter, its limiter and `NetworkBudgets.matrix` are never reached, so the 1 s to 200 ms change adds no inbound work on Linux.
2. **Linux only.** Same runs, same builds: Windows handling p95 23 to 40 ms, Android 179 to 414 ms. Linux: 243 / 68 ms (308), 4375 / 8339 (312), 1323 / 2915 (315), 11472 / 1593 (316).
3. **The batches wait, they do not compute.** The median stays 16 to 55 ms (112 ms in the 312 reverse run), and the 100 ms periodic Bitchat timer fires at the same rate in good and bad runs (9.5 to 9.8 a second), so the main isolate was not blocked: some handler awaits something.
4. **It shows in the arrivals.** Linux's inbound messages have gaps of 12.8 s and 15.8 s in the middle of the burst on 312 and 12.8 s on 316, against at most 4.4 s on 308.
5. **The Linux to Windows pair is where it goes wrong (316 all-normal, the worst run).**
   - Windows sent its first offer bundle at 19:16:28; Linux handled it at 19:17:07 (39 s).
   - Linux logged `started O9HFbTnb` but no `sending answer bundle` until 19:20:13, 185 s after the offer: the last step of the answer's retry schedule (5, 15, 45 s, 2 min), or the answer was skipped without a log; Linux's log has no send error and no "not sent" line in between.
   - Windows sent a further offer and three resets in that time (19:17:07, 19:17:09, 19:18:10, 19:18:11); Linux only handled the one at 19:20:13. Windows logged 418 `no session` lines (0 to 9 on the other runs) and dropped Linux's messages as undecryptable.
   - Linux to Windows direct messages: transit 140 to 212 s, median confirmation 178 s, 9 never confirmed (308: median 256 ms). This is also why "message fast" was missed.
   - The Iroh run on the same build has the same pair: contact p95 99 s (deadline 15 s), `contact_exchange to lab-windows ... TimeoutException`, `Rejected non-pairing Iroh traffic before contact approval` on Windows, three `Dropped ratchet_hello`. Its messages were fine (p95 0.6 s).
6. **What the G9 round changed on all three devices, in these runs.** The kept lab accounts now count as chatmail, so the email carrier carries real traffic in all-normal runs. Mail socket timers per run: Linux 14 (308) to 299 to 780, Android 0 to 92 (308) to 194 to 368, Windows 13 to 23 (308) to 95 to 252 (one run 0). In 308 Windows and Android sent every message on LAN only (copies on other routes about zero); from 312 they also send copies over email (11 to 46 a run), Nostr, the relay and Iroh (Windows 312: email 11, Nostr 42, relay 44, Iroh 45). First-contact bundles can now go by mail too: the 39 s first-offer delay is the size of an IMAP poll. This is an inference from counts, not proven.
7. **The Linux device is this shared machine.** The 316 runs overlap a full test run of the m54a agent (19:06 to 19:45 UTC in `~/conest-lab/m54a-*.log`), and 312 all-normal overlaps `int-probreport` (09:14 to 09:15). The 312 and later folders have no `energy-linux.csv`, so no load was recorded. Linux's higher median on 312 reverse fits contention. Not proven either.

### What I could not establish

Which handler holds the batches. The report has the batch total only (`performance.handling`); nothing in it, in `activity`, or in `linux.log` names a kind of envelope. I did not guess a fix for one.

### Change (diagnostics, so the next gate answers it)

- `lib/src/envelope_timing.dart` (new): `EnvelopeKindTimings` keeps the time from the start of one envelope's processing to the start of the next (its handler's awaits) per kind: at most 48 kinds (the rest as `other`, names cut to 40 characters), 256 samples per kind. Hooks in `_processEnvelopesInternal` (3 lines: `slices`, `slices.next(envelope.kind)`, `slices.finish()`), a field next to `envelopeHandling`, and `performance.handlingByKind` in the lab report (top 8 kinds by slowest envelope, with count, p50, p95, max).
- Tests: `test/envelope_timing_test.dart` (3: per kind and slowest named, batch ending early, bounded kinds), a controller test (a message between two controllers shows up under `direct_message`; sabotage: removing the `slices.next` hook gives `{}`, red), and the lab report test checks the key.
- Full suite and CI: see the Progress log below.

### What the lab should do next

1. Run all-normal on the current head with `ENERGY=1`, record `uptime` and `vmstat 5` on the Linux host for the run, and keep other agents' test suites off the machine meanwhile. Then read `performance.handlingByKind` in `linux.json`: the slowest kind is the handler.
2. Once, run all-normal with `CARRIERS=nostr,tor,bitchat,reticulum` (no email). If Linux's p95 and the Linux to Windows bring-up return to the 308 values, email as a route for first-contact control traffic is the cause.
3. In the logs, look for `sending answer bundle` within a second of `started ... to` for each pair. A gap is the answer being skipped or held.
4. Suggested, not done: log why `_sendRatchetBundle` returns early (capability check) so a skipped answer is visible; prefer LAN, Iroh and the relay for session control and keep carriers as copies only.

### Iroh files (13/36 on 04d70fb, 15/34 at the last pass)

Looked at `20261107T194221Z`. Every device received all three files from each peer (received file counts 3, 3, 3), and the texts were fine (message fast p95 0.6 s). The lower "complete" share is senders' files not confirmed: Android to Linux had one file still pending, and "file 1 MB fast" has a `never` in its p95. The same Linux to Windows contact stall as above (contact p95 99 s) is in that run, so I read the file figure as the same bring-up problem, with the base's 14/30 and the last pass's 15/34 in the same noise band. Not fixed.

## Handoff, round 3: build 326, supplied relay, matched no-email run (2026-12-01)

One fresh build-326 quick gate and a separate matched no-email all-normal burst were run against `201.58.173.168:7667`. The passing baseline remains untouched; its isolated copy also retains SHA-256 `83fa0f7f222c8733d0e2116bf7f42f6079074f7d16f12445d9b4f063b5218706`.

- [All-normal reports](</home/glitch/conest-lab/device-lab-reports/20261201T132538Z>): Android 13:25:41–13:36:29Z, Linux 13:28:30–13:36:20Z, Windows 13:30:12–13:36:11Z. [Matched no-email reports](</home/glitch/conest-lab/device-lab-reports/20261201T145224Z>): Android 14:52:29–15:01:26Z, Linux 14:54:08–14:59:23Z, Windows 14:54:32–14:59:35Z. Both used normal order, `RUN=burst`, `FRESH=1`, `WAIT=20`, `LINGER=180`, `ENERGY=1`, same build and relay. Only `CARRIERS` changed: `nostr,tor,email,bitchat,reticulum` to `nostr,tor,bitchat,reticulum`.
- Effective reports: all-normal started with Nostr, Delta Chat/email, BitChat and Reticulum ready; Tor was not ready; Matrix was not ready. No-email started with Nostr, BitChat and Reticulum ready; Tor and Matrix were not ready. Tor became ready on Linux by the end of each run, but stayed unready on Android and Windows. All three reports exist for each run. The separate no-email report and deadline summary completed; its marker is `255`, and the outer service exited `255/EXCEPTION` after report collection. No traceback identifies the cause. The quick gate itself exited `1` against baseline.
- Delivery evidence is limited to transport/report state. No-email reports contain 69 outbound messages per device, of which 66 had a confirmed route; 68 Android and 69 Linux/Windows outbound messages were in delivered state. The summary records 20 text messages delivered to each peer and 40 group text deliveries per device; group file receipts totaled six. These records do not show that a person viewed or acknowledged each message on-device.
- Linux handling: all-normal overall p95 999.259 ms (baseline 496.316 ms); `ack` was slowest by p95 at 3489.749 ms (362 samples), with 11838.995 ms max. No-email overall p95 2824.573 ms; `attachment_offer` was slowest by p95 at 3931.697 ms (8 samples), while `direct_message` had p95 1093.365 ms (153 samples) and 10141.968 ms max. Normal fast-message summary: n=234, p95 1.3 s, max 54.7 s against 2 s; no-email: n=234, p95 20.4 s, max 85.3 s. Both runs had 1 MB fast-file p95 `never` (15 samples); 10 MB and 50 MB file p95 were also `never` (15 samples each).
- The Linux log records an all-normal offer at 13:31:47.725Z and answer send 42.5 ms later, but no matching peer answer; a full Linux–Windows round-trip is not established. In no-email, an offer at 14:54:35.599Z was answered locally 81 ms later; a peer answer arrived at 14:56:07.342Z, 91.74 s after the offer. Peer attribution is not conclusive from these sanitized logs. These are protocol-log events, not user-facing confirmation.
- Quick-gate baseline comparison: **passed** Iroh, Matrix and all-normal calls. **Failed** all-normal (Linux Tor step and Linux handling p95); reverse (Linux handling p95); conestRelay (Windows relay step, text confirmations/receipts, contact-fast deadline, Windows handling p95); Nostr (text confirmations/receipts and contact-mid deadline); Delta Chat (message-carrier deadline). Overall quick result: **failed**. The all-normal and no-email deadlines also missed fast-file completion; no-email additionally missed the fast-message deadline.

### Limits and next triage

The paired runs show no improvement when email is removed, but they do not establish that email caused or did not cause the handling regression: run order, elapsed time, shared-host load and carrier readiness differ. Do not change routing from this comparison alone. The relay answered the Linux host's preflight health request, while device logs still report relay fetches as unreachable; the earlier phone health request was refused. Treat those as separate reachability evidence, not proof that relay delivery succeeded.

Next: (1) investigate the normal-run Linux `ack` handling long tail and the fast-file deadline misses; (2) correlate waits with host load and the recorded `vmstat` samples; (3) isolate the relay, Nostr and Delta Chat scenario failures against their own logs before changing routing. The build-326 Android native-context panic is preserved separately at [android-native-crash.txt](</home/glitch/conest-lab/device-lab-reports/20261201T132538Z/android-native-crash.txt>); the app remained alive and later produced an invite, so it is not established as the sole cause of the gate failures.

## Handoff, round 4: corrected Android build 334 quick gate (2026-12-01)

One standard `quick` gate ran on the exact `fc8d49a1a194246a13ef468921a2a3a7383ee1a8` debug artifact set (CI run 46701384375; 14 jobs green), at relay `201.58.173.168:7667`, with `ENERGY=1` and all normal carriers. No no-email comparison was repeated. Android, Linux and Windows reports were collected for all eight scenarios (24 JSON reports total): [all-normal](</home/glitch/conest-lab/device-lab-reports/20261201T185100Z>), [reverse](</home/glitch/conest-lab/device-lab-reports/20261201T190237Z>), [relay-only](</home/glitch/conest-lab/device-lab-reports/20261201T191347Z>), [Iroh-only](</home/glitch/conest-lab/device-lab-reports/20261201T192021Z>), [Nostr-only](</home/glitch/conest-lab/device-lab-reports/20261201T192606Z>), [Matrix-only](</home/glitch/conest-lab/device-lab-reports/20261201T193816Z>), [email-only](</home/glitch/conest-lab/device-lab-reports/20261201T194359Z>), [calls](</home/glitch/conest-lab/device-lab-reports/20261201T200054Z>). The bounded service finished normally at 20:15:45Z with gate exit 1; see [driver log](</home/glitch/conest-lab/gate-334-corrected-quick.log>). The original baseline and isolated copy remain identical (SHA-256 `83fa0f7f222c8733d0e2116bf7f42f6079074f7d16f12445d9b4f063b5218706`). No promotion.

- Against the baseline, relay-only, Iroh-only and Matrix-only were `ok`. Regressions: all-normal (Linux Reticulum readiness; message-fast deadline; Linux handling p95 2548 ms vs 496 ms), reverse (Linux Reticulum readiness; handling p95 5413 ms vs 642 ms), Nostr (43/180 text confirmations vs 69/180, 86 received vs 171, contact-mid deadline), email-only (message-carrier deadline; Linux handling p95 15146 ms vs 9118 ms), and calls (Linux and Windows Reticulum readiness; Linux handling p95 10331 ms vs 5475 ms).
- The gate's “messages handled” p95 is `performance.handling.p95Ms`: time spent inside the app processing an incoming message batch (excluding file-piece batches), not end-to-end send/receive latency. In the separate deadline summary, end-to-end fast-message p95 was 8.0 s (n=234) normal and 22.1 s (n=240) reverse against 2 s; contact p95 was 28.1 s reverse against 15 s. Both runs also failed to reach fast 1 MB file p95 within the 15 s deadline (n=15). On Linux all-normal, batch handling p95 was 2548 ms (611 batches); `ack` was slowest by-kind at 4232 ms p95 (318 samples, 24140 ms max). Reverse was 5413 ms overall; `attachment_offer` p95 was 19065 ms (8 samples). Per-kind values are envelope-processing intervals to the next envelope start, including handler awaits; they are also not end-to-end network times.
- The corrected Android report has `nativeIrohStarted=true`. In all-normal, its first/second contacts took 270.452/380.446 s from process start, versus 265.052/368.166 s on build 326; receiving-peer invite intervals were Linux 5.343 s and Windows 3.879/0.574 s (326: 4.090 s and 3.413/0.364 s). This staged pairing time is not native startup latency; it shows native initialization was observed, without an end-to-end speedup in this run.

Next: inspect Linux's all-normal `ack` interval (p95 4232 ms, n=318) and calls `group_call_signal` interval (p95 14624 ms, n=48; max 15518 ms), alongside the Linux Reticulum start/end refusal and Windows/Android link-closed reports. Correlate these waits with recorded host load before attributing the handling or delivery regressions. Nostr delivery and email-only deadline results need isolated triage; this single normal-carrier gate does not establish an email cause or justify routing changes.


Publication note (2 December 2026): the above is the saved diagnostic handoff; no delivery or routing correction is implied. Per-kind counts are lifetime event counts while percentiles use the latest bounded 256 samples per kind. Keep the failed gate and unchanged baseline until the reviewed diagnostic/readiness work identifies the awaited stage.

## Accepted remediation round — bounded stage diagnosis

Base: build 334 fc8d49a, retaining Android context bootstrap. The unchanged last-pass baseline SHA256 is 83fa0f7f222c8733d0e2116bf7f42f6079074f7d16f12445d9b4f063b5218706. Parent accepted the read-only remediation plan before this round.

Design: add fixed-name, bounded aggregate stage timers on Linux debug lab runs. Separate ack decrypt/dispatch, attachment preparation/save, group-call decrypt/receive, and ratchet peer queue/store/engine intervals. No peer ids, payloads, private logs, extra network actions or delivery changes. Timings retain bounded recent samples, lifetime count and sample count; reset/dispose invalidate in-flight observations. Preserve awaited durability, authorization, per-peer serialization and exception behavior. Tests control completion/failure and demonstrate reset fencing, bounded samples, disabled behavior and stage attribution. A fix follows only a reproduced stage diagnosis, with strict regression/sabotage evidence.

Lab: preserve installed package/data/artifacts before replacement, use exact lab device ids and shared exclusive lock, no concurrent full suite. Isolated diagnosis precedes eight-scenario quick gate; baseline remains immutable in an isolated gate directory. No tag/release/promotion.

Diagnostic checkpoint evidence: stage/kind tests 6 pass; actual controller hook test 1 pass; native ratchet + stage contracts 25 pass using existing CI-built library (no local build); analyzer 28 baseline issues. Removing the durable-store measurement hook makes the controlled gated-store regression fail; source restored and timing tests green. CI verification now includes both timing suites and the actual controller-hook regression. This is diagnostic work, not a latency correction.

## Local review follow-up: matched slow handler intervals

Independent review found global stage histograms include concurrent outbound/status ratchet work, so their percentiles cannot be joined to a particular slow handler. Local uncommitted follow-up adds a nest-safe async-zone scope around the three saved slow classes: ack, attachment_offer (not file-piece traffic), group_call_signal. Collection remains Linux debug-only. Fixed kind names, relative monotonic offset and epoch identify one sampled interval without peer/message ids, payloads, routes or wall-clock timestamps. At most16 active scopes,16 recent slow samples (100ms threshold),32 spans/sample; overflow is explicit. Nested intervals use union coverage plus explicit residual, not percentile sums. Open spans are clipped/marked incomplete; detached completion cannot rewrite a closed sample. Reset fences old work; dispose closes collection. Existing aggregate output remains coarse/outgoing-inclusive. Cache-hit reads produce no ratchetRead span: an absent read span does not prove no read was needed. Whole attachmentSave remains unsplit queue/serialization/IO until measured evidence justifies another probe.

Acceptance use: select a recorded slow handler, compare its own relative spans/duration/residual and overlapping ranges. Never infer a cause from independent aggregate percentiles. A high parent decrypt duration narrows the stage but does not prove storage until its matched queue/write/engine evidence or isolated wait explains it. Samples with missing/open/overflow spans or material residual need a narrower follow-up, not a behavior change. No95% causal closure is claimed yet; the instrumented build must reproduce a slow interval and demonstrate the awaited stage.

Validation local: pure-Dart matched assertion harness passes overlap, unrelated outgoing exclusion, injected wait, nested union/residual, same-error propagation without text, epoch/threshold/active/sample/span caps, detached completion and disabled collection. Scope-association sabotage fails at behavioral span assertion; restored harness passes. New Flutter test file mirrors these cases but could not execute: launcher needs SDK engine stamp/cache lock writes outside allowed roots, and privileged approval remains blocked; no escalation/bypass attempted. Direct Dart analysis of changed source/test paths has only5 pre-existing controller infos, no new findings. Prior uncommitted7000ms gated-store regression retained. No commit/push/device/service/journal privilege action in this slice. Fresh exact-head CI/Flutter checks and lab measurements required after publication is permitted; runtime88916d3 artifacts cannot qualify this new code.


G9 resumption: ordinary scoped approval operational after M24c publication, previous rejected actions not bypassed. Read actual335attempt2: repeated nativeIrohStarted=false after corrected APK installs; negative missing-context control genuinely fails as expected, second cold-start/headless controls do not run. No further unchanged retry. Added fixed-label failure evidence to smoke helper, PID-scoped to debug package and never raw report/log text (native context marker, fixed startup error categories only);5host tests cover redaction and unknown failure. No Android runtime behavior change or cause claim. Previous335service stillfailed before Android install at Windows ZIP separator metadata check; lockfree, exactUSBtarget repliesrothko, local8008present/4242absent. Do not install obsolete aggregate335: qualify/publish matched head and use its exact artifacts. MatchedFluttercollector tests now14pass via writableSDK; actualcontroller hook and finalanalyzer running. IndependentLunareadreview found no high-confidence ordering/privacy/bounds defect, notes descendant work intentionally belongs to its parent scope.

Matched diagnostic publication checks:14collector/kind/sampleFlutter tests pass; actualLinuxdebugcontroller hook1pass including completed matched scope; native-backedratchet+collector contracts31pass using existingCI334library (no localbuild);5Pythonstartup evidencecontrols pass; analyzer28baseline. Fast-threshold test uses an injected zero clock to avoid shared-host scheduling flakiness. Prior scope-association sabotage failedbehaviorally/restoredgreen; injected7000ms durablewrite correctlylands inwrite+peerqueue, engine0. IndependentLunareadreview foundno matchedscope/privacy/ordering blocker and no smokehelperprivacy/behavior blocker; multiprocesspidof intentionallysuppressescategories ratherthan broadeninglogaccess. No latencycause/fix claimed, no further unchanged335rerun. Nextprivatebefore/afterbundle restore and featureFFpush, singleexactheadCI, thenfreshscoped preinstall statepreservation+matchedartifactlabdiagnosis.


### 2026-12-02 — bootstrap fixture disposition after quota reset

At 19:06 MSK the advertised quota reset had passed; ordinary scoped approval successfully retrieved failed CI338 job143435532193 from run46874053180 on87409c4. Sanitized evidence: report present, nativeIrohStarted=false, deadlineReached=false, application-context marker seen, no native-start failure category seen. Negative missing-context panic refusal actually ran and passed; the first corrected cold start failed its active-adapter assertion, so second cold start/headless controls did not execute. No new Android context defect proved.

Confirmed fixture mismatch with a fake-only phone plus in-process Iroh debug run: default Automatic is intentionally Cold on phones; after identity setup selects Advanced, Cold unregisters/stops Iroh. A signed invite plus inactive adapter report is therefore valid. The identical none/zero-wait/zero-idle/zero-linger run with Balanced reports an active adapter and stays out of Cold. New controller regression covers both cases. Deliberately omitting Balanced in the positive control fails expected true/actual false; restored controls pass. Five Python smoke host tests pass. Correct only the smoke request by explicitly choosing Balanced; keep native-start, no-fresh-panic, process-alive, signed-invite, second-start and headless checks unchanged. No product energy/lifecycle behavior changed and no physical install or local build ran. Exact-head hosted bootstrap qualification remains required before lab installation.

Private runner offline audit is saved separately: fixed wildcard4242 bind preflight, shared inherited lock through preservation/install, independent bounded owned-process cleanup, and removed duplicate cleanup after unlock. Four mocked checks and a temporary-file inherited-flock check pass; this is not physical validation. M29 handoff edit remains locally backed up and separate.


### Owner correlation design (2026-12-02, accepted bounded diagnostic slice)

Build340 closed reports attribute sampled slow acknowledgments to per-peer queue waits, not engine time, but do not identify their preceding owner. Add debug-only fixed-category operation tickets with collector-relative enqueue/start/end and stage totals. Keep one flat active list capped64; tickets never reference tickets, no new per-peer map. A sampled scope captures at most16 same-peer active tickets when queued, with explicit overflow; private peer comparison tokens are never serialized. Scope refs and stage maps are bounded, clear/dispose epoch-fenced. Current operation runs in a nested Zone; unrelated peer/outbound work does not pollute its stage totals. Stage sums remain labeled overlapping, not asserted as leaf closure. Disabled collection creates no tickets/Zone. Preserve exact existing peer-tail scheduling/cleanup, rejected-tail handling, awaited durable store and account locks. Tests: delayed-store queued operation and positive unloaded control, unrelated peer exclusion, failure propagation, caps/epoch/disabled, ciphertext remains blocked until durable write. Align any subsequent physical host-pressure sample clock with collector-relative intervals before causal inference; keep frozen baseline/restore. No delivery/crypto behavior correction is authorized by correlation alone.


Owner-correlation progress: Luna's conceptual design review approved the flat bounds and unchanged scheduling/durability invariants, requiring explicit overflow/epoch fences and disabled-path proof. Implemented opaque lane matching using existing tail Future identity (no peer ID in tickets, no extra per-peer map). Fixed categories, enqueue/start/end, overlapping stage totals; account queue/read/write spans distinguish the other possible lock holder. Added collector-relative snapshot anchor so existing report finishedAt can align offsets with timestamped private vmstat; private next-driver template uses vmstat -t -S K and UTC/monotonic sampler anchor. No second physical run yet. Focused diagnostics+fake ratchet:28 pass/1 native-library skip; four changed source/test paths analyze clean. Deliberately disabling owner attachment fails gated-store matching; restored tests pass. Gated7000ms write still blocks ciphertext and same-peer status, unrelated peer passes; reported owner is encrypt and write7000ms. Unloaded control/error/reset/cap/disabled tests pass. Pending code review and exact-head CI before further lab correlation. No production latency fix inferred.

Luna code review found no queue/durability/privacy blocker. Addressed notes: global prior operation-cap loss is a separate `operationHistoryIncomplete` marker, while `queueOwnersOverflow` denotes the local16-reference cap; disabled async measure returns the original action Future (identity-tested), avoiding a wrapper. Detached-completion test compares retained samples, rather than the intentionally advancing snapshot clock; immutable span assertions remain.


### 2026-12-03 — Nostr explicit limiter signal

Saved build334 Nostr-only reports localize several distinct gaps: desktop↔desktop delivers/confirms, Android publication is heavily delayed/refused, desktop stored copies to Android lack text receiver records, and late Android→Linux arrivals lack receipts. Ready flags are insufficient. Android198 explicit slowdown errors and15 ack send failures support limiter pressure, but saved reports cannot join Nostr frames to parked/decrypted message IDs; this round does not claim to solve physical delivery.

Confirmed a narrow app defect with strict in-memory relay→carrier→real registry tests: aggregate rate-limited NostrRelayExceptions were converted to plain StateError, losing ServerSlowDown. The registry then classified an explicit limiter wait as route failure. Before-fix tests fail (serverSlowDownOf null; generic registry StateError instead LimiterRefused). Fix only the aggregate exception: a StateError subclass implements ServerSlowDown with Duration.zero (unnamed wait), preserving existing message/API expectations. Relay rest, per-relay limiter, account budgets, hedge, lazy sealing and inbound handling remain unchanged. Mixed failures retain the previous any-explicit-limit aggregate policy; ordinary refusals stay ordinary, successful storage stays successful. Test no failure streak for explicit limit and one failure for ordinary rejection. Luna conceptual review approved this boundary; code review/qualification pending. No new Nostr carrier calls or physical run.

Host clarification: swap is zram0 compressed RAM with no disk backing; earlier swap-out/disk inference was incorrect and corrected in the private recovery journal. Original failed preflight and interrupted backup are preserved. A bounded same-process observer sought both original swap ceiling and storage/CPU/memory criteria;17 windows yielded5 individual passes but a consecutive stable pair arrived too late for one complete backup plus post-backup recheck, so no further app action or measurement ran. Existing341 artifacts/profiles/baseline retained; no thresholds waived. User needs a sufficiently long quiet window for the controlled physical comparison.

Nostr validation:49 focused strict carrier/pacing/transport tests pass, final same-registry ordinary-error control passes,3 changed source/test paths analyze clean. Luna read-only code review found no blocker; import grouping note fixed. Before-fix strict carrier and registry red proofs preserve the regression evidence. Private draft checkpoint recorded separately; exact-head CI and physical Nostr-only acceptance remain required.
