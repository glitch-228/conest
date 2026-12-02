# G7: delivery truth, phone heat, and cold mode

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `.worktrees/agent-g7`
- Branch: `agent/g7-cold-fixes`
- Base: `feature/matrix-client` after the M25 and M27 merges (the maintainer creates the worktree then).
- Size: large. Dart mostly; Kotlin only if the Android timer needs it.
- Review: an Opus code-only review at the end (cold mode changes reachability and retries).
- Order: items 1–5 first (bugs, each its own commit), then 6 (heat) with the maintainer's measurements, then 7 (cold mode).
- Source: user reports on the October 31 build (screenshots: phone sent five messages, 19:54 XMPP, 19:55 Email, 19:55 XMPP ×2, 19:57 Iroh; the receiver got only the Email and Iroh ones, yet the phone shows all five with double ticks).

## 0. Session hello leftovers (M25 review LOWs, small)

From the last Opus check of M25 (d97dc3d):
- **Fresh hello and slow answer:** the fresh hello sent after a retried answer can still overtake a slow answer. "Delivered" means a transport took the answer, for example a relay mailbox, while the hello may go over a faster direct route. Send the fresh hello over the route the answer used, or after a short delay.
- **Early hello reset:** a hello that arrives before the answer makes the offerer report a ratchet failure (`reportFailure: true` in the hello handler, ~21151) and send a reset bundle. That is one round of session churn. Decrypt hellos with `reportFailure: false` while the peer's session or identity is not known yet.
- **Pruned generation key:** drop the `containsKey(helloKey)` condition for the fresh hello, so a pruned generation key does not skip it.
- **`_requireIdentity()`** in `_sendRatchetHello` sits outside its `try`, and the fresh hello is unawaited: move it inside.
- **Formatting:** `discord_carrier.dart` ~424-430 is mis-indented inside `hold(`.
- **Test:** the offerer opens the session from the fresh hello without a reset.

## 1. Undelivered messages marked read (root cause known)

- **1:1:** `_markMessagesReadThroughMessage` (`messenger_controller.dart` ~40050) marks every earlier outbound message read on a read receipt for a later one, whatever its state (sending, sent, stored), and calls `_clearOutboundAttempt` on each. So messages that never arrived turn "read" and their retries stop: they are lost for good. In the report the 19:57 Iroh message was read, so the three XMPP ones before it turned read.
- **Groups:** the read-through branch in `_updateGroupRecipientState` (~39962) does the same per member.
- **Fix:** read-through moves only messages the recipient already confirmed (`delivered`) to `read`. Others keep their state and keep retrying. A message the recipient read but whose delivered ack was lost gets its ack again through the normal retry (the receiver re-acks a seen copy).
- **Check also:** the own-device `state`/`read` sync events must not mark undelivered messages read on the other devices.
- **Tests:** three messages, the first two never arrive, a read receipt for the third: the first two stay unconfirmed, keep retrying and arrive later; the same in a group, per member. Sabotage-check.

## 2. A relay store is not delivery

- User: "relay doesn't mean delivered, keep trying other transports".
- **Required behaviour:** until a receipt from the recipient, a store on a relay or carrier is only "handed off". Other routes keep getting copies as the energy policy allows (escalating), and the message is retried with backoff after all routes were tried. A store never shows as delivered (no double tick), and never stops copies on non-storing routes.
- **Trace first** (systematic debugging), with a test that reproduces it: what stops further routes after a store. Candidates:
  - `_runExtraCopies` (~28470): `_maxExtraCopies`; `state.storedOnCarrier` excluding the other storing carriers; `return` when `_deliverToContact` finds no route;
  - `SingleRouteFanout` on phones (no copies at all) and how the outbound retry loop treats `stored`;
  - whether a store on the Conest relay changes the message state to something the retry loop treats as done.
- **Tests:** the first route is a relay that stores but never delivers; the message still reaches the contact over another route; the bubble never shows delivered before the receipt. Sabotage-check.

## 3. Bluetooth mesh copies to contacts who are not nearby

- The mesh gets a copy even when the contact is nowhere near.
- **Fix:** a mesh copy only when the contact's mesh peer was heard lately (its announce, or a frame from it, within about 5 min), or when no other route has worked with the contact lately (the radios' rule in `_runExtraCopies`).
- **Tests:** a contact not heard on the mesh gets no mesh copy while another route works; a contact heard nearby does. Sabotage-check.

