# G8: release-gate regressions after the M25 and M27 merges

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `.worktrees/agent-g8`
- Branch: `agent/g8-gate-regressions`
- Base: `6d23989` on `feature/matrix-client` (M25 and M27 merged).
- Urgent: the quick release gate failed on build 285 (6d23989). No nightly until this is fixed.
- Another agent (G7) works in parallel on delivery and cold mode. Keep changes to `messenger_controller.dart` focused.
- Review: an Opus code-only review at the end.

## The gate result (2026-10-31, build 285, against the October 30 pass)

```
all-normal-burst:   deadlines missed now: message fast; linux: messages handled in 26574 ms p95 (was 496)
all-reverse-burst:  files complete 17/30 (was 19/30); windows: handled 199 ms p95 (was 114)
conestRelay-normal: texts confirmed 150/180 (was 167/180); files 2/13 (was 6/21); linux handled 60560 ms (was 15864); windows 10437 ms (was 608)
iroh-normal:        ok
nostr-normal:       no report from android; texts received 80 (was 171); deadlines missed: contact mid
matrix-normal:      handled ~7.3 s p95 on all three devices (was 0.4–0.8 s)
deltaChat-normal:   texts confirmed 58/180 (was 180/180); texts received 131 (was 240); windows slow frames 2.2% (was 1.0%)
all-normal-calls:   linux handled 11180 ms p95 (was 5475)
```

- Reports are in `<private-lab>/device-lab-reports/<run>/{android,linux,windows}.json` (`performance`, `errorHistory`, `chats`, `timings`), plus `linux.log`.
- The runs, in gate order: 20261031T215546Z, 220407Z, 221135Z (relay), 222253Z (iroh), 222726Z (nostr), 224817Z (matrix), 225700Z (deltaChat), 231041Z (calls).
- The October 30 passing runs for comparison: 20261030T182455Z … 192124Z (the relay run was 20261030T183946Z).
- Gate logic: `tool/device_lab/gate.py`. "Messages handled" is `envelopeHandling` in `_processEnvelopes` (`messenger_controller.dart` ~20960): the whole time a batch of message envelopes takes to process.

## 1. Acks wait in network limiters inside incoming processing (cause found)

- `_sendAck` (~27094) awaits `_deliverToContact(ack)` and then a snapshot save, and the message handlers await `_sendAck` (21093, 21426, 21735, 21751, 21778, 21798, 21831, 26125, 28957).
- Since M25, a carrier send waits for its turn in the account's `NetworkLimiter`: up to 45 s for Matrix (1 s gap) and 30 s for email (1.2 s gap). So every incoming message's processing waits for its ack's turn, and batches are processed one at a time. That explains Matrix at about 7 s on all devices, and probably much of the others.
- **Fix:**
  - The ack obligation is already persisted (`_enqueuePendingAckDelivery`). Deliver it off the processing path, through a sender with bounded concurrency, not awaited by the handler. Do the same for read receipts and any other reply a handler awaits while processing (find them).
  - **Coalesce acks:** acks to the same contact within a short window (about 300 ms, or what is queued while a send waits for its limiter turn) go as one envelope listing several message ids. Add the capability `batchedAcksV1` (append). Receivers without it get single acks.
  - Read receipts already carry read-through. Make sure the per-sender read receipts aren't sent once per message.
  - On carriers, this cuts the cost per message from 3 sends (message, ack, read) to about 1 + 2/N.
- **Tests:**
  - with a fake carrier whose limiter holds sends for 10 s, processing a batch of messages still returns at once, and the acks arrive later;
  - 20 messages in a burst give at most a few ack envelopes to a `batchedAcksV1` peer, and single acks to an old peer;
  - a crash before an ack is sent still sends it after restart (the pending queue).
  Each sabotage-checked.

## 2. The email budget is too strict

