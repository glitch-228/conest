# M24c: Delta Chat review leftovers (downloads, speed, saves)

First read `/home/glitch/Documents/conest/PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `/home/glitch/Documents/conest/.worktrees/agent-m24c`
- Branch: `agent/m24c-delta-leftovers`
- Base: `617b826` on `feature/matrix-client`.
- Size: small to medium. Dart only. Code: the Delta Chat client: `lib/src/email/delta_*.dart`, `lib/src/ui/delta_chats_screen.dart`, `lib/src/ui/delta_*`, and its hooks in `messenger_controller.dart`.
- Other agents work in parallel elsewhere. Keep your hooks in `messenger_controller.dart` and `main.dart` small.

## Items (from the M24b independent review, 2026-10-16)

1. **(M2) Downloads follow the user's rules.** Delta Chat files are downloaded whatever the network. They should follow metered networks and the auto-download preset (Settings → Storage), as Conest's own files do:
   - files over the preset's size, or on a metered network, are deferred per message (per IMAP UID);
   - the bubble shows a Download action;
   - a deferred mail is not deleted from the server until it is downloaded.
2. **(M1) Off the UI thread.** MIME parsing and OpenPGP encryption and decryption of large mails run in an isolate (`compute`/`Isolate.run`), so the UI never stalls on a big mail.
3. **(M3) No quadratic saves; a real cache limit.** Saving Delta chats must not rewrite everything per message, and the attachment cache gets an LRU with a size cap.
4. **(M4) One vault write per fetch batch,** not one per mail.
5. **(M5) Cheap avatar checks at start:** no decoding or hashing of every avatar on each start; check by size and modification time, and decode lazily.
6. **The review's Low items** are not recorded. Re-read the Delta Chat input handling against the Security section of PLAN_AGENTS.md (bounds on sizes and counts, header parsing limits, authorship checks for edits and deletes) and fix what you find, each with a test.

## Tests

Each with a sabotage check:
- metered network: a large Delta file waits behind a Download action, and the mail stays on the server until fetched;
- a fetch batch of 20 mails writes the vault once;
- the cache stays under its cap and evicts the least recently used first;
- parsing a 20 MB mail does not run on the UI isolate (test the entry point used);
- avatar checks at start do not decode unchanged avatars.

The tests use the existing fake mail server (`test/support/fake_mail_server.dart`).

## Performance

These items are about stalls and battery. Name any remaining hot path in the handoff.

## Handoff

Previous round: source commit 0ecc102, integrated base 6d23989 in 7af2d20. The maintainer review below found blocking defects. Not ready to merge; the fix-round design note below awaits maintainer design review.

Done:

- UID-based deferred Delta downloads obey network cost and the storage preset, expose Download, survive restart and UID resets, and keep server mail until successful durable receipt. Bounded overflow does not block later mail; groups use the same authenticated-content policy.
- MIME/OpenPGP and attachment hashes run in isolates; a 20 MiB encrypted-file regression checks the actual parser isolate.
- One durable vault write per bounded fetch batch, reused immutable JSON rows, indexed descriptors, and pruned incremental cache references.
- A 256 MiB / 4,096-file metadata-based LRU protects saved files and archive-owned legacy copies. Existing pinned legacy data remains readable if over the new cap; new admissions must fit.
- Lazy bounded avatar restoration avoids startup decoding/hashing. This base stores avatar data inline, so encoded lengths and identity replace nonexistent file-stat checks; attachment-cache checks use size/mtime.
- Parser/header/token limits tightened, with authored-control regression coverage preserved. M25 integration also retains protocol replies across email limits/restarts, isolates account quotas/cursors, and preserves progress after storage or recipient failures.

Verification:

- All 26 Delta controller tests and 223 targeted mail/protocol/content/parser/avatar/outbox/queue/cache/PGP/email/network-budget tests passed on the final integration source.
- All 52 sabotage checks failed as expected with individual guards removed, then source was restored. Evidence: review/M24c_sabotage.json; repeatable runner: tool/m24c_sabotage.py.
- Analyzer: 28 baseline issues, no new issues.
- Full suite on final source: 2,177 passed, 24 environment-gated skips. Only the exact native-Iroh case documented in PLAN_AGENTS.md is excluded. The suite ran on its own GitHub runner; no other local session was interrupted.
- Qualified final CI run: 41284164393, https://github.com/glitch-228/conest/actions/runs/41284164393, source 0ecc102 including M25: all 14 jobs passed on attempt 1, including Android/Linux/Windows builds and every live carrier qualification. Evidence: review/M24c_ci.json.
- Independent security reviewer m24c_security_review: confirmed findings fixed with tests; final follow-up found no additional concrete findings. Review record: review/M24c.md. Maintainer review/merge approval remains separate.

Performance handoff:

- Remaining paths to profile before a stable release: the single up-to-42 MiB worker input transfer, bounded first-display avatar sanitization, shared vault snapshot-map preparation, first-use cached-key validation, and the existing minute expiry refresh in an open Delta chat. The sender-header worker receives an owned prefix capped at 512 KiB.
- Encrypted mail up to 64 KiB has a control-read allowance; authenticated attachment policy is then checked before caching/deletion. Large public-key mails can be deferred before body fetch.

Release-note drafts:

- Delta Chat files follow download settings and wait for Download on metered connections.
- Improved handling of large Delta Chat messages.
- Delta Chat file caches now manage their storage limits.
- Important: save Delta Chat files you need to keep before updating.

Device checks:

- Android metered/Wi-Fi switching while mail arrives.
- Frame timing for first avatar display and 20 MiB mail, added message latency, idle CPU and wakeups on Android/Linux/Windows.
- No GUI automation, local builds or physical-device work performed, as required by PLAN_AGENTS.md.

## Progress log

- 2026-10-31: Read PLAN_AGENTS.md and the Delta mail/controller/cache paths. Starting from the named clean worktree at 617b826. Design: bounded IMAP batches with durable acknowledgement before deletion, UID-based deferred downloads, isolate mail jobs, incremental serialization/cache bookkeeping, and lazy avatar restoration.

- Implemented bounded 20-message/48 MiB fetch batches with one Delta vault save before server deletion; deferred UIDs survive restart and have a translated Download action. Existing cache/vault failure controller tests passed. New twenty-message save-count test passed.
- MIME/PGP build/read paths now use isolates, including receipts/Securejoin, and attachment SHA-256 uses an isolate. The 20 MiB encrypted file test passed (actual parser isolate identity differs from UI).
- Added a 256 MiB / 4,096-file metadata-based LRU, incremental cache references, descriptor lookup indexing, and reused immutable JSON rows.
- Avatar storage in this base is inline encrypted-vault data, not avatar files: there are no file modification times to check. Preserved the storage format, using encoded lengths and object identity without hashing/decoding, and validating only when an avatar is displayed. Existing avatar bounds tests passed. File-cache startup uses size/mtime only.
- Input review: reject duplicate identity/control headers, repeated Autocrypt attributes, oversized Autocrypt values, invalid MIME field names/boundaries, oversized invites and restored token collections. Keep the existing password-authenticated Securejoin-v3 format (which legitimately omits protected identity headers); ordinary signed chat mail must carry protected identity headers.

- Merged origin/feature/matrix-client at c80f136 cleanly. Independent reviewer m24c_security_review identified archive-file migration ownership, deferred saturation, permanent retry blockage, optional-header poisoning, carrier compatibility, Download wake-ups, stale cache references, LRU-hook naming, hint restore bounds, lazy avatar expansion, pinned legacy caches, full-disk migration, and repeated UID discovery. Fixed the confirmed findings with regression tests; follow-up review pending final confirmation.
- Preserved larger Conest carrier envelopes via a bounded 4 KiB PGP packet probe rather than trusting outer MIME hints. Optional routing headers use a partial 16 KiB IMAP fetch. At most 128 deferred entries are materialized; overflow bodies remain on the server behind one durable UID floor and are revisited as slots free.
- Small encrypted mail has a 64 KiB control-read allowance because files cannot be distinguished before decryption. After signature verification, actual attachment MIME, size, preset, trust and network cost decide admission; refused bodies remain on the server and are not cached before Download. Public-key large mails are deferred before body fetch.
- Reviewed cache preserves archived/shared legacy copies, keeps existing pinned files readable, checks storage before allocating migration copies, and falls back to old paths on a full disk. New admissions enforce the cap. Retry batches reuse UID discovery; a 100-message regression checks SEARCH count.
- Latest targeted results: 18 Delta controller tests passed; cache/queue/isolate regressions passed, including 20 MiB file processing. Analyzer reached base + one new test style issue, now fixed. No local builds or physical-device work.

- Final independent follow-up reported no additional concrete findings in the reviewed fixes.
- All 34 sabotage checks detected their individual regressions as test failures (not compile failures); all mutations restored. Runner: tool/m24c_sabotage.py; summary: review/M24c_sabotage.json. Covers the five required items plus parser bounds, token limits, file policy, mailbox progress/wakes/retries, cache ownership/migration/recency/reference pruning, and UID resets.

- Analyzer: 28 existing issues, no new issues. Source and review fixes committed at b73c80e (merge c80f136 in 004e62d), pushed only agent/m24c-delta-leftovers. Qualified debug workflow run 41237119393 started: https://github.com/glitch-228/conest/actions/runs/41237119393. Local full suite started under ~/conest-lab/flutter-test.lock and is waiting for the machine's shared test slot; CI runs independently.

- Final namespace review found that arbitrary Conest IDs beginning delta: could be mistaken for Delta ownership. Replaced prefix routing with resolved descriptor ownership and preserved Conest/archive references via a snapshot-identity ownership index. Added a shared-content regression with a Conest archive file named delta:foreign. Source update requires a fresh qualified CI run.

- Ownership regression passed, with separate routing and reference-preservation sabotage checks; total 33 detected mutations, all restored. Independent narrow follow-up found no remaining concrete issue. Requeued the full suite after cancelling only this task's still-waiting lock process during mutation checks; no other session was interrupted.

- Final ownership policy also avoids pinning a separate Delta copy through a saved Conest reference. Positive shared-content test passed; analyzer has 28 baseline issues. Total sabotage checks: 34, all detected and restored. Initial CI 41237119393 passed its full qualification job and real email/XMPP/Nostr/Reticulum/Meshtastic jobs; it is superseded by the final source revision for platform builds.

- Final source b7dff0e pushed. Qualified run 41238305679 confirmed against that exact commit. Superseded run 41237119393 was cancelled after its qualification job passed; final run tests the ownership fix as well. The final full-suite waiter is active under the shared lock.

- Shared machine full-suite queue remained occupied (one active full run and another waiter ahead). Added a dedicated full Flutter suite job to the qualified debug workflow, on its own GitHub runner. It excludes only the exact native-Iroh case explicitly exempted by PLAN_AGENTS.md; all other tests must pass. This completes full-suite verification without overlapping another agent's local suite. Local queued waiter will be cancelled; no other session is touched.

- Workflow commit c1af85a adds the full Flutter suite on an isolated GitHub runner. Final run 41238646520 confirmed against that commit; run 41238305679 superseded and cancelled. No further app-source changes.

- Final qualified run 41238646520: the Verify debug transfers/storage job passed. Its Delta step passed 181 mail/protocol/content/parser/avatar/cache/queue/PGP/email tests and 19 Delta controller tests on the final source. Real Matrix/Synapse and Tor checks also passed. Full-suite and platform build jobs remain in progress.

- Full-suite CI 41238646520 completed with 2,060 passing tests, 24 environment-gated skips and one unrelated keyboard-fixture failure: push-to-talk sent KeyUp without a matching KeyDown, triggering HardwareKeyboard's regular-event assertion. The case passed in isolation locally, confirming event-mode/order sensitivity. Corrected the fixture to simulate the held physical key before attaching the release handler, preserving its release-after-call intent. A new full-suite run is required.

- Keyboard fixture correction 54f8a58 passed its focused local test; analyzer stays at 28 baseline issues. Final full qualification run 41241082262 started against that exact commit. App source remains b7dff0e.

- Run 41241082262: Tor compiled and its obfs4 test passed, but onion-service frame delivery failed after four reachability retries. The same Tor code passed in run 41238646520. Treating this as external reachability and requesting a targeted Tor-job rerun; no Tor/application code changes or test weakening. Full suite and desktop builds continue.

- GitHub rejected the targeted Tor rerun while the workflow was still active (`job ... cannot be rerun`). Will rerun failed jobs after the remaining jobs complete, preserving the successful qualifications.

- Run 41241082262: the corrected full Flutter suite passed. The keyboard fixture failure is resolved. Targeted qualification and Android build passed; desktop builds and the Tor reachability retry are the remaining CI work.

- 2026-11-01: Run 41241082262 attempt 2 is fully green: Tor retry passed; 14 jobs passed, including 2,061 full-suite tests and Android/Linux/Windows builds. Saved review/M24c_ci.json. A final fetch found origin/feature/matrix-client advanced to 6d23989 (M25). Integrating the new base as required, then repeating analyzer/tests/qualified CI on the merged source.

- M25 integration merged cleanly in 7af2d20. Analyzer remained at 28 baseline issues; 216 targeted Delta/network-budget tests and 19 Delta controller tests passed before the integration review. Run 41282657801 was superseded/cancelled for confirmed review fixes.
- Integration review found quota refusals could discard Securejoin replies and that email-account replacement reused the wrong limiter. Added a bounded durable protocol outbox, account-scoped quotas, and post-wait cancellation checks. Follow-up fixes roll back Delta state/tokens/reply allowances across parsing and persistence failures, bind cursors to mailbox setup/IMAP endpoint, and remove only permanently rejected SMTP recipients from replies. New fake-mail regressions cover retry/restart, failed join-response saves, repeated 20-request batches, same-address mailbox replacement, and a rejected recipient followed by a valid handshake.
- Independent reviewer rechecked the final fixes and found no remaining concrete defect. Final analyzer is back at 28 baseline issues. Integration sabotage checks are running; final full-suite/platform qualification follows.

- All 52 sabotage checks detected their regressions and all mutations were restored. The new retry check initially survived because the fixture could clear the failure before SMTP attempted it; corrected it to wait for an observed refusal, then proved the retry-wake mutation fails. Updated mutation targets after formatting; no compiler failure counts as a detection. Evidence: review/M24c_sabotage.json. Final positive controller/targeted tests and analyzer are running.

- Final reviewed integration source passed 223 targeted mail/protocol/content/parser/avatar/outbox/queue/cache/PGP/email/network-budget tests and all 26 Delta controller tests after all mutations were restored. Analyzer: 28 existing issues, no new issues. Logs: /tmp/m24c-integration-final-targeted.log, /tmp/m24c-integration-final-controller.log, /tmp/m24c-integration-final-analyze.log. All 52 sabotage detections are recorded. Pushing the reviewed integration for full qualified CI.

- Reviewed integration commit 0ecc102 pushed only to agent/m24c-delta-leftovers. Final qualified CI run 41284164393 confirmed against that exact commit: https://github.com/glitch-228/conest/actions/runs/41284164393. It includes the full Flutter suite, real carrier qualifications, and Android/Linux/Windows builds. Waiting for completion before final handoff.

- Final CI 41284164393: transfer/storage qualification passed, including 188 Delta mail/protocol/content/parser/avatar/outbox/queue/cache/PGP/email tests and all 26 Delta controller tests. Installer, live email/XMPP/Nostr/Reticulum/Meshtastic jobs passed. Full suite, Matrix/Tor and platform builds remain active. Saved /tmp/m24c-final-qualification.log.

- Final CI 41284164393: full Flutter suite passed on 0ecc102 (2,177 passed, 24 environment-gated skips; log /tmp/m24c-final-full-suite.log). Tor, Matrix/Synapse and Android also passed. Only Linux/Windows builds remain.

- Final qualified run 41284164393 completed successfully on 0ecc102, attempt 1: all 14 jobs passed, including full suite (2,177 passed, 24 gated skips), Android/Linux/Windows builds, Matrix/Synapse, Tor and every other live carrier/installer qualification. Final metadata and job conclusions saved in review/M24c_ci.json. Handoff and independent review record completed. Only these documentation/evidence files changed after qualification; no application source changed. No task blockers remain; device/profile checks are listed for the stable-release review.

## Maintainer review round (Opus, 2026-11-01): not ready to merge

Process (new rules in PLAN_AGENTS.md, re-read "Design note first", "Known pitfalls" and "Strict fakes, and the lab by risk"):
1. Write a short design note for the fixes below.
2. Stop. The maintainer has it reviewed.
3. Then implement.

Line numbers refer to the reviewed head 8425bf7.

### HIGH

**H1. The cache migration deletes users' files at first start, and they cannot be recovered.**
- Where: `delta_attachments_controller.dart:108` calls `cache.reserve('', 0, …)`, and `delta_cache.dart:55-80` evicts least-recently-used files before the `name.isEmpty` return (:78).
- Scenario: an upgrading user with 1.5 GiB of Delta photos. The base allowed 2 GiB / 30 days on Android and 10 GiB / 90 days on desktop. The files are renamed, then everything beyond the newest 256 MiB is deleted, and the server copies are already gone. The "save files before updating" note doesn't reach auto-updating users.
- Fix:
  - grandfather existing bytes: the cap starts at max(256 MiB, legacy total), or migrated files are evicted only by age, as before;
  - when the cap is full of new files, leave new mail on the server with Download, rather than deleting old content;
  - tie the cap to the Storage settings, like the managed cache.
- Then drop the "save files before updating" release note.

**H2. One undeliverable control mail blocks the outbox for good, and a full outbox stalls all inbound mail.**
- Where: `delta_outbox_controller.dart:73`. Only RCPT 550/551/553 count as permanent. A 552 or 554 after DATA, 552/554/501 at RCPT, and 535 are retried every 30 s forever at the head of the queue.
- The backoff does not hold: `messenger_controller.dart:6965` calls `_retryDeltaControls()` with zero delay after every `_deltaRun`, so on every IMAP batch. That means repeated SMTP logins, and on a 535 a risk of account lockout.
- At 64 entries or 8 MiB, `_stageDeltaControls` throws (`delta_outbox.dart:60`). Every inbound batch then rolls back (`email_carrier.dart:1116-1127`), and up to 48 MiB is re-downloaded every 5 minutes. Conest carrier frames past it are never read.
- Fix:
  - any 5xx that is not an auth failure is permanent for that entry or recipient: drop it, record the error, show it;
  - each entry gets an attempt cap and backoff, and a failing head moves to the back;
  - wake the drain at once only when entries were added and no backoff is pending;
  - never fail an inbound batch because the outbox is full: admit inbound-generated replies over the cap, or drop the oldest with an error.

### MEDIUM

- **M1. Pitfall 5:** `_sendDeltaMails` (6990-7008) marks a chat message failed on `LimiterRefused`, and nothing retries it. Send chat mail through the outbox, or re-queue it.
- **M2. Metered handling is far stricter than the user's preset, and deferred mail is never fetched automatically** (`delta_downloads_controller.dart:5-6,20`).
  - On metered networks every mail over 64 KiB is deferred, and every file is refused.
  - Apply the preset's per-kind metered limits instead (medium preset: photos up to 2 MiB, audio and video up to 5 MiB).
  - Re-check the deferred list and the overflow when the network cost or the preset changes.
  - Large text messages (groups with many gossip keys) must not be deferred.
- **M3. Each revisit scans the whole overflow** (`email_carrier.dart:958-1067`). Stop when the deferred list is back at 128, set the floor to the next UID, and cap the work per pass. (Flood scenario: 5,000 × 100 KiB mails, and one Download tap costs about 10k round trips.)
- **M4. Retries re-download the whole batch** (1084-1127). Keep the fetched bodies across the retry (already bounded), or retry only the failing UID. Capacity errors go straight to deferral.
- **M5. Vault write volume (pitfall 13):**
  - (a) Every IMAP batch does an immediate full snapshot write plus a notify, even for carrier-only batches or with Delta off; the old cursor save was debounced. Debounce saves that only move the cursor. Don't rebuild 128 placeholder chats per batch.
  - (b) The outbox can hold 8 MiB inside the snapshot. Use its own store, or cap it at about 512 KiB with a per-recipient cap.
- **M6. Main-isolate work:**
  - `CarrierMail.read` decodes armor for every fetched mail ≤ 2 MiB in the batch loop (`email_carrier.dart:1038`). Check `hasCarrierPacketPrefix` first.
  - `DeltaStoredAvatar.bytes` decodes and re-encodes PNGs inside widget build (`delta_avatar.dart:360`, `delta_content_widgets.dart:32-44`). Use a base64 decode, or an isolate plus a cache.
  - Incoming avatar headers are decoded on the main isolate (`delta_protocol.dart:506,618`).

### LOW

- **L1. Pitfall 6:** `resetIdentity` (12578) clears none of `_deltaControlRetry`, `_deltaFileCache`, the descriptor and ownership indexes, or `_deltaWaitingForOutbox`.
- **L2. Cache accounting:**
  - a manual attachment delete (16189) doesn't update `DeltaAttachmentCache` `_bytes`;
  - `reserve` sets no space aside before `record`;
  - `_entries[key]!` after an await can throw.
- **L3.** A manual Download can quietly remove its entry: when over budget, when `fetch` returns null, or on `consumed=false` (1031-1062). Show an error and keep the entry.
- **L4. Placeholder chats:**
  - their name comes from the unauthenticated outer From;
  - `at` resets on every save, so placeholders float to the top;
  - a Message-ID hint can redirect a Download.
- **L5.** `emailCarrierConfig` re-parses JSON per call, including per bubble in build. Cache it.
- **L6. Interop:** exactly one inner From, To, Message-ID and Chat-Version is now required, and the header-name regex (`mime.dart:68`) rejects "Name :". Mail failing these checks stays on the server silently. Relax where Delta Chat or other mailers differ, and check against a current and a year-old Delta Chat (including MDNs).
- **L7.** `Isolate.run` copies up to 42 MiB into the worker. Use `TransferableTypedData`.

### Repository hygiene

Don't merge the `review/` folder (CI and review records belong in the PLAN file's handoff). `tool/m24c_sabotage.py` may stay.

### Clean in this review

- mail deletion only after a non-debounced save;
- post-acquire cancellation;
- account-scoped limiter keys;
- the 16 KiB partial fetch;
- the new `dart_tests` CI job, which is correct.

### Lab check (maintainer)

A phone + Linux run of build 41284164393 is in progress (email alone in both orders, then all transports together). Results follow here.

Lab results, build 292 (debug run 41284164393), phone + Linux, runs `~/conest-lab/device-lab-reports/20261101T164725Z`, `165952Z`, `171106Z`:

| Run | Phone (texts confirmed, handling p95, files complete) | Linux |
|---|---|---|
| Email, normal | 30/40, 9.1 s, files 0/1 | 40/40, 5.8 s, files 0/2 |
| Email, reverse | 35/40, 9.6 s, files 0/1 | 36/40, 7.5 s |
| All, normal | 40/40, 0.6 s, files 4/5 | 40/40, 3.2 s, files 3/5 |

- No decrypt failures; no failed steps apart from the phone's Tor step, which is the known filtered network.
- The slow handling and the missing confirmations on email come from M25's limiter waits inside incoming processing. G8 (agent/g8-gate-regressions) fixes that, and with it email confirmed 40/40 and 39/40. Merge feature/matrix-client once G8 is in, then re-check.
- Files over email completed 0 of 3. Check whether the email-only burst's 1 MB file is expected to arrive over email in this build, or is outside what email carries today (M53 brings files to carriers). If it is a Delta download-policy effect (metered deferral, M2 above), fix it in this round.

## Fix-round design note — 2026-11-02 — approved with the amendments below

Scope: H1–H2, M1–M6, L1–L7 and repository hygiene above. This replaces the unsafe migration/outbox assumptions of the previous round. The maintainer has approved implementation with the design-review amendments below, which take precedence over the original proposals. After that, merge the current feature base containing G8 before changing the inbound path; retain G8's queue/acknowledgement boundary. The locally available base ref still names 6d23989, so G8 availability must be checked at integration time.

### Approach and failure behavior

1. **Preserve cache contents (H1, L2).** Remove startup quota eviction. Use the managed Storage budget/retention policy, not an independent 256 MiB limit. Grandfather both existing bytes and file count: effective admission ceilings start at least at the observed legacy usage. Migration only renames an exclusively Delta-owned file, or copies a shared file after checking free space; failure leaves its original path readable. Pins, saves and archive ownership remain protected. Size pressure must refuse a new admission and retain its server UID with Download, rather than delete an irreplaceable older copy. Delta content is exempt from age eviction by default and from managed size eviction. A refused admission exposes storage-full state and a free-space action; server retention is not a permanent backup. Use one serialized cache ledger with explicit reservation/commit/release tokens; deletes update the ledger, failed writes release reservations, and callbacks recheck entries after awaits. Account for pending reservations as well as disk bytes. Remove the save-before-update release-note draft once this fix passes: that warning cannot make auto-updates safe.

2. **Unify outgoing retry state without inflating the vault (H2, M1, M5b).** Queue ordinary Delta chat mails as well as protocol replies. Put payloads in an encrypted, account-bound side store using a separate vault-derived key, following the existing side-store pattern; no raw MIME payload remains in the main snapshot. Bounds: 64 active jobs; at most 48 ordinary jobs, with 16 slots and 8 MiB reserved for controls; total payload storage at most 512 MiB and subject to the free-space reserve; per recipient at most 8 jobs/128 MiB. Count group mail against every recipient's allowance while storing its body once. Only metadata and one payload are loaded for sending. Keep the snapshot's job manifest/failure metadata below 64 KiB, and bound/expire side-store records too. Legacy inline controls migrate durably before their old field is removed.

   Prepare encrypted job files before the Delta state commit; that non-debounced commit publishes their bounded job IDs alongside chat changes/cursor. Use authenticated encryption with fresh nonces and account/job-bound associated data; enforce file-size bounds before decryption and private file permissions. The drain may send only published jobs. A crash before publication leaves disposable prepared files; a crash after publication recovers the jobs. SMTP success/removal and retry metadata are durable side-store updates, avoiding a full vault write for each accepted reply. Stale manifest IDs are harmless and pruned with a later state save. Tests must cover both sides of every publication/removal boundary. SMTP acceptance remains handed-off, never recipient delivery.

   An inbound-generated control never rolls back the inbound batch merely because queue capacity is exhausted. Evict the oldest queued control for the same recipient/global control budget, with a bounded persistent user-visible error; never evict ordinary chat jobs to admit a remote reply. If a single control cannot fit or its spool cannot be written while the incoming state can still be saved, record its failed-reply status and continue processing inbound mail. An explicit user send that cannot be staged reports failure before being accepted. These policies trade a visible failed control for bounded storage and continued receipt; they do not discard chat history or attachment originals.

3. **Retry each job fairly (H2, M1).** Persist attempts, next eligibility and expiry. Temporary network/SMTP failures rotate the job to the back, with exponential backoff from 30 s to 30 min and an eight-attempt/24-hour limit; then park/report failure rather than block others. A non-auth 5xx is permanent for its indicated recipient; a multi-recipient DATA failure first splits once into recipient jobs. Keep FIFO within each chat while rotating eligible heads between chats. Authentication failures suspend SMTP for the account and surface a credentials action; incoming batches and new jobs cannot trigger more logins until credentials/account state changes or an explicit retry. Limiter refusals retain the job, honor retryIn, do not consume a delivery attempt and never mark a route or chat message failed. One timer targets the earliest eligible deadline; new enqueue/connectivity/policy events may wake eligible work but cannot reset existing backoff. Cancel/suspend it on dispose, reset, account replacement, cold/energy and transport-off transitions. This queue contains Delta PGP mail only; Conest ratcheted envelopes still seal at their final transport turn.

4. **Apply presets to authenticated content and revisit by events (M2, L3–L4).** Use the shared preset's actual media-kind, decoded-size, trust and network-cost rules, including its metered allowances. Never classify all encrypted mail as documents or all metered files as refused. The current parser accepts non-file mail up to 2 MiB: permit bounded classification of that envelope so valid text/gossip is not deferred by a 64 KiB guess. For larger unknown mail, use a conservative candidate ceiling derived from the largest allowed media kind plus bounded MIME/armor overhead; after worker verification, only the actual allowed content may enter the cache or cause deletion. Encryption hides kind/decoded size before parsing: some rejected candidates necessarily incur one bounded classification fetch. Unsigned hints may optimize fetching but cannot authorize content or redirect Download. This wire-cost tradeoff is explicit for design review.

   Network-cost/preset changes schedule bounded reevaluation of deferred UIDs and the overflow floor; storage becoming available also wakes capacity deferrals. Identity is mailbox incarnation + UIDVALIDITY + UID throughout. Placeholder identity/time is stable, its label neutral until verified, and a Message-ID hint never chooses the UID for an authenticated bubble. Manual Download removes its entry only after authenticated consumption and durable receipt; over-budget, missing/null body, unsupported/consumed=false and storage errors keep it retryable and show an error. UIDVALIDITY/account replacement invalidates the old namespace explicitly.

5. **Bound receive work and retry retained data (M3–M5a).** Separate the forward watermark from the deferred/overflow bookmark. Use bounded UID-range discovery rather than materializing/scanning the whole overflow; cap a pass at 128 metadata requests and 20 bodies/48 MiB. Stop overflow work when the newly available deferred slots are filled and preserve the next UID as the floor. A manual Download must not revisit every old UID. Empty/sparse UID ranges advance using UIDNEXT and bounded adaptive windows, without an unbounded empty-range loop. Continue background work only while a pass made progress; no timer polling of a full unchanged list.

   Keep the bounded fetched/verified batch while retrying a transient local commit; reapply verified input against current serialized state without another body fetch or spending reply allowances again. Bound retained decoded content independently to 48 MiB, so compressed inputs cannot multiply the batch's memory budget; flush a smaller batch before admitting another expanded result. Capacity errors defer the affected UID immediately. Release retained buffers on a namespace/mode change or after three local attempts/30 s; thereafter wait for storage/user/network events with the server copy intact. Cursor-only changes use the existing debounced save without notify; content, reply-publication and deletion-dependent state still require the non-debounced commit. Carrier delivery must retain its durable-consumer boundary from G8. Reuse unchanged placeholder/chat rows instead of rebuilding 128 entries each batch.

6. **Keep parsing out of rendering (M6, L5, L7).** Probe the bounded carrier packet prefix before calling CarrierMail.read; ordinary Delta ciphertext must not take the synchronous carrier armor decoder path. Transfer large owned mail/file buffers through TransferableTypedData into workers, including returned large attachments; constructing transfer buffers may require one bounded copy, but worker dispatch must not clone the full payload again. Decode/sanitize incoming and restored avatars in workers, once per immutable avatar identity; widget build only reads prepared state. Preserve the 128-avatar/8 MiB encoded budget; cap the prepared avatar cache at 32 MiB/128 entries, expire unused results after five minutes, allow at most two avatar workers and one large-mail worker, and discard stale results by controller epoch. Cache parsed email configuration by snapshot-row identity; cache descriptor comparisons instead of JSON-encoding them in per-bubble build paths.

7. **Lifecycle, interoperability and cleanup (L1, L6, hygiene).** One reset/dispose path invalidates the Delta epoch and clears queues, timers, retained batches, pending workers, parsed config, file-cache futures, descriptors, ownership/reference indexes and waiting flags. Pausing a mode preserves durable jobs/backoff but releases transient work; late completions cannot write another account or restored vault. Keep mailbox-incarnation checks and authorization before cache/deletion effects. Before relaxing parser rules, collect fixtures from official current and roughly year-old Delta Chat release tags, including MDNs, groups, classic/v3 Securejoin and whitespace before a header colon. Normalize legal syntax and accept demonstrated optional fields, while retaining verified author/message identity and rejecting ambiguous identity/control duplicates; never substitute unsigned outer identity for authenticated authorship. Unsupported mail remains on the server with a bounded visible diagnostic. No new Conest wire behavior/capability is planned. Fold CI/review evidence into this PLAN handoff and remove this branch's review/ artifacts before handoff.

### Strict fakes and proof

Make the affected fakes stricter in a separate first implementation commit. Use controllable clocks, bounded IMAP UID windows/UIDNEXT, exact fetch-byte/round-trip counters, SMTP refusals at AUTH/RCPT/DATA, strict quotas, and crash/failure injection at spool/vault/cache boundaries. Each new behavior gets a positive regression and a sabotage check.

- Cache: simulated 1.5 GiB legacy metadata survives startup/migration with no deletion; full-disk/shared/pinned cases retain readable originals; simultaneous reserve/delete/write failures preserve byte accounting and block new mail admission safely.
- Outbox: cover 501/535/552/554 at the appropriate phases, temporary refusal then another recipient's successful delivery, attempt/expiry limits, a flood of incoming batches during backoff/auth suspension, cap saturation followed by later Conest carrier traffic, normal chat limiter retry, group recipients, and restart/crash publication boundaries. Assert inbound completion while SMTP/limiter futures remain blocked.
- Downloads: test each preset/network/media boundary, large text with gossip, policy-change automatic resumption, a 5,000-mail overflow with one freed slot and bounded requests, retained-body retries without refetch, UID reset/replacement, spoofed matching hints, stable placeholders and every manual failure path.
- Performance/lifecycle: count zero heavy parser/avatar/config/JSON calls in widget builds, verify worker transfer ownership and stale-result rejection, check cursor-only save/notify counts, then reset/mode/account changes while every async stage is blocked. Retain authored edits/deletes and Conest compatibility cases.
- Interop fixtures and CI: verify the two official Delta Chat generations, including MDNs, before changing acceptance rules. Run focused tests during work, the full suite once at round end, analyzer, independent security review and qualified debug CI. Record source/tag hashes and sabotage evidence in the PLAN rather than review/.

### Known-pitfall design check

These are design commitments, not claims that the current code already passes.

| Pitfall | Design invariant |
|---|---|
| 1 | Inbound waits only for bounded local processing/durability, never SMTP, a limiter or transport start. |
| 2, 16 | G8/final-transport sealing stays intact; the new spool does not hold Conest ratcheted ciphertext. |
| 3 | One due-work timer, event wakes, and cancellation on every lifecycle/mode boundary. |
| 4 | No relay-lease change; no receive lease is held waiting for an outbound reply. |
| 5 | Limiter refusal retains queued work and never cools a route or fails the chat. |
| 6 | Epoch plus complete reset/dispose cleanup prevents stale work crossing vaults/accounts. |
| 7 | No indefinite transport hold or attachment pin; active reservations/jobs have explicit expiry. |
| 8, 15 | SMTP/store acceptance does not count as delivery or improve receipt-based ranking. |
| 9 | Authenticated ownership and namespace checks precede cache, cursor, cancellation and deletion effects. |
| 10 | Metadata/body/attempt counters cover every discovery, manual, retry and resume path. |
| 11 | Queue continuation requires progress and yields asynchronously; no recursive fallback. |
| 12 | Counts, byte caps and expiries bound jobs, recipients, retained data, workers and failure records. |
| 13 | Large payloads live outside the snapshot; the job manifest/failure metadata has a byte cap. |
| 14 | No peer-dependent new wire behavior; any such need discovered later requires a reviewed capability change. |
| 17 | Per-job backoff/attempt limits, rotation, permanent failure handling and non-blocking inbound admission. |
| 18 | Migration never quota-evicts existing content; new pressure preserves server copies with Download. |
| 19 | Rendering performs cache lookups only; parsing, decoding and large-buffer work belong to workers. |

### Lab dependency and stop point

Lab check needed after the first green fix-round build, before further review rounds: maintainer repeats phone/Linux email-only runs in both directions and all-transports runs, measuring confirmed delivery, app-added handling p95, file completion, frame timings, idle CPU and wakeups against the prior build. Trace the lab's 1 MB file through its actual route: distinguish Conest carrier transfer/M53 eligibility from a Delta MIME attachment, and record the dependency if M53 is required rather than mislabel it as preset deferral. Preserve the existing no-local-build/no-device-automation rules.

Progress: 2026-11-02 — read the updated shared rules and maintainer/lab findings, inspected the affected cache/outbox/download/worker paths, and wrote this design. Maintainer review text is preserved. Application source is unchanged; no new build or full-suite run is appropriate before the design review passes. Stop here for the maintainer's design-review result.

## Design review of the fix-round note (Opus, 2026-11-02): passes with changes

Fold these into the note, then implement. Changes 1 and 3–5 matter most.

1. **H1 / pitfall 18: age cleanup is still silent, permanent loss.**
   - Delta files have no server copy once consumed, so exempt them from age eviction by default. If age eviction stays, it must be an explicit Storage setting, and the bubble says the file was removed.
   - Conest's managed size eviction never deletes `delta-*` files; only refusing new admissions responds to size pressure.
   - "Retain on server with Download" lasts only as long as the server keeps mail (chatmail deletes after days). When admission is refused, show a visible "storage full" state with a way to free space.
2. **H2: a 5xx after DATA on a multi-recipient job.** Plain SMTP gives one reply for all recipients. On a permanent DATA-stage 5xx, split the job once into per-recipient jobs to find the bad recipient, and only then mark the job or that recipient permanent.
3. **H2 / M1: rotation must not break per-chat order.** Keep FIFO within a chat (edits, deletes and reactions never before their original), and rotate between chats or recipients. Or a job waits for the job it depends on, and parks when that job parks. Test it.
4. **H2: remote-triggered replies must not evict the user's own controls.** Securejoin answers and other remote-triggered replies get their own budget and may evict only each other; user-authored controls (deletes, edits, group changes, read receipts) are ordinary jobs. Test: a flood of replies does not evict a queued delete.
5. **H2 / M1: one stuck recipient must not block group sends** (pitfall 17). When a recipient's allowance (8 jobs / 128 MiB) is full, drop them from that group job with a visible error, rather than refusing the send. Or cap per recipient only for direct mail.
6. **H2: suspending SMTP after an auth failure must be per account, at channel level,** so Conest carrier frames through the same account's `_paced` login respect it too.
7. **H2 / L1: lifecycle of the side store.**
   - `resetIdentity` deletes the side-store files and their derived key.
   - Replacing the account marks jobs bound to the old account visibly failed (chat messages show Not sent) and purges them.
   - The 24-hour expiry also covers time spent refused by the limiter, and ends in a visible failure, never a silent drop.
8. **M2: the metered classification fetch needs a byte budget.**
   - Use the unsigned From hint only to choose a smaller ceiling: a non-trusted sender gets the small one, and a spoofed trusted address gets at most the bounded large one.
   - Add a daily metered byte budget for classification; beyond it, defer with Download.
   - Test with a stranger's flood on metered data.
9. **M4: one poison mail must not stall the batch.** After three attempts, park or defer that UID with a visible error and commit the rest of the batch. Only a failing vault or storage write may hold the whole batch.

**Minor:**
- **M6:** expire the avatar cache lazily on access or insert, not with a five-minute timer (pitfall 3). De-duplicate requests started from build; widgets learn that an avatar is ready through a listenable, never by awaiting in build.
- **Crash after SMTP accepts:** a crash between acceptance and removal from the side store causes a duplicate send. Test that boundary, and state the assumption that receivers drop duplicates by Message-ID.

**Covered as written:**
- the L2 cache ledger;
- M3 UID discovery and the floor fix;
- M5a debounced saves for cursor-only changes;
- prepared placeholder and chat rows;
- L3–L7;
- the interop fixtures;
- dropping the release note;
- removing `review/`;
- G8's boundary;
- the lab plan.

When done: a qualified CI run, then hand back. The maintainer runs the lab, batched with G7 and G8, and the final review.

## Approved implementation decisions — 2026-11-02

The Opus result above authorizes implementation. Its nine required changes and minor comments are incorporated as follows:

- H1: no automatic age or size eviction of Delta originals. Use the shared Storage admission budget, grandfather existing bytes/count, and retain a visible storage-full deferred UID with a free-space action. Managed cache cleanup explicitly excludes Delta-owned content, including legacy/shared ownership.
- Outgoing work: preserve per-chat FIFO/dependencies for originals, edits, deletes, reactions and group changes. Rotate only eligible chat/recipient heads. A permanent DATA failure of a multi-recipient job splits that job once; recipient results then determine failure.
- Queue classes: only inbound-generated Securejoin/automatic answers use the reserved remote-reply budget. User-authored changes and read receipts are ordinary jobs. Remote floods may evict only other remote replies. Group fan-out omits a saturated recipient with a visible failure and continues the remaining recipients; direct-mail admission still enforces its recipient cap.
- Authentication: SMTP auth suspension belongs to EmailCarrierChannel and covers both Delta mail and Conest carrier sends. Only credential/account changes or explicit user retry release it; ordinary incoming batches cannot.
- Lifecycle: reset invalidates active work, deletes the side store and its derived key material; account replacement marks old jobs Not sent before purging. All jobs, including limiter-refused jobs, expire visibly after 24 hours. An accepted-but-not-yet-removed SMTP job can be resent after a crash, using its unchanged Message-ID; receiver Message-ID deduplication is the assumption and is tested.
- Metered classification: reserve a durable per-account daily byte allowance before candidate body fetches (32 MiB total, of which at most 2 MiB is for untrusted hints). An unsigned hint may only select the smaller untrusted ceiling (64 KiB); a spoofed known sender remains bounded by the trusted ceiling and total allowance. Exhaustion defers with Download. These are classification wire-byte ceilings, separate from the authenticated per-kind preset.
- Poison mail: retain and retry bounded verified input; after three attempts isolate/defer that UID with a visible error and commit other mail. Only failed local durability can hold the entire batch.
- Avatars: expire unused prepared results lazily on access/insert, not by a periodic timer. De-duplicate requested work and publish readiness through a listenable; no widget awaits/parses/decodes in build.
- Strict-fake tests specifically cover queued delete versus remote-reply flood, edit ordering, saturated group recipient, channel-wide auth suspension, limiter expiry, stranger classification flood, poison UID progress, and every SMTP acceptance/removal crash boundary.

Progress 2026-11-02: reread the approved design review and formatter warning. The working base fetched from origin is still 6d23989, without G8. Start independent strict-fake/cache/outbox work now; verify the G8 integration prerequisite before inbound-path integration and final qualification. Preserve the maintainer's review and lab records.

### Fix-round implementation log

- 2026-11-02: Incorporated all required Opus design amendments and committed strict SMTP/IMAP fakes first (251f7c0); their two focused tests pass. The shared formatter changed the non-whitespace diff, so its fake-file result was restored and those regions formatted manually.
- Cache: no startup or quota eviction; admission grandfathers legacy bytes/count and uses the managed default budget. Explicit reservations and physical write/delete publication are serialized. Tests cover a sparse 1.5 GiB aged legacy file, failed allocation, cancellation before write and deletion while publication is blocked. Four new cache cases and the adapted pressure/pinned cases pass. Preserved unprefixed migration fallbacks are now included in accounting.
- Added an independent encrypted outbox-store component (not yet connected to the controller): published job IDs, recipient FIFO/deadlines, remote-reply isolation, DATA splitting, persistent retry/expiry and metered classification budgets. Component review found six concrete storage/auth races; fixed actual staging bounds, the ordinary-byte reserve, remote rename-error admission, legacy accounting, physical cache delete/write serialization and the pre-AUTH suspension gate. New strict regressions cover those cases.
- SMTP suspension is account/channel-wide and optional persisted config; queued connections recheck authorization immediately before AUTH. Three focused SMTP cases pass, including a blocked connection released after another receives 535.
- Large MIME/file worker transfers now use TransferableTypedData in both directions; incoming avatar sanitation is performed in the parser worker. The actual 20 MiB encrypted-file regression passes. Avatar widget preparation is still pending.
- G8 is available as reviewed origin/agent/g8-gate-regressions at 5a1ebc0, but is not on the current feature base. Integrate it into this task branch for the approved inbound prerequisite without modifying its branch; the maintainer retains control of merging feature/matrix-client. Final base integration/qualification remains required.
- Still required: connect durable outbox/manifest/failure UI and lifecycle, bounded UID discovery and retained retries, preset/policy events plus durable metered budget, prepared avatar listenables/config cache, interoperability fixtures, storage-full actions, sabotage proofs, cleanup of review/, full-suite/analyzer/qualified CI and final independent review. Current green tests are component checkpoints, not a handoff.


### WIP publication checkpoint — 2 December 2026

Preserved the outstanding Delta Chat receive/download/avatar/outbox/storage UI and translation work at the user's request. This is a work-in-progress snapshot, not completion of the review or qualification. The existing fix-round design/review requirements remain; no new tests, builds or CI were run for this publication-only checkpoint. Source and test edits were preserved without implementation changes.


## Corrective local qualification round — 2 December 2026

Base272a8be retains reviewed widget checkpoint9ec9839 and Luna's English metadata-only correction. Sole Delta source/test writer owns this round; l10n unchanged. Source/status/initial dirty patch preserved with SHA256 manifest in a local writable restore folder before edits. No device, service or network operation required.

Reproduced/classified seven reported Delta failures:
- Physical reserve refusal threw generic StateError, classifying a retryable storage UID as poison/failed. Emit existing typed DeltaCacheFullException instead. This preserves incoming mail and visible storage action.
- Storage-deferred UIDs were parked but never released on explicit storage/policy events. On the next receive batch's latest committed cursor, unpark only reason=storage; preserve poison-mail parking. No polling, bypass of presets/budgets, or broader retry storm.
- Overflow discovery filled its last free slot at the end of a bounded page but left an artificial next-UID floor. Clear only when the page truly ends and discovery reached its lastUID; retain floor for a partial128UIDpage. Existing final-page regression + new partial-page case cover both directions.
- Two legacy-avatar tests and the signed-avatar restore assertion expected eager bytes. The live signed avatar assertions pass; restored encoded sources intentionally stay lazy. Tests now assert source retained/bytes not yet prepared, explicitly prepare, then verify exact bytes, priority/count/byte limits and serialization. No eager decoding added to startup/build paths.
- Durable-reply restart was intermittent here (two isolated passes then a failure). It raced the asynchronous refusal-deadline commit and expected delivery within15s despite a persisted2min backoff. Add a read-only test deadline hook; wait for refused-turn boundary and advance one shared clock3min before restarting. No product retry/backoff semantics changed. Corrected isolated test passes3repetitions.

Focused evidence:7affected Delta component files99pass; affected controller fake-mail group25pass; deferred queue suite8pass including storage-vs-poison and partialpage additions; signed-avatar exact fixture1pass. Analyzer29existingissues, no new changed-path finding. Existing local full-suite/CI failures unrelated to these seven are not claimed fixed. Full suite and exact-head CI still required before qualification. Sabotage/restored evidence recorded locally after these focused passes.

Narrow non-Delta test-only ports requested by coordinator:7562150 waits for ratchet_hello itself (a route_update may park first);7fc3f7e stamps parked h1/h2 with the fixed test clock;7686625 observes configured relay source active-or-dropped after fast completion. Only test/messenger_controller_test.dart hunks applied, no M33 production source or unrelated plan changes. All3ported tests pass; original lease/restart/expiry/integrity/drop/no-file/sender-fallback assertions retained. Each3Delta source correction sabotage fails its corresponding regression; allsource restored, exact4targeted regressions pass again.99component+25controller checks green; no fullsuite/device run in this local round.


Independent local review follow-up: publication of5825bde held. Reviewer identified missing continuation after a full128UIDpage of consumed carrier frames, and after a capacity event frees a slot in an initially full deferred queue. Both reproduced: carrier-page test timed out15s; capacity-event test initially passed due the initial SELECT new-mail wakeup, then correctly failed15s once a strict fake IDLE-entry counter triggered the event only after the client settled. Continuation now requires a remaining floor, room and actual progress relative to the starting floor or a genuinely freed deferred slot. No new polling/timer, poison retry, page-size change or unbounded allocation. Both regressions and all10queue tests pass; tests verify every sequence FETCH page stays under128UIDs. Preparing second logical commit; before/5825bde/final will all be restored in the fresh publication bundle. Re-review requested; no push yet.

Final review-follow-up focused requalification:7componentfiles101pass; affectedcontrollergroup and3narrowports28pass; analyzer29existingissues. Before-fix red capacityevent test waits for realIDLE, eliminating startupnewmail confound; both source and strictfake remain bounded. No remote push until reviewer disposition.