## 4. Iroh shown "blocked here" though it works sometimes

- `NetworkHistory.blockedHere` (`lib/src/network_history.dart` ~290) uses all-time counts and the last attempt: a route whose last attempt failed is "blocked" once it has failed 3 times ever. A contact being offline looks like a network block (timeouts).
- **Fix:**
  - judge over a recent window (for example 24 h);
  - any success in the window means "not blocked" (show "unreliable here" when there are both);
  - for per-peer routes (Iroh), count failures towards at least 2 different peers, or the route's own infrastructure failing (the Iroh relay), not one offline contact.
- **Tests:** intermittent success is never "blocked"; one offline contact does not block Iroh; failures to several peers with no success do. Sabotage-check.

## 5. Two times on late messages

- A message delivered more than a minute after it was sent shows both times on the bubble: when it was sent and when it was delivered (outgoing), or when it was sent and when it arrived (incoming).
- **Groups:** the delivered time for outgoing group messages is when the last active member confirmed, or "delivered to N of M" in message info.
- Message info lists every time (already partly there).
- Compact, in the time row, readable in both themes, in all six languages.
- **Tests:** widget tests for 1:1 and group, outgoing and incoming, under and over a minute.

## 6. Phone runs hot, low frame rate, with most transports on

- **Measure first.** The maintainer measures on the lab phone (CPU per thread, wakeups, frame timings, battery stats, with all transports on, idle and busy) and adds the results here under "Measurements". Agents never touch the devices.
- **You can:** add counters to the debug report (`lib/src/debug_auto_run.dart`): per-transport timers and their intervals, wakeups per minute, sockets kept open, rebuilds per second of the chat list and chat view, log lines per minute.
- **Then fix the worst offenders by evidence,** with before/after numbers: polls and keep-alives (Discord, Telegram, XMPP, Nostr, email IDLE, relay subscriptions, LAN beacon, BLE scanning), timers that fire while nothing changed, rebuilds of large widgets on every controller notification, logging in hot paths.
- The global performance rule applies (no polling where events exist, bounded work per frame and message).

## 7. Cold mode (user decisions, October 31)

- **Setting:** the M25 power setting (`EnergyBudgetSetting`) gets `cold` (appended), plus `automatic` as the new default (appended), which means:
  - **cold** on phones;
  - **cold** on desktops while running on battery (laptops);
  - **balanced** on mains.
  The user can still choose Cold, Eco, Balanced or Fast explicitly.
- **In cold mode:**
  - **One light push stays:** the Conest relay v2 `subscribe` on one relay, so messages through it still arrive in seconds.
  - **Client networks stay as they are:** Telegram, Discord and Matrix used as chat clients keep their own syncing.
  - **Every other transport is fully stopped while not used:** no listeners, sockets, polls, keep-alives, LAN beacon or BLE scanning.
  - **They wake only:**
    - on a timer, every N minutes (setting: 5, 15, 30 or 60 minutes, or manual only; default 15);
    - on a manual refresh (pull-to-refresh in the chat list, and a refresh button in chats);
    - to send: bring up the routes the message needs, deliver, stay up briefly (about 60 s) for receipts and replies, then go cold again.
  - **Per transport:** each transport's settings can say "Always on", "Cold" (default in cold mode) or "Off". Until M59's pages exist, a simple list on the Connectivity page is enough.
  - **Contacts learn that this device is cold** through its route updates: direct routes are tried briefly, then a storing route. Senders must not keep hammering a cold device's direct routes.
  - **Incoming calls** need the push connection: check that call invites reach a cold device through the relay subscription; say so on the setting if not.
  - **Android:** the background service stays (quiet). The timer is one batched wake, with no other periodic work in between.
  - **UI:** the chat list shows "Cold mode · checked 3 min ago" with the refresh action.
- **Group parity:** group sends and group fetches follow the same rules.
- **Tests:**
  - idle transports are stopped;
  - the timer wakes them, fetches, and stops them again;
  - a send wakes the needed routes and goes cold after the linger;
  - client networks are untouched;
  - the push connection is kept;
  - the per-transport override works;
  - the default per platform and per power source;
  - a contact told "cold" prefers a storing route.
  Each sabotage-checked.
- **Measure** idle CPU and wakeups on the phone before and after (the maintainer runs it). It must be clearly lower than Eco.

## Handoff

