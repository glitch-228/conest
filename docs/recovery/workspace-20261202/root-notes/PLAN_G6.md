# G6: fixes from the transport re-test (October 29–30)

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `.worktrees/agent-g6`
- Branch: `agent/g6-retest-fixes`
- Base: `617b826` on `feature/matrix-client`.
- Size: medium to large. Root-cause debugging first (systematic: evidence, hypothesis, a failing test, fix, sabotage check). Security-relevant parts (sessions, contact adding) get a reviewer pass at the end (model opus, code only: no builds or tests).
- Another agent works on own devices and account linking (`agent/g1b-devices`). Keep your hooks in `messenger_controller.dart` and `main.dart` small.
- **Evidence:** the lab reports are in `<private-lab>/device-lab-reports/<stamp>/{android,linux,windows}.json`, plus `linux.log`. Each has `steps`, `chats` (messages with routes, traces and `available` for files), `errorHistory` and `calls`. Read them only: never run the lab, install builds or touch the phones or the Windows PC. Summaries: `python3 .worktrees/matrix-client/tool/device_lab/summarize.py <folder>` (read-only).
- **Lab layout:**
  - `android` is the phone, on a censored Wi-Fi network;
  - `windows` is a PC on the same network;
  - `linux` is a PC behind a VPN.
- Pairing order "normal": the phone waits and approves, Linux takes its invite, Windows takes both and makes the group. "Reverse" turns that around.
- Compare with the October 21–22 runs (`20261021*`, `20261022*`) where useful.

## Items, most important first

### 1. LAN, normal order: the phone and Windows never set up a session

Run `20261029T162537Z` (LAN only, normal order):
- **The phone** (`android.json` errorHistory): 404 × "Ratchet: no session for a type 1 message from <windows>; have []", 403 × "Ratchet decrypt failed for lab-windows; offering a new session", and 174 + 158 direct and group messages dropped with "RatchetDecryptException: No ratchet session can decrypt this message".
- **Windows:** acks and file offers to the phone "found no route: Routes wait after earlier failures (…TimeoutException…)".
- **Results:** the phone confirmed 20 of 40 direct and 0 of 20 group messages; Windows 20 of 40.
- **Reverse order** (`20261029T163538Z`) is clean.

So Windows's encrypted messages reach the phone, but the phone has no session for them, and its many new-session offers are never answered. Most likely Windows's sends to the phone time out and its routes rest, so its answer bundles never arrive.
- **Find the cause:** where the session offer and answer go, why the phone has none ("have []") while Windows does, and whether route resting blocks the session answers.
- **Fix it:** session setup must not depend on a route that only works one way. Offers and answers use every route, including the relay, and are not held back by resting. Also bound the offer storm (403 offers).
- **Test:** a fake LAN where B→A sends time out while A→B works; the session comes up through another route, and the messages decrypt.

### 2. Nostr only: relays don't store the messages, and group membership never arrives

Runs `20261029T170137Z` (normal) and `20261029T173137Z` (reverse), Nostr only:
- **Windows:** dozens of "All transport routes failed: No Nostr relay stored the message: Timeout" (also `relay.p…` and `nostr.o…`), for acks, direct messages, group membership and group messages.
- **Linux:** "Lab step joined lab-all failed: not in lab-all", and "burst group file … Waiting for signed membership history".
- **Results:** 0 of 20 group messages confirmed, and direct messages 15–39 of 40.
- **On October 21** (`20261021T112723Z`) the same setup gave 40 of 40 and 20 of 20.

**Find the cause:**
- **The new censorship code:** check whether it sits in Nostr's WebSocket path (DoH, split greeting, `lib/src/circumvention/`).
- **The store path:** check whether Nostr's store timeout or relay choice changed since October 21 (`git log` on `lib/src/nostr*` and `lib/src/nostr/`).
- **Relay limits:** check whether the burst exceeds the public relays' rate limits, which needs pacing (see the rate-limiter design D3 in the maintainer's plan: obey a relay's limits).

Group membership must arrive even when relays are slow (retry with backoff, not give up).

### 3. File pieces requested in a loop when no route can carry files

Same Nostr runs:
- **Linux:** 498 × "chunk_req route failed → lab-windows … Connectivity is disabled for lab-windows" plus 496 × "chunk_req tx";
- **Windows:** 504 × "chunk_req route failed".