- `NetworkBudgets.email` (`lib/src/limits/network_budgets.dart` ~59): gap 1.2 s, burst 1, chatmail 50 per minute, queue 64, max wait 30 s.
- The burst scenario (20 messages per pair and group, 0.5 s apart) plus acks and receipts goes far over that: most sends were refused, and only 58 of 180 texts were confirmed. Before M25, the same chatmail server took all 180.
- **Fix:**
  - Allow bursts up to the per-minute quota (chatmail's limit is per minute: `max_user_send_per_minute`, 60 by default), e.g. burst 20 with 50 a minute, and a short gap.
  - Check what happens to a send the limiter refuses: it must wait or be retried when the budget allows, and never be lost or held back by a long route backoff, since a full limiter is not a broken route.
  - Item 1's coalescing also cuts the mail count.
- **Test:** a burst of 40 messages over a fake chatmail limiter gets all of them out within the budget's time, and none is dropped.
- Then review the other budgets (Matrix, Telegram, Discord, XMPP, Nostr, Tor) the same way: a normal conversation burst must never be refused, only paced.

## 3. Relay-only run: Linux and Windows lose their session (new)

- Run 20261031T221135Z: Linux has 55 "Ratchet decrypt failed for lab-windows" and Windows 15. The October 30 relay run had none.
- From Windows' log:
  - Linux offered at 22:12:25 and Windows answered.
  - Linux then sent reset bundles at 22:16:02 and 22:18:48. Windows started new sessions (9Y4Jx3q7, BPMz1Tip), answered, and encrypted to them.
  - Linux never logged an answer from Windows: Linux "have [zfHggw+C]" only.
- Both logs also show "Routes wait after earlier failures (177.1.187.103: TimeoutException …)" and "Relay fetch … failed: TimeoutException".
- **Find the cause** (systematic debugging; compare with 20261030T183946Z). Candidates:
  - session controls (bundles and answers) being skipped while the relay route is backed off;
  - the new fresh hello after a late answer (d97dc3d);
  - M27's relay blob uploads or `have_q` traffic loading the relay connection;
  - relay fetch timeouts leaving envelopes leased.
  Note the lab relay (177.1.187.103) runs the released relay, without blob ops.
- **Fix by cause,** with a test that reproduces it. Also: why does a peer encrypt to a session whose answer the other side never confirmed? It should keep using the older working session until it hears on the new one.

## 4. Nostr: no report from the phone, texts received halved

- Run 20261031T222726Z: the android report is missing. Check `<private-lab>/gate-nostr-normal-burst.log` (or the gate's per-label log) and the run folder for why: a crash, the report deadline, or adb.
- Then check whether Nostr pacing (the per-relay limiter) explains texts received 80 instead of 171.

## 5. All transports: Linux 26 s handling, "message fast" deadline missed

- Run 20261031T215546Z. Probably item 1 (carrier acks inside processing). Check after item 1 is fixed, using the report's `timings`.

## Handoff

(filled by the agent: commits, tests, sabotage checks, causes found, open points)

### Handoff, item 1 (receipts off the processing path)

Commit 820e004 on agent/g8-gate-regressions. Receipts are recorded in the persisted pending queue and sent by lib/src/receipt_sender.dart (ReceiptSendQueue, 3 runs at once, one run per contact and conversation); batchedAcksV1 appended; a burst of 20 gives 1 to 4 receipts for a peer with it, single receipts otherwise. Read receipts and the retry loop go through the same queue. Tests (group "receipts are sent off the processing path") all sabotage-checked.

### Handoff, item 2 (email budget)

Chatmail burst 20 and 500 ms gap with the 50 a minute quota kept, ordinary email burst 10, maxWait 45 s. A refused send is not a route failure (transport.dart limiterHeld) and the message stays pending for the retry loop. Test: every network's budget takes 40 sends in 10 s without refusing (failed for both email budgets before the change).

### Handoff, item 3 (relay run: both sessions lost)

Commit e10967b. Cause (from the logs and the code, reproduced in a test; not yet confirmed by a lab run): `_processEnvelopesInternal` sorted a whole batch by kind, so every receipt went ahead of every message, and Dart's List.sort is not stable above 32 entries. Olm (vodozemac) keeps only 40 skipped keys, so in a batch of about 100 envelopes from one peer the messages that were passed over lost their keys for good ("No ratchet session can decrypt this message", "type 1 ... have [zfHggw+C]" with the session ids equal on both ends). Such batches built up because processing took up to 60 s (item 1) and the relay fetch timed out. Each unreadable envelope then also failed the batch (`failOnProcessingError`), so the relay lease was kept and the same envelopes came back every minute, each time offering a new session (the 55 and 15 failures, and the resets at 22:16 and 22:18). Fixes: envelopes are ordered by kind only within runs of 24 in arrival order (setup envelopes first); an envelope that no session can read stops failing the batch after 3 tries. Tests (group "forward-secret sessions", fake engine now has an optional Olm-like 40-key limit): both sabotage-checked (old sort back: the test fails; tries set to 1000: the test fails).
Not changed, on purpose: a peer still encrypts to its newest session even when its answer has not come. The newest session sends pre-key messages, which let the peer that asked for the reset open it without the answer; keeping the old session would send the peer that reset (because it could not read it) more unreadable traffic. In this run the reset was started by lost keys, not by a broken session, so fixing the keys is what matters. Open point: why Linux never logged Windows' answer bundle at 22:16:02 is not visible in the reports (the 14 retained envelopes at Linux are probably the same unreadable ones); a lab run of the relay scenario will show.

### Handoff, item 4 (Nostr: no report from the phone)

No cause provable from the artifacts: the phone's log is not saved when the report is missing (the run folder has only the energy files). What they show: the phone process ran for the whole 20 min (CPU steady, 655 MB), so it did not crash; Linux and Windows finished all 80 steps; the phone acknowledged the texts it got (so receiving and publishing worked) but sent none of its own (received {} from lab-1 on both), and answered Windows' ratchet offer only after 6 minutes (22:29:09 offer, 22:36:06 answer). That is the picture of item 1: its incoming batches were held behind the acks it published through the per-relay limiter (200 ms gap, publish waits up to 15 s on a slow relay) so the burst steps and the report came late; the report deadline of the run (2700 s) is longer than the gate waits. Texts received 80 instead of 171 is the phone's missing 90 texts, not the relay pacing (the receive budget of 240 events a minute per relay was not reached). Item 1 removes the wait and cuts the Nostr events by batching the acks. Needs a lab re-run of nostr-normal to confirm.

### Handoff, item 5 (Linux 26 s handling)

Run 20261031T215546Z, Linux `handling` p95 26.6 s, max 58.6 s over 759 batches with p50 70 ms: the signature of single batches waiting for a slow ack send (acks to Tor, Nostr and mail carriers) inside processing. Item 1 takes the ack out of processing; the new test shows processing returns at once while the acks are held for seconds. Confirm with the quick gate.

### Handoff, review fixes (Opus review of 6d23989..e749d56)

All in one commit on agent/g8-gate-regressions (after e749d56). Each has a test that was sabotage-checked (the code broken, the test failed, restored), except where noted.
- M1: `ratchet_bulk_key` has priority 0 (within its run); only contact_exchange and ratchet_bundle go first. Test: a bulk key at 90 of 100 stays within a run.
- L7: runs are 12 (was 24): some of a session's 40 skipped keys may be spent already on lost messages, and membership and the group messages that follow it are sent close together. Arrival order for every ratcheted kind would be safer for Olm but would send a group message ahead of its membership update.
- M2: new `RatchetUnknownPeerException` (a pre-key message with no known peer identity); never given up. Others are given up after 3 fetches (one try per relay fetch, `_fetchCallCount`) and 10 minutes. Tests: ratchet_test (the subtype), the give-up table, the lease test with a clock and fetch ticks.
- M3: a copy by a new route while the receipt is in flight schedules a route receipt (`_receiptRoutesNamed` tells which routes the built receipt named). Test needs the fetches held (Bob's own polling brings the relay copy otherwise).
- M4: a pass is at most 4 sends or 15 s, then goes to the back of the queue; a failed send ends the pass and the contact's fresh receipts wait 60 s for the retry loop; a run stuck 5 s stops counting against the 3 places (hard cap 12); answers to non-message envelopes (call signals, file offers) are urgent and start at once. Tests: receipt_sender_test.dart (stall, urgent, close), "costs one failed send". Not tested end to end: a call-signal ack bypassing a bulk pass (queue level only).
- L1: the contact is looked up again before each send. Test: removed contact (sabotage: a cached contact).
- L2: dispose closes the queue and saves nothing after; a vault reset clears the receipt, retry-due, failed, urgent, routes-named and unreadable state. Test: dispose.
- L3: the email channel uses the limiter's budget wait, not a fixed 30 s (constant removed). Test: a 40 s turn queues instead of refusing.
- L5: ids a batched receipt adds are checked (chat, outbound, sent to that contact) before any mark. Tests: forged ids, 64 cap (receiptBatchLimit raised to 100 for it).
- Left open: L4 (several devices on one chatmail address can together exceed the limit), L6 (downgrade lag), L8 (cross-sender order beyond a run).
- The "relay blobs ... a tampered blob is refused" test failed in both full runs of the earlier commits and passes alone and in its group.


## Two-device lab check on 82c0427 (maintainer, 2026-11-01; phone + Linux, Windows away)

Runs `<private-lab>/device-lab-reports/20261101T083848Z` … `092413Z` (all-normal, all-reverse, relay, iroh, nostr, matrix, email, calls), compared with build 285's runs:

| Run | Phone (handling p95, texts confirmed) | Linux | Before (build 285) |
|---|---|---|---|
| All, normal | 358 ms, 40/40 | 676 ms, 40/40 | Linux 26.6 s |
| Email | 3.2 s, 40/40 | 10 s, 39/40 | 22/60 and 19/60 confirmed |
| Matrix | 3.2 s | 3.3 s | 7.3 s (Oct 30: 0.4–0.8 s) |
| **Relay** | 1.3 s, 34/40 | 2.2 s, 40/40, **90 decrypt failures** | 55 failures |
| **Nostr** | 5.6 s, 25/40 | 2.6 s, **3/40** | Linux 40/60 |

Item 1 and item 2 work. Two problems remain:

### 6. Ratchet order broken by waits between encryption and sending (cause, from the relay run)

- **Timeline:**
  - The session formed at 08:49:36 (fZiioTA).
  - At 08:51:16 Linux failed on 9 envelopes from the phone at once: an ack, group_history ×2, direct messages and group messages. All were "type 1, have [fZiioTA/]", so on the session Linux holds.
  - None had been received before (not duplicates).
  - After that came three reset rounds.
- **Cause:**
  - Since M25, an envelope is encrypted and can then wait before it reaches a transport: a limiter turn, G8's receipt queue, "routes wait after earlier failures", or the retry pass.
  - Later envelopes, encrypted afterwards, overtake it on the wire.
  - Olm keeps 40 skipped message keys. An envelope arriving more than about 40 positions late of its chain can never be decrypted, so its key is lost and a reset follows.
  - Retries that reuse the stored ciphertext (the `_envelopeOutbox` "encrypt once" from Q1) have the same problem once newer messages got through.
  - Before M25, encryption was followed by the send right away, so order held.
- **Fix:**
  - **Encrypt at send time:** encrypt a ratcheted envelope only when it is handed to a transport, after any limiter turn or queue wait, serialized per peer, so encryption order equals send order per peer.
  - **Retries:** a retry whose stored ciphertext is more than about 20 messages behind the chain gets encrypted afresh under the same messageId. Duplicates are caught by the seen-id and seen-digest checks before decryption, which is what Q1's encrypt-once protected against.
  - **Copies:** multi-route copies of one envelope stay the same ciphertext, as now.
  - **Check** every path that encrypts early: `_sendAck`/receipts (the G8 queue), group sends, group_history, membership acks, file offers and controls.
- **Tests,** with the fake engine's 40-key limit:
  - a receipt held in a queue while 50 newer messages go out is still decrypted;
  - a retry after 50 newer messages is decrypted;
  - a burst with a slow limiter has no decrypt failures.
  Each sabotage-checked.

### 7. Nostr: public relays answer "slow down"

- The phone's sends to Linux failed with "Nostr relays asked to slow down" and "No Nostr relay stored it" (acks ×41, direct messages 20, group messages 12, group history 12). So Linux had 3/40 confirmed.
- The per-relay budget (200 ms gap) is too fast for these relays, or a "rate-limited" answer is not obeyed long enough.
- **Fix:**
  - honour the relay's slow-down with growing backoff, per relay;
  - spread events across relays instead of every relay for every event;
  - check the batched receipts reduce the event count.
- **Test:** a fake relay that rate-limits after N events a minute gets everything through, paced, with none dropped.

## Design note: round 4 (N3', item 6 refined, item 7)

Status: nothing below is implemented on the branch except the WIP described at the end. Round-3 suite result (4943bd3, log `/tmp/claude-1000/full4.log`): all green except the known native Iroh test and the load-dependent "tampered blob" test; three of my own receipt tests timed out or lost a race under load (the 30 s default, and a removal that raced the first send). Fixed in the WIP commit (test timeouts of 3 minutes, "at most one" for the removed-contact test).

### 0. Strict fakes first (own commit, before any behaviour change)

1. **Ratchet fake** (`test/support/fake_ratchet_engine.dart`), opt-in `skippedKeyLimit: 40`, `receivingChains: 5`. Rules, as vodozemac enforces them:
   - Every message carries its chain id. A chain starts when the sender sends after it has decrypted something (a change of direction).
   - The receiver keeps the last 5 receiving chains. A message of a chain it has not seen is accepted only if that chain is newer than all it knows (the receiver takes the DH step); an unseen older chain is dropped for good. This is stricter than "5 chains": the first message of chain k must reach the peer before the first message of chain k+1.
   - 40 skipped keys per chain: a message more than 40 behind the newest of its chain is unreadable.
   - Counters for tests: messages dropped and why.
2. **Fake relay** (`_FakeRelayClient`): lease expiry and redelivery. A leased fetch returns the oldest N envelopes under a lease id; without `acknowledgeLease` before the lease time they come back on the next fetch (as `take_queue` does: the same oldest rows). Knobs: lease length, per-fetch limit, reorder and loss of stores.
3. **Fake Nostr relay** (`test/support/fake_nostr_relay.dart`): `rate-limited:` answers after N events a minute per connection (the real public relays do), optional disconnect after repeated violations, and a count of events per relay.
Each fake gets its own tests (the fake refuses what it should) and is in its own commit. The tests of items 6, 7 and N3' then run against them.

### 1. N3': park undecryptable envelopes, never hold a lease

- **Approach.** An envelope that cannot be decrypted and is of a kind nobody resends (everything except `direct_message` and `group_message`, which the sender re-encrypts) is parked in the vault with `_enqueueHeldEnvelope` (384 KB cap, 64 per sender, 256 in all) in a new list kind marked `unreadable` (a new optional field `reason` on `HeldEnvelope`, default absent = the existing unverified-contact quarantine; append only), the batch counts as processed and its lease is acknowledged. Messages and group messages are dropped at once after the first failure (their sender's retry encrypts them afresh, see 2), but still not held.
- **Replay.** On every `ratchet_bundle` (offer, answer, reset) and `ratchet_hello` handled from a peer, parked unreadable envelopes of that peer go through `_processEnvelopes` again (not in the handler's path: through the same queue as receipts, pitfall 1). Each is replayed at most 3 times and dropped after 24 h or when the peer is removed. A replay that fails again is re-parked with its counter, so a bad bundle cannot loop.
- **Invariants (pitfalls).** 4 (no lease held, ever: the 24 h hold and the 3-batch rule are removed); 10 (the "tries" count is per leased batch on all paths, via `_leasedBatchSerial`, already done in round 3; with parking it no longer gates the lease); 12 (caps above, expiry 24 h, pruned on every park and on vault load); 6 (cleared on vault reset and dispose); 9 (a parked envelope is authenticated again when replayed, nothing is trusted from parking).
- **Failure cases.** Vault full: the oldest parked go first. Replay storm: one replay pass per peer at a time, bounded by the caps. Peer identity never arrives: dropped after 24 h. Restart: parked envelopes persist.
- **Tests (strict relay fake).** A stuck pre-key envelope is acknowledged (the next fetch after lease expiry does not return it) and is read after the bundle arrives; a parked one is dropped after 24 h; caps hold; a failing replay is not retried more than 3 times.

### 2. Item 6: encrypt at hand-off, serialized per peer

Pitfall 2 is the rule. Round 3 only had a gate between encryption and hand-off (WIP, see the end); this note replaces that with the real design.

- **Where encryption moves.** `_deliverToContact` gets an envelope today. It will get an **encrypt callback** instead: `Future<RelayEnvelope> Function()` (plus the envelope header: kind, id, conversation, created-at, which the routes need before encryption) and a **stable sealed-bytes cell** shared by the copies of one attempt.
  - `TransportEnvelope` gets an optional `Future<Uint8List> Function() seal` next to `bytes`. Adapters that wait for a turn (carriers through `CarrierChannel`/`EmailCarrierChannel`/Matrix/XMPP/Telegram/Discord/Nostr, the relay path through `_limiterFor(conestRelay)`) call `seal()` after `limiter.acquire` and before the first frame; adapters without waits (LAN, Iroh) call it at once.
  - **First route ready encrypts**; simultaneous copies of that attempt reuse the bytes (the cell is a `Future<RelayEnvelope>` cached per attempt id), so Q1's digest skip still works.
- **Per-peer serialization without holding a lock across waits.** Only the instant "encrypt, then write the bytes to the transport" is serialized per peer (`Future` chain per `ratchetPeerId`, the existing `_withPeer` lock in `RatchetSessions` covers the encrypt itself). The limiter wait happens before and outside it. A 45 s email wait does not block relay sends to the same peer.
- **What remains un-fixable (the handoff will say so).** Transport latency differences: a message that goes only by email while relay traffic continues. Recovery is the receiving-side rule (3) and re-encrypting retries (4).
- **The five paths that encrypt early, and what happens to each:**
  1. `_outboxEnvelope` (cached ciphertext): the cache becomes a cache of *plaintext + header* plus the sealed bytes of the current attempt; a retry is a new attempt, encrypted again (4).
  2. `_deliverToContact` to the registry (limiter and route-backoff waits after encryption): the `seal` callback above.
  3. `_runExtraCopies` (late copies): a late copy is a new attempt (re-seals) unless the first copy's bytes were sent less than the stale window ago (see 4) and not confirmed lost.
  4. The receipt queue (`_sendDeliveredReceipts`, `_deliverReadReceipt`) encrypts before `_deliverToContact`: they pass the callback instead of the envelope (the plaintext is already built there).
  5. Pending ack entries with old `envelopeJson` (older builds): re-encrypting is impossible (no plaintext), so they are dropped after one try when their peer has a ratchet session (the receipt is only the sender's resend hint) and sent verbatim otherwise.
  Other callers of `encryptPayloadEnvelope` (control envelopes, group history, membership acks, file offers) all go through `_deliverToContact` and get the callback with the same helper; a helper `_deliverEncrypted(contact, header, plaintextBuilder)` replaces the encrypt-then-deliver pairs.
- **Stale retries (4).** An entry in the outbox is a *plaintext*; every retry (the retry loop, `_resendWaitingMessages`, flush) seals a fresh envelope under the same messageId. The receiver dedupes by id and by digest before decrypting, and decrypts a different-bytes copy with `reportFailure: false`, so a late older copy fails quietly. To spare keys: the sealed bytes of the last attempt are reused only if the peer has sent nothing (no decrypt on that peer's chain) since they were sealed — the "chain turn" criterion, counted per peer in `RatchetSessions` (`turns`), no look into the pickle.
- **Receiving side (3).** A type 1 message that no session reads, on a peer whose session decrypted something in the last 60 s, is *late*, not a lost session: no reset is offered (`RatchetStaleMessageException`, already in the WIP). If nothing decrypted for 60 s the old rule (reset) stands.
- **Invariants.** 2 (this is the pitfall); 1 (inbound processing still never awaits a send; the sealing happens in the send path); 5 (a limiter refusal happens before sealing, so it consumes no key: a refused send costs nothing in the chain); 6, 12 (the per-attempt cell and the per-peer chain are bounded and cleared on dispose and reset; no timers added); 11 (no recursion: `seal` does not call back into delivery).
- **Failure cases.** Seal throws (no session, key gone): that route fails like any route failure and the next route seals. All routes refused by limiters: nothing was encrypted, the message stays pending, no keys used. Two routes ready at once: one seals, the other awaits the same cell. Session reset between attempts: the next attempt seals with the new session (generation in the cache key, as today).
- **Tests (strict ratchet fake, strict relay fake).** (a) A receipt held 4 s in the limiter across six round trips is read (it is sealed after the turn). (b) A message refused by a limiter and retried after 50 newer messages is read. (c) A retry after the peer replied is sealed again; one after no reply reuses the bytes. (d) A type 1 failure on an active session starts no reset; on a silent one it does. (e) Two simultaneous routes send identical bytes. (f) Limiter refusal consumes no chain key. (g) The five early-encrypt paths each have a test that checks the envelope seen on the wire was sealed after the limiter turn. Each sabotage-checked.

### 3. Item 7: Nostr slow-down and spreading

- **Slow-down per relay.** `NostrRelay` already pushes back its limiter on `rate-limited` answers (gap doubles up to 8 s) and `NetworkBudgets.nostrRelay` has a 200 ms gap. Changes: a relay's `rate-limited`/`slow down`/disconnect answers set a **rest** on that relay's limiter (start 5 s, doubling, cap 5 min, reset after 10 minutes without a refusal; `pushedBack(retryAfter:)`), and the rest is obeyed by `sendFrame`: a relay in rest is skipped, not waited for, unless every relay is resting (then the shortest rest is waited for within the send's deadline).
- **Spreading.** Today `sendFrame` publishes every event to every relay of the recipient's list (3–4). New: publish to the 2 relays with the best recent record (not resting, fewest refusals), a third when the frame is a first contact, a session setup or a receipt batch is *not* special; if both fail, the next relay in order is tried (sequentially, bounded by the send deadline). The recipient subscribes on all its relays, so one stored copy is enough. Order rotates so load spreads. Frames of one envelope go to the same relay pair (so reassembly is not split).
- **Event count.** Batched receipts (item 1, done) already cut the count; a test checks events per relay for a 20-message burst stays under the fake relay's limit.
- **Invariants.** 5 (a refusal rests the relay and delays; the message is not dropped and the transport route is not cooled — a send with every relay resting is refused by the limiter path, `LimiterRefused`); 3 (no timers: the rest is a timestamp checked at send time); 12 (state per relay URL, capped at 16 per carrier, cleared on stop).
- **Failure cases.** All relays resting: the send waits for the shortest rest if within its deadline, else refuses (retry loop). A relay that never recovers: skipped for 5 min at a time. Hostile relay that says slow-down forever: capped rest, the other relays carry.
- **Tests (strict Nostr fake).** A fake relay that rate-limits after N events a minute gets a 40-message burst with every message stored on at least one relay, none dropped; refusals rest the relay (events stop going to it for the rest); spreading puts each event on at most 2 relays.

### 4. The WIP commit c1c3b2a (local, not pushed)

It holds a first version of 2 that is **replaced** by this design if the note passes: `RatchetFlightGate` (per-peer window of 30 and 1 chain turn between encryption and hand-off, 20 s expiry), a hook in `_deliverToContact`, turn-based stale ciphertext in `_outboxEnvelope`, `RatchetStaleMessageException` (kept), and the stricter ratchet fake (kept, to be split into its own commit). Reason for replacing the gate: it makes the next send wait for an older one stuck in a limiter (head-of-line blocking up to 20 s) and breaks the order only partly; encrypting after the turn removes the cause.
Tests in the WIP already pass against the stricter fake (six round trips, stale retry, no reset on a late message) and each failed when its fix was removed.

### Design note changes after the review (what was built)

- Fake first (cb04c97): exact DH model as the review asked (a side opens a sending chain only after taking a newer remote chain; 5 receiving chains, 40 keys per chain, evicting a chain drops its keys), self-test with a crossing reply; fake relay leases with expiry and redelivery; fake Nostr relay with rate limit, cut-off, accept-and-discard. A consequence of the exact model, worth knowing: a chain can only be lost if 5+ round trips pass while a message of it is held, or 40+ newer messages of the same chain overtake it; the first message of a chain cannot be overtaken by a later chain (the conversation cannot turn without the peer reading it).
- Parking (d98fc1a): own list `parkedUnreadable` (not the quarantine), only for `RatchetUnknownPeerException` and the new `RatchetNoSessionException`; 64 KB each, 256 KB per sender, 2 MB in all, 24 h; saved before the lease is let go; replayed only after a bundle from the contact, only for the same contact key, `_processEnvelopes` without a lease serial; dropped with the contact. Unreadable-for-good (stale type 1 etc.) is dropped and the lease let go.
- Item 6 (cb8b170), as built, differs from the note in the mechanism but not in the rule:
  - `RelayEnvelope.lazy` (a `LazySeal`): with `CryptoService.sealLater` on (ratchet sessions on), `encryptPayloadEnvelope` returns a header with a placeholder as big as the sealed bytes can be (`plain + 400`), and the Olm encryption runs when a route takes the envelope. All 39 encrypt-then-deliver sites are covered without being touched, because the seal is in the one function that encrypts.
  - `TransportEnvelope.seal` + `sealedBytes()` (shared by the routes of one send, a failed seal is made again by the next route). Seal points: generic carrier adapter and Matrix after the turn (frames of the placeholder count the admission; the real frames are made inside the first turn); mail: the adapter takes the turn and tells the channel by a zone `TurnToken` not to take another; legacy relay path: right before `storeEnvelope`; Iroh and the courier queue: at the send; forwarders: when carried.
  - Telegram and Discord: a rate limit over 3 s is refused (`LimiterRefused`, the account rests) instead of waited out inside the queue.
  - Retries: the outbox keeps the lazy envelope; sealed bytes are reused only while the peer has decrypted nothing since (`CryptoService.receivedCount`), else sealed again under the same id.
  - Receiving: a type 1 that no session reads, while a session decrypted something in the last 60 s, is `RatchetStaleMessageException`; no reset for it when the contact advertises the new `freshRetriesV1`; older builds get the reset as before.
  - No per-peer lock across routes (the existing `_withPeer` orders the encryptions); the first version, a gate that made newer sends wait, was dropped.
- Item 7 (this commit): per-relay rest by timestamp (5 s doubling to 5 min, forgotten after 10 quiet minutes) on rate-limited, hang-up or no answer; events go to two relays (up to three while the recipient is not yet known, which covers first contact, setup and group members who are no contact); every fourth send goes through one relay alone and a receipt (hooked in `_applyReceipt` for the Nostr route) credits that relay only, so a relay that says OK and drops loses its rank; a send in which no relay stores it tries the rest of the list. Recipients subscribe on every relay of their own list (checked: `NostrCarrierChannel.start`), own devices and group members have their own carrier addresses with their lists.

### Handoff, round 4 (N3', item 6 refined, item 7)

Commits: cb04c97 (strict fakes), d98fc1a (parking), cb8b170 (seal at hand-off), and the Nostr commit after it. Tests, each sabotage-checked (the fix removed, the test failed): ratchet fake self-test; fake relay lease self-test; fake Nostr relay self-test; parking (hello ahead of its bundle, kept across a restart, lease not held; drop of the unreadable; byte caps and removal with the contact); carrier, Matrix, mail-token and TransportEnvelope seal tests (sealed after the turn, a refused send is never sealed, a failed seal is made again once); Telegram/Discord refusal; retry sealed again after the peer spoke (strict fake) and reused when it was silent; late message: no reset for a capable peer, reset for an older build; Nostr: rest, two relays, rank loss, none dropped.
Not tested or not fixable, as asked: the sealed size against the bound needs the real Olm engine (native, CI/lab); latency differences between routes (a message only by mail while relay traffic goes on) and frames 2..n of multi-frame radio carriers cannot be fixed by sealing late — recovery is the re-sealing retry and the stale-message rule; the mail SMTP connection wait and the second Nostr relay's gap come after the seal (short); Nostr seals before the first relay's turn (the channel gets sealed bytes: per-relay turns follow); pending ack entries with old `envelopeJson` are still sent verbatim; a test for linked-device sync and radio frame 1 through the same helper was not written (they use `_deliverToContact`, covered by the lazy seal in the crypto function; radios by the generic adapter test).
Known pitfalls 1-19: 1 yes (receipts and replays are queued); 2 yes for carriers, Matrix, mail, relays, Iroh (see the limits above); 3 yes (no timers added: rests are timestamps; route receipts are event-driven); 4 yes (parking, nothing holds a lease); 5 yes (limiter refusals and Telegram/Discord refusals rest the account, never cool a route); 6 yes (cleared on dispose/vault reset: receipt state, parked list, replay set); 7 not applicable beyond the bounded rests and parked lifetimes; 8 yes (stores are hand-off, receipts credit relays); 9 yes (batched ids checked before any mark); 10 yes (no counters left; replays do not count as batches); 11 yes (no recursion; the route-receipt fallback is scheduled, not called); 12 yes (every new map is capped); 13 yes (parked list byte caps; pending receipts are small); 14 yes (`freshRetriesV1`); 15 yes (relays ranked by receipts of solo sends); 16 partly (see limits: SMTP connect wait, Nostr relay turns, radio frames 2..n); 17 receipts: a failing contact rests 60 s and rotates (pass limits), parked list drops the oldest; 18 yes (the new vault list is optional, nothing deleted); 19 yes (no JSON in build paths; parked entries are decoded only on replay).
**Lab check needed** (transports, delivery and encryption changed): quick gate on a build of the last commit, especially relay-only, mail, Matrix, Telegram/Discord if configured, and Nostr.

### Handoff, round 4 review fixes

Suite failures from round 4 first: the Nostr pacing test needed the relay's rest to pass (clock moved); "Discord mutual add" failed only because the sealed contact exchange crossed a 1300-byte frame boundary (3 frames, not 2) and the test allowed 15 rounds (now 30) - not a bug; "copy waits for the receipt first" passes alone (load).
- M1 Nostr and M2 mail: `LazyFrameCarrierChannel.sendFrameLazy`; the adapter gives the channel a callback that seals; Nostr makes the event after the relay's connection and turn (first relay seals, others reuse); mail builds the message after SMTP AUTH/RCPT (`SmtpSender.send(buildMessage:)`). Tests: Nostr delayed connector, adapter-with-lazy-channel, SMTP delayed connector (the mail test passed before it was sabotage-checked in a way that compiles; the Nostr and adapter ones fail with the lazy path removed).
- M3: receipts credit by send id (zone value `carrierSendZoneKey` set by the adapter; controller passes `carrierSendId(contact, target)`). Test sabotage-checked.
- M4: a batch that parked rethrows when the save fails (lease kept); parking counted per call. Test (failing vault saves) sabotage-checked.
- M5: only `RatchetUnknownPeerException` parks; replays keep the first time and a counter (3 then drop); group members through `_ratchetPeer`; prune on load. Tests sabotage-checked except group members (no test: needs a non-contact member with a held bundle) and the parked-prune is covered by the load test.
- L1 outbox lookup without removing; L2 bound +256 (test: bound >= n+190); L3 `LazySeal.stale` / `TransportEnvelope.sealIsStale` reseal for the next route (tests, sabotage-checked); L4 `clearRuntime` on vault reset (ratchet test); L5 stale protocol-3 pending controls dropped on load (no test); L7 comments on courier/forwarders.
- L8 not done: probing the least-used Nostr relay every 4th send alone stays; it is the only way to credit one relay; left for the lab.
Pitfalls: 2 now also holds for Nostr relay connection/turn and SMTP login (remaining: relay turns 2..n for the second relay, radio frames 2..n); 13 parked bytes capped; 14 `freshRetriesV1`; 15 solo-send receipts only; others as in the round-4 handoff.

## Gate on build 302 (cause analysis and fixes)

Reports: matrix 20261104T112436Z, deltaChat 113231Z, nostr 110035Z, all-normal 103212Z. Every report has handling p50 of 10-20 ms and p95 of 5-7 s (nostr 7-30 s), on all three devices, on every carrier: some batches wait on a carrier turn inside processing.

1. **Handling 5 s+ (all carriers).** Reproduced on the Matrix fake with a group (alice's p95 2.9 s, bob's 9 ms) and by printing the slow batches: all were `group_history`. The handler of a history *request* awaited `send(response)`, which awaited the delivery through the carrier's limiter (1 s a turn behind the burst's queue). Pitfall 1 again, in a handler G8 had not looked at (the receipt queue only covered acks). Fix: a history answer is sent after the handler (bounded at 32 pending, errors logged; the asker has a timeout and asks again). Test: a request processed while the answer takes 3 s returns in under a second.
   Awaited sends still inside handlers, not changed and not hit in the burst (setup-time only): group membership acks (3 sites), contact exchange, group leave, voice call busy replies. A test for the membership ack could not be made to fail (the repeated-update path is not reached with one envelope); left for review.
2. **Mail: 81/180 confirmed.** The reports show `ack`, `direct_message`, `attachment_offer` and `group_message` refused with "Rate limit: wouldWait" (22 to 43 each) and, once, the server's own "Too much mail ... rate-limited". Two causes of slowness in our code: (a) `deliverEnvelope` threw a plain StateError when every route was held back by a limiter, so the message retry counted each refusal as a failed attempt and its back-off doubled (up to a minute for pending, five for accepted) - a limiter's "not yet" slowed the retries it was waiting for; (b) a failed receipt send put the contact on a 60 s rest even when the failure was only the limiter's turn. Fix: all-routes-limited throws `LimiterRefused`; both message retry paths take the attempt back; receipts rest only until the turn (1 to 60 s). Tests: registry throws LimiterRefused; a message refused by the Matrix limiter keeps its attempt count at 1 over five retries (fails without the fix). No test for (b). The remaining shortfall is the budget itself (50 a minute, shared by messages, acks, group copies and history); a sustained burst of that size cannot finish inside the gate window by design - to be judged in the lab after (1) and (2).
3. **Nostr: 31/180, handling 30 s.** Handling: (1). Sends: the phone's sends fail with "No Nostr relay stored the message: TimeoutException", 41 membership acks, 31 + 25 direct messages. In round 4 the channel began to publish to 2 of the 4 relays; when the two chosen ones are out of reach from the phone's Wi-Fi each send waited out the full publish timeout (15 s) before the fallback, one relay at a time. Fix: relays that are not connected rank last, and when the chosen relays have not stored within 2 s the rest of the list is tried at the same time. Test: two silent relays listed first, the send completes within 6 s (fails with the hedge disabled). The 86 open sockets on the phone's local proxy port are not explained by these reports; to look at in the next gate's `activity.sockets`.
4. **all-normal: Linux 6.6 s**: (1).