(filled by the agent after each item: commits, tests, sabotage checks, open points, release-note line)

- Item 0: commit 98ebf69. Early hello decrypts with reportFailure false while the peer has neither session nor identity (new `RatchetSessions.knowsPeer`); fresh hello after a late answer waits `freshHelloDelay` (3 s) instead of racing, no longer needs the generation key, `_requireIdentity()` moved inside the try; discord_carrier hold( indentation fixed. Test: extended "a hello that beat a slow answer" (offerer sends exactly one bundle, no reset). Sabotage: reportFailure back to true -> bundle count 2, test fails. Open: other early ratcheted traffic (route_update) from the answerer still triggers a reset on the offerer by design (the higher-id device relies on reset to recover lost state). Delay is a fixed wait, not route-aware. Note: the plan file lives only in the main checkout, so Handoff lines are written there. Release note: Setting up a secure session with a new contact no longer causes a needless extra round of session resets.

- Item 1: commit ced11b8. `_markMessagesReadThroughMessage` and the read-through branch of `_updateGroupRecipientState` move only the target and already `delivered` messages to read; everything else keeps state and retry. Own-device `state`/`read` sync events call the same function, so they are covered. Tests (Read marks group): 1:1 and group, two messages lost at the relay, third read, first two stay awaiting ack, then arrive and turn delivered after a retry. Sabotage: removing both guards makes both tests fail. Open: a message the recipient read whose delivered ack was lost stays at its old state until the retry makes the receiver re-ack. Release note: Messages that did not arrive are no longer shown as read when you read a later one, and they are sent again.

- Item 2: commits 1aa149a and the group test commit after it. Trace: a store on a relay or carrier (`TransportPathKind.storeForward`) is never recorded as unconfirmed (`_noteHandedOff` returned early), so it never gave way: the retry picked the same storing route first at every pass whenever it outranked a route that had failed or was cooling (Iroh), and `SingleRouteFanout` (battery saver, Eco) sends no copies, so the other routes were only reached when the cool-down ran out. In escalating modes `_runExtraCopies` also excludes every route a copy already used. Fix: `_storedOn` (per message and route, bounded 2048 messages, 16 routes) remembers stores; `_deliverRetry` (chats and groups) tries the other routes first (`excludeRouteKeys`); with only stores left the retry counts as handed off and stores again only after 30 min (`_storeRefresh`) instead of at every pass. A store keeps state relayed (no double tick, existing behaviour). Tests (Several routes, with a `_KeepingAdapter` fake mailbox carrier and two fake swallowing routes): failing Iroh with saver/battery/mains, group, and two routes that take and lose the message are both retried over passes. Sabotage: exclusion switched off makes saver, battery and mains swallow tests and the group test fail. Open: the retry pass always tries the other routes before the stored one, which costs a failed attempt per pass when the contact is only reachable by the store route (bounded by the existing retry backoff; background passes log nothing). I tried a round reset of the copy state and dropped it: first-route rotation through the suspect logic already covers it. Release note: A message that a relay or mailbox has only stored no longer counts as delivered, and Conest keeps trying the contact's other routes until they confirm it.

- Item 3: commit below in the log (see git log, "Send a Bluetooth mesh copy only to contacts who can be nearby"). In `_runExtraCopies` the `bitchat` kind is allowed only when `_meshHeardAt[contact]` is under 5 min old (set from every authenticated mesh frame via `_noteMeshFrameFrom` in the channel's `onFrame`) or when no route has had a two-way success with the contact for 5 min (same rule as the radios). Open: Conest pairs do not announce on the mesh, so "heard" means a Conest frame from the contact, not a bitchat announce; ordinary delivery (not copies) is unchanged. Tests (Several routes > Bluetooth mesh copies): not heard and another route works -> no mesh copy; heard -> copy; no route worked for 10 min -> copy. Sabotage: condition forced true fails the first test, forced false fails the other two. Release note: Messages are no longer copied over Bluetooth mesh to contacts who are not nearby.

- Item 4: commit 920fab3. `RouteOutcome.recent` keeps the last 24 failures (time, kind, 8-char digest of the contact, optional, backwards compatible JSON `recent`); `NetworkHistory.blockedHere({now})` judges over `judgeWindow` (24 h; default reference is the network's last activity): no success in the window, at least 3 blocking failures that are at least half of the window's failures, and for `perPeerRoutes` (iroh, tor) failures for at least 2 contacts or any failure not tied to a contact. New `unreliableHere` (success and block-like failures in the window) shows "unreliable on this network" (new string `connectionsRouteUnreliable`, six languages) in the connections screen. `TransportRegistry.onOutcome` now also passes the device id. Tests in network_history_test.dart: intermittent success is unreliable not blocked; one offline contact does not block Iroh, two contacts or infrastructure do; only the last day counts; JSON round trip. Sabotage: peer rule, window and success rule each switched off fails its test. Open: carrier failures with a contact (a mail address bouncing) still count as account failures; old stored histories lose their old verdicts (no recent events). Release note: A connection that works some of the time, or fails only for one contact who is offline, is no longer shown as blocked on this network.

- Item 5: commit "Show both times on a message that came late". New `lib/src/ui/message_times.dart` (`MessageTimes`, `MessageTimeLabel`), hooked into the two bubble time rows in main.dart (chat and group); message details reuse `MessageTimes.firstReachedAt` and a group section line "Delivered to N of M" (`messageDeliveredToCount`); strings `messageTimeDelivered`, `messageTimeArrived`, `messageDeliveredToCount` in six languages. Rule: outgoing = first route receipt time (group: latest of the members still counted, only once all have it); incoming = `receivedAt`, corrected by the known sender clock offset; shown when the gap is over 1 minute; a different day adds the short date. Tests (test/message_times_test.dart, widget tests): 1:1 and group, outgoing and incoming, under/over a minute, different day, canceled member ignored, clock offset, group count in details, dark and light theme at a narrow width. Sabotage: threshold, incoming threshold, last-vs-first member, clock offset each fail a test. Open: no test inside the full app bubble (the hook is a one-line swap); an incoming group backlog replayed after joining also shows "arrived" late times. Release note: When a message reaches you or your contact more than a minute after it was sent, the bubble now shows both the sent time and the delivery or arrival time.

- Item 6 (counters only): commit 94b911e. New `lib/src/activity_counters.dart`, switched on only by a debug run (`ActivityCounters.enabled`): a zone specification on main()'s `runZonedGuarded` counts every Timer/Timer.periodic made (origin = first `package:conest` stack frame, interval, created, active, fires, per-minute rate), dart:io socket opens/closes/listeners by remote port (`IOOverrides`), rebuilds per second of the home/chat list (`_HomeScreenState`, `_CourierHomeState`, `_GarrisonHomeState`) and chat view (`_ChatPanelState`, `_GroupChatPanelState`), controller `notifyListeners` per minute, and debug-log lines per minute. The debug report has `activity` (whole run) and `activity.idle` (the idle minutes only). Tests: test/activity_counters_test.dart (timer origin/intervals/fires/active, nothing counted when off, rebuild rates and snapshot narrowing, sockets). Sabotage: counting while disabled, and the disabled branch of the timer zone, each fail a test. Fixes by evidence NOT done: the Measurements section was still empty when I finished; the maintainer's first numbers (busy CPU 2000-2700 s/h on the phone even Iroh-only, 700+ MB) need a lab run with the new `activity` section to name the offender. Cold mode (item 7) already stops most idle timers/sockets. Open: sockets of native code (Iroh in Rust, Kotlin BLE) are not visible to Dart's IOOverrides; the report counts Dart sockets only. Release note: none for users (lab report only).
- Item 6 fix by evidence (commit 4f9adb6): the phone measurements put the steady cost on the main Dart isolate. The clearest offender found in code: `FfiNativeIrohBridge` polled the native endpoint with a 40 ms `Timer.periodic` (25 polls/s forever; each with two isolate round trips, two ReceivePorts, two 5 s timeouts, plus the datagram poll). New `AdaptivePoll` (lib/src/adaptive_poll.dart): 40 ms while anything was sent or arrived in the last 15 s, 250 ms otherwise, and the call-media (datagram) poll is skipped while idle. Test: test/adaptive_poll_test.dart (sabotaged: constant fast interval fails). Not measured: needs the phone (native code cannot run here); expected effect is the bulk of the 666/415 s/h idle figure; the new `activity` report section shows the remaining timers. Other periodic sources reviewed and left: relay_v2 keepalive and relay_client heartbeat (the push connection), nostr/xmpp keepalives (stopped by cold mode), UI-only timers (voice preview, call overlay, pairing code ticker: only while shown), the 5 s pairing-beacon check (stopped by cold mode/LAN off). Idle latency of an incoming Iroh message rises by at most 250 ms. Release note: Lower battery and CPU use while the app is idle.
- Item 7: commit fb94c29. `EnergyBudgetSetting` gains `cold` and `automatic` (appended; unknown or missing = automatic; Balanced is now stored explicitly; the default Automatic is omitted from the vault). `EnergyPolicy.effectiveSetting`: automatic is cold on phones and on laptops on battery, balanced on mains/desktops; a fixed-mode policy (tests) never goes cold by itself; battery saver still wins. `GlobalConnectivityPreferences` gets `coldWakeMinutes` (0/5/15/30/60, default 15) and `coldTransportModes` (cold/alwaysOn/off per transport name). New `lib/src/cold_mode.dart` (`ColdMode`, `ColdHandle`, pure and unit tested) and controller wiring: handles for LAN (local relay node, beacon, LAN-direct channel), Iroh (native registry adapters) and each carrier except matrix/telegram/discord (chat networks stay as they are). The Conest relay long-poll/subscription is not a handle, so the one light push stays. Cold: no poll timer (`_currentPollInterval` null), no automatic heartbeats; a timer, pull-to-refresh/refresh button (`refreshNow`) or a send (`_wakeColdRoutesFor` in `_deliverToContact`) wakes the routes; timer/refresh hold 30 s, sends 60 s. Contacts learn through `route_update` field `cold` (minutes), sent when the state flips; a sender finds a cold contact asleep once, then leaves direct routes (Iroh, LAN, BLE, Tor...) out until its interval passes and uses storing routes. UI: Power use dropdown has Cold and Automatic; `ColdModeSettings` (interval and per-route list) under it; `ColdModeBanner` "Cold mode · checked N min ago" with refresh at the top of the contacts list and in chats and groups; `ColdRefresh` pull-to-refresh on the contacts list; strings in six languages. Incoming calls: call invites are ordinary envelopes, so they reach a cold device through the kept relay subscription; with no Conest relay they arrive only at the next check, and the setting's note says so. Tests: test/cold_mode_test.dart (stopped when idle, exempt chat networks, timer wake/fetch/stop, manual only, send linger, always on/off, leaving cold), test/energy_budget_test.dart (platform/power defaults, explicit choice wins, persistence), and 'Cold mode' in messenger_controller_test.dart (idle stopped and relay not a handle, send wakes then goes cold, always-on override, refresh, cold contact: told by route update and not dialed again, banner/settings widget test). Sabotage checks: exempt, linger, timer, send wake, told-by-route-update, direct skip and banner each make a test fail. Open points: (1) existing installs become Automatic, as decided; (2) the ListView wrapped by `ColdRefresh` in `_Sidebar` has unformatted indentation (fmt_mine would reflow ~400 lines; left to avoid merge noise); (3) Android: the timer is Dart's one `Timer` in the foreground service, not a native alarm, so a deeply dozing phone may fire it late; no native change was made; (4) turning a carrier on while cold starts it cold until the next check unless set to Always on; (5) idle CPU/wakeups before/after must be measured on the phone; (6) a send wakes every route the contact has, which could be narrowed. Release note: New Cold mode saves battery: on phones and on laptops running on battery, routes are switched off until needed and wake every 15 minutes, when you pull to refresh, or to send. The first relay stays connected so messages through it still arrive at once. Change it under Settings, Connectivity, Power use.

- Review fixes: commit cda1801 (H1-H3, M1-M8 and LOWs; see the commit message). Tests: Cold mode group (background keeps relay connection with message and call invite; retries with manual-only; no wake for receipts while relay warm; Automatic follows power), cold_mode_test (in-use, handle replacement during a stay, retry wake), Read marks (overtaking read receipt, 1:1 and group), Several routes (stale store refreshed alone). Sabotaged: in-use, handle swap, retry, quiet kinds, power callback, background stop, read watermark, store refresh. Left open: delivered-time clock offset, per-timer stack trace cost in lab runs, separate sleep timers; mesh "heard" is counted at the MAC-verified frame, not after envelope decryption (not moved); scroll position when cold toggles not changed; the call/transfer hold is a polled re-check every 10 s; Iroh poll hold is a static flag set from notifyListeners.

- Round 3 (commit d5b6717, pushed): N1 transfer hold only for transfers that moved bytes in the last 60 s and only on Iroh/LAN, deferral capped at 10 min (`ColdMode.maxDeferral`), cold check first in `_currentPollInterval`, group-file discovery timer skips while cold and the cold fetch restarts waiting downloads; N2 retry round reset only in `sendMessage`/`sendGroupMessage`, grows in `_coldRetryWake`, which runs only the retry pass (no full refresh, nothing held); N3 read watermark keeps the read receipt's own time and only turns a delivery receipt made before it into read (a message that arrived after the read stays delivered; item 1 test back to `delivered`); N4 inbound invite wake not awaited, outbound wake after the checks; LOWs: Iroh fast-poll hold is per bridge (`IrohPollHold`, set on call start/end), "relay warm" needs a live subscription or a fetch in the last 2 min on a relay the contact shares, stale acks/membership entries no longer keep a wake going (and none with manual-only), `_canUseIrohForContact(asleepOk:)` only true for call signals. Tests: cold_mode_test (deferral cap, retry wake holds nothing), messenger_controller_test (transfer window, call that cannot be made, retry round, read marks), all sabotage-checked. NOT DONE: the full suite for this round and fmt_mine on messenger_controller.dart: /tmp is full (31.7k leaked /tmp/conest_test_attachments_* directories from an Oct 31 run; deleting them was denied), so the test compiler fails with "No space left on device"; targeted runs of every touched test group passed before that. fmt_mine mangles messenger_controller.dart around `_handleAck` (drops lines), so I formatted by hand; do not run it on that file. Pitfalls checked (1-19): 1 ok (wakes unawaited on the inbound path, acks untouched); 2/16 untouched (G8); 3 Iroh poll is still a self-rescheduling timer (no native event exists; 40/250 ms adaptive, cancelled on close/dispose) and the cold in-use recheck is capped; 4/5/9/10/11/14/15/17/18/19 not touched or ok (cold field optional on the wire, old peers never announce it, so nothing is skipped for them); 6 new state cleared on dispose and resetIdentity; 7 hold expires (60 s moving, 10 min cap, Iroh/LAN only); 8 ok; 12 bounded, but `ActivityCounters.enabled` and its singleton are process-global by necessity (a zone specification and IOOverrides are process-wide; debug runs only); 13 only prefs in the vault, small. Lab check needed: cold mode on the phone (relay push in the background, calls and file transfers across the linger, timer wake, battery/idle CPU), the Iroh adaptive poll, and delivery with a storing route first.

## Measurements

Lab phone 1 (Xiaomi 2407FPN8EG, Android), debug build 285 (6d23989: M25 and M27 merged), the gate's state (contacts and a group with Linux and Windows; LAN, Iroh, Conest relay, Nostr, Matrix, email, Reticulum, Bluetooth mesh configured). Process CPU from /proc; 100 ticks/s.

| Situation | Process CPU | Main thread (Dart UI isolate) | Notes |
|---|---|---|---|
| Busy, all transports (gate all-normal-burst, 8 min) | 2217 s/h (0.62 core) | n/a | memory up to 702 MB |
| Busy, all transports, reverse order (5 min) | 2740 s/h (0.76 core) | n/a | memory up to 755 MB |
| Busy, Iroh only (4 min) | 1992 s/h | n/a | many transports are not the only cost |
| Calls run (8 min) | 1736 s/h | n/a | |
| **Idle, app in front, nothing sent (10 min)** | **666 s/h (0.18 core)** | about 115 s of 125 s | only 1 frame drawn: not rendering |
| **Idle, app in the background (5 min)** | **415 s/h (0.12 core)** | 24 s of 34 s | foreground service (procState 4) |

- Linux in the same busy runs: 420–800 s/h; Windows: 825–1700 s/h.
- The Rust threads (tokio workers) were nearly idle while the app was idle.

**Reading:** the main Dart isolate keeps working when nothing happens, in front and in the background, without drawing frames. Look for timers and polls on the main isolate (transfer polls, relay polls, per-carrier loops, heartbeats, route updates, LAN beacons, connection-map or network-history work, debug logging), and for repeated JSON or crypto work on a schedule.

**Target after the fixes:** idle in the background well under 60 s/h with cold mode, and under 150 s/h in Balanced. Busy runs clearly lower.

**Next measurement:** with item 6's counters wired in, so the report shows which timer or loop it is.