When no allowed route can carry file pieces (Nostr only), the receiver keeps asking, which wastes battery and data. Instead:
- stop asking;
- mark the file "can't arrive over the routes you have", visible in its bubble;
- resume when a route that carries files becomes available.

**Test:** with only a carrier route, no more than a few requests are sent, and a LAN or Iroh route appearing later resumes the file.

### 4. Email, reverse order: the phone does not pair

Run `20261029T181046Z` (email only, reverse): the phone has 0 contacts; Linux confirmed 0 of 40 (20 in); Windows has 1 contact. The normal order (`20261029T175921Z`) works (31–39 of 40). Find why pairing fails when the phone takes the invites (requests from the phone over chatmail?).

### 5. Contact remove and add back fails for the phone (contacts runs)

Runs from `20261030T08*` and `20261030T09*` (the `contacts` scenario: remove a contact, add it back from its invite, both orders; remove and re-add a group member):
- **The phone ends with fewer contacts:** 0 over LAN in normal order, 1 over Iroh.
- **Linux and Windows end with 2.**

Find which step fails (`steps`, and the `timings` tasks `remove`, `add-back`, `remove-member`, `add-member`) and why the phone does not get the contact back.

**Update (the whole contacts series, 2026-10-30, `<private-lab>/rt2.log`):**
- **The phone ends short in most transports:** LAN normal 0, Iroh 1 (both orders), Matrix normal 1 and reverse 0.
- **Email (deltaChat):** 0 contacts on every device in both orders, with 2 failed steps on the phone.
- **Matrix reverse:** Linux 0 too.
- **The Conest relay and Nostr** keep 2 everywhere, but confirm few messages.

So "remove, then add back from the invite" fails mostly on the phone and over carriers. Find the shared cause first (the add-back request, the remote removal on the phone, or the invite re-use), then the email-specific one.

### 6. The phone gives no report in Nostr-only runs

In both Nostr runs, "Timed out waiting for the Android report", as on October 21. Find out whether the phone's debug run hangs (its Nostr setup?) or ends without writing the report. The phone's `errorHistory` is not available, so reason from the code. Make the debug run always write a report by its deadline, with what it has.

### 7. Lower priority: check whether these are app bugs

- **Conest relay only:** group messages confirmed 14–20 of 20, 2 failed steps per device (`20261029T163900Z`, `20261029T164449Z`).
- **Reticulum, reverse:** Linux 5 failed steps; Windows group 12 of 20.
- **Bluetooth mesh, reverse:** the phone 15 of 20 direct, 11 of 20 group.

Fix any that is the app's fault, not the network's.

### 8. Flaky CI tests (fix the cause, don't loosen them blindly)

These fail debug runs now and then, and pass on a re-run:
- **"Iroh group history crosses partitions through a group-only carrier":** the Linux job, "Qualify native group transports". It failed in debug run 41057726857 on 7a438db.
- **"repeated group service replacements retain every pending hardware cleanup":** the "Verify encrypted group calls and shared audio ownership" step. It failed in run 41057864392 on agent/g1b-devices.

Read the logs (`gh run view <id> --log-failed`) and find the race. Fix it in the code if it is the app's, or make the test wait for the condition instead of a fixed time. Then run each test 20 times in a loop: every run must pass.

## Rules

- A failing test first for each fix, using the fakes in `test/support` (fake LAN, Iroh, relay and carrier networks, `_FakeCarrierNetwork`, the Nostr fakes).
- Every fix sabotage-checked.
- Performance: no new polling or busy loops; the loop in item 3 must go.

## Handoff

(Per item: cause, fix, tests, sabotage checks, CI run, review summary, release-note lines, device checks for the next lab run.)

## Progress log

- Item 1 (agent): evidence from run 20261029T162537Z. Phone offered a bundle to Windows; Windows started a session and sent its answer bundle and hello at 16:26:21-37, but every LAN send to the phone timed out (0.3 s) and both were dropped without any retry (answers were fire-and-forget; offers retry, answers do not). Windows then sent type-0 pre-key messages the phone could not open (no peer identity: "have []"). The phone's resets were limited to one per 10 minutes. Fix: session setup envelopes (bundle, hello) go through `_deliverRatchetControl`: every allowed route including resting ones (`ignoreRouteBackoff`), answers and hellos retried 5 times (5 s, 15 s, 45 s, 2 min, 5 min; one pending retry per peer and kind, max 64), reset waits now start at 30 s and double up to 10 min (was a flat 10 min), cleared when an answer arrives. The 403 "offering" lines are log lines; bundles themselves were already rate-limited. Test `a lost session answer and hello are sent again, not waited for`; sabotage (retry disabled) fails it, 3 of 3 runs.

- Item 2 (agent): Nostr only, runs 20261029T170137Z / T173137Z. Causes found in code: (a) the retry of a group membership update (the pending queue) left out the `historyProof` that the first copy carries, so a member who only ever got a retry (first copy timed out on public relays) never held the owner's signed membership history: "Waiting for signed membership history", "not in lab-all", group file/messages fail. The same cause shows in Reticulum reverse (20261030T075230Z, "Waiting for signed membership history"). Fixed: every retry copy carries the proof (test `a membership copy sent again carries the signed membership history`, sabotage = key renamed, fails). (b) No pacing at all on Nostr publishes: a burst (messages x3 relays, receipts) was sent to each public relay at once; the log shows `relay.primal.net` / `nostr.oxtr.dev: error: disconnected` and 15 s timeouts. Fixed: `NostrRelay` now sends events one by one (200 ms apart, bounded by the publish deadline: a turn that cannot come in time is refused at once as `rate-limited`, never an unbounded queue); the gap doubles (max 8 s) on a rate-limit reply, disconnect or timeout and eases after each accepted event (`test/nostr_relay_pacing_test.dart`, 3 tests; sabotage: gap removed -> 2 fail; slow-down removed -> 1 fails). The circumvention code (`anyActive`) only changes the connector when active; nothing in `git log` for lib/src/nostr since Oct 21 except the M38-B connector hook (22b82f7), so I did not find a store-path regression; relay choice/timeouts unchanged. Not verifiable here: whether the relays really limit at that rate; device check below.
- Item 3 (agent): the loop was `_sendAttachmentChunkRequest` failing at once with "Connectivity is disabled ... no allowed routes" (new `NoAllowedRouteException`, a StateError subclass) and `_topUpInboundWindow` re-asking every 5 s per window slot. Now the first such failure marks the inbound file `noFileRoute`: window cleared, retry timer stopped, no 5 s re-ask, the file's transfer state is `pending` with the message "This file cannot arrive over the routes you have. It continues when a route that carries files is available." (shown in the bubble's error line; plain English like the other transfer errors, no new ARB key). Asking resumes when a contact record changes, global connectivity/refusals change (`updateGlobalConnectivity`) or the network changes (`onConnectivityChanged` already re-kicks inbound windows; `_topUpInboundWindow` checks `_hasAllowedFileRoute`). Test `a file is not asked for while no allowed route carries it, and resumes when one appears` (sabotage: typed catch disabled -> fails). Limitation: a file route that appears only because a carrier/route becomes reachable (not a settings/contact/network change) is picked up by the next network change or contact update, not by a timer (no polling added).
- Item 4 (agent): evidence is incomplete, partly guessed. Phone log (android.json 20261029T181046Z): 52 x "contact_exchange ... All transport routes failed: SocketException: Socket has been closed" for 40 min, IMAP login fine. The same phone account (hswhka1wv@delta.disobey.net) hit "SMTP 450 Too much mail ... rate-limited until" a few minutes earlier in the normal run (20261029T175921Z), where the app sent faster than the server allows (about 1 mail/s per account) with no pacing at all. My conclusion: the server tarpits/cuts connections of an account it rate-limited; the app had no per-account send limiter (design rule 2). Fixed: `EmailCarrierChannel` sends one mail at a time per account with a gap (1.2 s; doubles to 30 s on a 4xx or socket error, eases after success; a queue longer than 30 s is refused at once; test `mails leave one account one by one, slower after a refusal`, sabotage fails). NOT proven to be the cause of the empty phone contact list: needs a re-run (device check). I did not find a code path that explains "Socket has been closed" by itself.
- Item 5 (agent): NOT fixed, cause not proven. Facts: in `20261030T090220Z` (LAN) and `20261030T092817Z` (Iroh) the phone's "add back lab-1" (Windows) times out while "add back lab-2" (Linux) works in 1.7 s. In both, Windows removed Linux and the phone removed Windows within 0.5-2 s of each other (the three devices run the remove/add steps in step), Windows logs nothing at all about the phone's new request (no "writing to us", no "Ignored late pairing traffic"), the phone logs no send error. Windows' own add back of Linux works. Runs where the phone did not remove anything are fine. Hypotheses (unverified): the phone's re-add request to a device that just removed it and is itself mid re-add is dropped before any log (ingress/duplicate-id/tombstone check), or goes to a LAN/Iroh route that the removal cleared (route health map entries of the removed contact are deleted; `_peerLanDirect` cache). Next step for whoever continues: add a debug log where a pairing request is dropped silently (`_processEnvelopes` ingress and `_handleContactExchange` tombstone paths) and rerun `contacts` on LAN with the phone removing Windows.
- Item 6 (agent): the debug run writes its report only when it ends; any step that never ends (a carrier that never comes up, a send awaiting a route) leaves no report. Now `--debug-deadline=SECONDS` (60 s to 6 h): at the deadline the report is written with what exists and `deadlineReached: true`; a run that finishes later replaces it. `tool/device_lab/lab.sh` passes `--debug-deadline=$DEADLINE` (default 2700 s) to the phone, Linux and Windows. Test `a lab run that is not finished by its deadline still writes a report` (sabotage fails). Why the phone hangs in the Nostr runs is still unknown (no phone errorHistory); the deadline at least gives a report next time.
- Item 7 (agent): (a) Conest relay only: the 2 failed steps per device are the 50 MB file steps ("Attachment exceeds the 30 MB cap for this contact"), a lab artefact not an app bug; the debug run now skips a file step whose size exceeds `effectiveMaxAttachmentSizeFor(contact)` (result "skipped: over the size the routes in use carry", ok). The group messages left at "relayed" instead of "delivered" come with receipts failing "Routes wait after earlier failures ... TimeoutException" and "Group catch-up waiting: TimeoutException": the lab relay answered slowly, and with the item 1 change session setup no longer depends on it; I did not find an app bug beyond that. (b) Reticulum reverse: "Waiting for signed membership history" = the item 2 membership fix. (c) Bluetooth mesh reverse: no evidence of an app fault; radio loss; the membership fix helps the group part. No separate test.

- Review (opus, code only) of items 1-4: no high findings. Fixed: M1 (a forged envelope could force a reset every 30 s because an answer cleared the counters): counters now decay only after a full quiet interval, an answer does not clear them. M2 (session setup stalled the inbound loop): the first try of a bundle/hello goes out as before (no extra routes), only the timer retries also use resting routes. M3 (file stayed stuck after a route appeared): resume also on per-contact routing change, route update from the peer, LAN route learned, transport registry started. L1/L2: a newer control cancels the pending retry (generation counter), retries re-resolve the peer with `_ratchetPeer` and stop for removed contacts, timers cancelled in `resetIdentity` and `dispose`. L4: Nostr pacing keeps a 3 s allowance for the relay's answer and slows down only on a real answer timeout, rate-limit reply or disconnect. L5: email spacing doubles only for rate-limit-like 4xx text or a cut connection, not for one recipient's full mailbox or an offline network. L6 (noted, not changed): a removed member still being retried now gets the signed membership record for later versions as the first copy would; retries sign on a schedule (uncertain competing branch for an admin whose proof failed to import).

- Item 5 update (agent, after the coordinator's series note): re-read the whole series (`<private-lab>/rt2.log`) and run 20261030T090220Z in detail. What the evidence shows: (1) the phone fails only on transports where the request goes straight to the peer (LAN, Iroh, Matrix), not on the Conest relay and Nostr (store and forward, pulled by the receiver). (2) In the failing LAN run Windows (passive side, already holding the phone as `remoteRemovedAt` after the phone's removal notice) logs nothing for the phone's new request: no pending request, no "Ignored late pairing traffic", no removal-notice repeat; Linux's add back to the same Windows works 1 s earlier. So the request did not reach `_handleContactExchange`, or died before any log. (3) The send side swallowed every failure of the request (`_sendReciprocalContactExchange` caught and dropped the error), so the phone's log cannot say if the send failed. I could not reproduce it: a fake-relay test with routes resting after repeated failures delivered the request anyway, so the "resting routes block the request" idea is unproven and I shipped no behaviour change for it. Shipped: the failure of a contact_exchange send is now written to the debug log ("contact_exchange to X not delivered: ..."), so the next contacts run on LAN with the phone shows whether the send fails (then the cause is on the phone's route choice after a removal: `_suspectRoutes`, route backoff `runtimeMap` and `_peerLanDirect` are keyed per route/device and survive a removal) or succeeds (then Windows' ingress drops it silently). Remaining candidates, in order: route backoff/suspect state surviving removal (clear `runtimeMap` entries of the removed contact's routes in `removeContact`, next to the `healthMap` cleanup that exists), then silent ingress drop on the receiver. NOT fixed.
- Item 4/5 email and Matrix (agent): hypothesis from the series, unproven: the phone (and Windows in the all-transports run) fail every chatmail server with "Socket has been closed" ("Email probe: ... failed", "Email sign-up attempt failed") while Linux behind the VPN is fine, and Matrix reverse fails on the phone and Linux too. Both go through `Circumvention.secureConnect`, which on a network judged blocked ("automatic" turns private DNS and split ClientHello on from the network history) routes TLS through the loopback `FragmentingProxy` and splits the ClientHello into two TLS records. A chatmail server on port 443 muxes IMAP/SMTP/HTTPS by reading SNI and ALPN from the first record (nginx ssl_preread style), which a split hello defeats; this would also explain why the same account worked on 29 Oct 18:00 (history not yet marking the network blocked) and failed from 18:11. Check next lab run: set Settings, Connectivity, Censorship circumvention to Never on the phone and run `contacts` over email; if it passes, make `secureConnect` try the plain connection first when the split connection closes (fall back both ways) or keep the split hello off for port 443 mail. I did not change this: no way to test it here.
- State at this stop (agent): items 1, 2, 3, 6, 7 have fixes with tests and sabotage checks; item 4 has a pacing fix (not proven to be the cause) plus the hypothesis above; item 5 is NOT fixed, diagnostics added. debug.yml run 41043051061 (with the review fixes) completed with success; the earlier run 41040414162 (before them) also succeeded. Opus reviewer pass done for items 1-4. Full suite result: see below.
- Full suite (agent, flock, final code before the last test-timing edit): 1500+ passed; the only failures were the known local-only "native Iroh direct contact adding" and my own `mails leave one account one by one` (a timing margin that was too tight under load; widened to 400 ms spacing / 250 ms margin, passes 3 of 3; the Nostr pacing test margin also loosened). Analyze: 28 issues (unchanged).
- Release-note lines (draft): Messages and receipts over Nostr and email now go out at a pace the servers accept, so fewer are dropped. Setting up a secure session with a contact no longer gets stuck when the first answer is lost. A group member who missed the first membership update now gets the group's signed history. A file that no route you allow can carry waits quietly instead of asking again and again, and its bubble says so.
- Device checks for the next lab run: LAN only normal order (item 1: phone should have sessions with Windows, 0 "No ratchet session"); Nostr only both orders (membership arrives, group messages confirm, no 500 chunk_req); email reverse and the `contacts` series on LAN/Iroh/Matrix/email with the phone (item 4/5 diagnostics: look for "contact_exchange to ... not delivered" in the phone's log; try circumvention set to Never on the phone for email and Matrix); a Nostr run with the new `--debug-deadline` (a report must appear even if the phone hangs).
- Item 8 (agent): (a) "repeated group service replacements retain every pending hardware cleanup" failed in teardown: `resetIdentity` -> `VaultStore.clear` deleted `vault.ratchet` while a background ratchet write (a session saved after a reset bundle) was still adding a file: "Directory not empty". Real app race (reset while writes land), fixed in `VaultStore.clear`: directory deletes (groups, ratchet, matrix) repeat up to 10 times 50 ms apart while the directory still exists. 20 of 20 local runs pass (no failing run existed locally to compare; the CI log shows the exact exception). Not sabotage-testable deterministically (needs a write landing mid-delete). (b) "Iroh group history crosses partitions through a group-only carrier": the CI log of the failed attempt is only "Test timed out after 30 seconds"; the test takes 21-27 s of real work locally, so a slower runner crosses the default 30 s with no hang (the "Group history connection closed" error is dispose cancelling the pending request after the timeout). Cause is the budget, not a race: explicit 3 min timeout on that test. (c) My pacing tests now assert the span first-to-last event (absolute scheduling) instead of each gap; 20 of 20 runs pass; unpaced code yields a span of a few ms.
