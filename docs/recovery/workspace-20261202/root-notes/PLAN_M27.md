# M27: one file from several sources, and relay blobs

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here.

- Worktree: `.worktrees/agent-m27`
- Branch: `agent/m27-sources-blobs`
- Base: `20c79a1` on `feature/matrix-client` (after the G1b merge).
- Size: large. Dart (transfer receive path, controller hooks), plus Rust for the relay ops in part 2. Security-relevant (who may serve or store file data): a reviewer pass at the end of each part (model opus, code only: no builds or tests).
- Another agent (G6) fixes re-test findings (sessions, Nostr, contact re-adding, the file-piece request loop). Keep your hooks in `messenger_controller.dart` and `main.dart` small. If you touch the file-piece request path, merge `origin/feature/matrix-client` often.
- **Background:** the maintainer's plan, `<private-plans>/plans/velvet-seeking-walrus.md` (read only), sections:
  - "D4. One file from several sources";
  - "M27a first: one peer, several routes";
  - "Tier 2 blobs" and "Tier 3 multi-source" under M27.

## Part 1: one file from several sources (D4)

**Today:**
- A 1:1 file is fetched from one peer, over several routes. `RouteStriper` (`lib/src/transfer/route_striper.dart`) shares blocks between LAN and Iroh.
- The receive state, `_InboundAttachmentState` (`messenger_controller.dart` ~40770), is per peer, with about 15 uses of `state.peerDeviceId`.
- Own devices can serve a file they have, but only as a single-source fetch (`_fetchFileFromOwnDevice` ~36932).
- Group files already have several providers (`lib/src/group_file_scheduler.dart`).

**Do:**
- **Sources:** the receive state gets a source list: (device, route) pairs.
  - The sender.
  - The account's own devices whose sync digests or "have" events say they hold the file.
  - Contacts' own devices, when the sender's device list says they hold it (later; leave a hook).
- **Block assignment** through `RouteStriper`, keyed by (device, route):
  - shared by measured speed;
  - hedging within the existing budget;
  - a failed source rests;
  - the `PartialTransfer` journal keeps working, so a transfer resumes after a restart with whatever sources are there.
- **Every block is verified:** the CAT2 AEAD under the file key, which own devices hold through the file grant. A source that serves a bad block is dropped for this file, and the block is fetched again elsewhere.
- **Serving:** keep the existing checks on who may serve (the own-device serving validation, content refusals per transport).
- **Capability:** the old one-source path stays for peers without the capability (reuse `multiRouteBlocksV1` if it fits; otherwise reserve `multiSourceTransferV1`, appended).

**Tests** (on `test/support/fake_path_network.dart` or the existing fakes), each sabotage-checked:
- the sender and an own device at different speeds share by speed;
- a source dropping mid-file loses nothing;
- a source serving a corrupted block is dropped and the block is fetched again;
- a restart mid-file resumes from the journal;
- group parity: a group file uses own devices too (if group files already allow it, test that it stays so).

## Part 2: relay blobs (tier 2)

**Design** (from the plan, adapted to relay v2):
- **Relay ops** over v2 sessions (`native/conest_relay`, relay v2):
  - `blob_put`: needs a write token from registration; hash-checked; max 4 MiB per blob (configurable); TTL up to 24 h; per-account quota.
  - `blob_get`: the hash is the read capability; rate-limited.
  - `blob_has`.
- **Storage:** files with an index and a sweeper; the operator's limits come from config, and v1 stays untouched.
- **Sender:** uploads each encrypted block (the CAT2 frames) once to up to two relays it is registered with, when the receiver is offline or slow. The manifest lists the blob hashes. Groups upload once for all members.
- **Receiver:** a `relayBlob` source in Part 1's source list. Blocks go through the same verification and journal.
- **Capability:** `relayBlobAttachmentsV1` (append).
- **Battery and data:** uploads follow the energy policy and metered rules.

**Tests:**
- Rust tests in CI for the relay ops (quota, TTL, hash check, rate limit; sabotage through a throwaway branch, as PLAN_AGENTS.md says);
- Dart: a fake relay with blobs; a receiver that comes online later gets the file from blobs alone; a tampered blob is refused.

## Performance

No polling for blob availability where a subscription exists. Bounded concurrent requests per source.

## Handoff

### Part 1: one file from several sources (done)
- `lib/src/transfer/block_sources.dart`: `BlockSourceSet` (RouteStriper keyed by (device, route); per-source window; hedging; failed source rests; late source skipped; bad block drops a non-sender source for the file, the sender only rests) and `OwnDeviceFileIndex` (bounded). `_InboundAttachmentState.sources`; top-up, hedge timer and bad-block handling in `messenger_controller.dart`. Own devices announce files with sync events `have` / `have_q`; capability `multiSourceTransferV1` (appended; `multiRouteBlocksV1` is about the sender's striping). Contacts' own devices: hook only. Files under 512 KiB use one source.
- Group parity: group files already use any authorized member device (GroupFileScheduler); `test/group_file_own_device_test.dart` keeps it so.
- Tests: `test/block_sources_test.dart`, `test/group_file_own_device_test.dart`, group "one file from several sources" in `test/messenger_controller_test.dart`. Sabotage-checked (see log).
- Review (opus, code only): HIGH x3 and MEDIUM M2/M3 fixed with tests (completion to the real sender, LAN blocks never blamed, quiet source skipped + no busy hedge timer, sender never dropped, revoked device stops serving). Open: M1 a compromised own device can serve blocks that pass AEAD (only the whole-file hash catches it; needs per-block hashes in the descriptor, a wire change); L1 no rate limit on `have_q` answers; L2 a failed hedge send frees the index of the still-running first request; L3 window per source multiplies the old window; L4 a hostile own device can flush the file index (bounded).
- Perf risk: up to 4 sources x window of requests per file; hedge timer is one timer per file, floor 1 s.
- Release note: "A file can now come from several of your devices at once: when another device of yours already has it, Conest fetches from both and checks every block."

### Part 2: relay blobs (done, except groups)
- Relay (`native/conest_relay/src/blobs.rs`, v2 sessions only): `blob_put` (token with scope bit 2, parts, SHA-256 checked at the end, per-account and total quota, up to 4 MiB, TTL up to 24 h, max 4 uploads under way), `blob_get` (hash is the capability, per-address bytes/minute), `blob_has`. Files + SQLite index + sweeper. Flags: `--blob-dir --blob-max-bytes (0 = off) --blob-ttl-hours --blob-account-bytes --blob-total-bytes --blob-get-bytes-per-minute`. Health policy lists `blobs`.
- Dart: `RelayClient.putBlob/getBlob/hasBlobs` (session only, never cleartext); sender `_leaveBlobs` after 20 s with no block asked, to up to 2 registered relays, only on an unmetered network and not on battery saver; wire kind `attachment_blobs`; capability `relayBlobAttachmentsV1`; receiver adds the relays (only ones it has configured and pinned) as `BlockSource.relayBlob`, blocks go through the same decrypt, journal and bad-block drop.
- Tests: Rust blobs::tests (12; CI run 41125130515 green; sabotage branch run 41127082291 failed 6 tests as intended, branch deleted). Dart group "relay blobs" (5 tests; sabotage checked).
- NOT done: group files via blobs ("upload once for all members": group files use the separate group_file pipeline), trigger for "slow" receivers (only "receiver has not started"), `blob_delete`, uploader-side `blob_has` skip.
- Review (opus, code only): no HIGH. Fixed: blobs need their own scope bit (L3), upload stops when the receiver started or the network turns metered (M4 part). Open: M1 SQLite lock held during file I/O and whole-blob hashing (move hashing/deleting outside the lock); M2 relay can serve as an anonymous file host (anyone with a hash can read; fix: read secret per blob); M3 one address can fill the store with 16 accounts a day (add per-address upload budget); M4 orphaned uploads when the receiver declines (needs blob_delete); M5 relay learns sender token <-> hashes and receiver IP (document); L1 orphan files after crashes never swept; L2 a retried part is refused; L5 failed hedged blob fetch frees an in-flight index; L7 announcement reveals sender's relay route keys; L8 part size vs a small `--max-line-bytes`; L9 blob bytes share the message budget; L10 blobs are on by default for open/invite/password registration relays (up to 1 GiB).
- Release note: "Relays can now hold encrypted file blocks for a while, so a file reaches a contact who was offline when you sent it (relay operators: see the new --blob-* options)."
- Device checks: real relay with registration, phone on cellular vs Wi-Fi (uploads must not start on metered), two own devices fetching one file.

## Progress log

- 2026-10-30 Part 1 code done on agent/m27-sources-blobs (commits 8ed96f4, 87d53ac, + format): `lib/src/transfer/block_sources.dart` (BlockSourceSet over RouteStriper, OwnDeviceFileIndex), `_InboundAttachmentState.sources`, top-up/hedge timer/bad-block drop in messenger_controller, sync events `have`/`have_q`, capability `multiSourceTransferV1` (appended; `multiRouteBlocksV1` is about the sender's striping, so a new one). Decision: sources are own devices only (contacts' devices left as a hook). Tests: test/block_sources_test.dart, test/group_file_own_device_test.dart, group "one file from several sources" in messenger_controller_test.dart. Sabotage checks done for: have->source, bad-block drop, source-membership check, have_q answer, chooser/window/hedge/timeout in BlockSourceSet, group scheduler removeProvider/updateProvider. Next: full suite under flock, push, debug.yml, opus review, handoff, then Part 2.
- Part 1 checks: full-suite rerun of messenger_controller_test: only failures were the known native Iroh one and "Iroh group history crosses partitions" (timed out once under load; passes alone twice on the branch and on base 20c79a1 -> flaky). Pushed branch; debug.yml run 41119024510 started. Opus review agent hit the rate limit; to be resumed.
- Part 2 started (uncommitted): native/conest_relay/src/blobs.rs (blob_put/get/has, index + files, sweeper, quotas, TTL, rate limit, Rust tests), hooks in config.rs/storage.rs/registration.rs/session.rs/main.rs. Not yet compiled (CI only); Dart side (relayBlob source, capability relayBlobAttachmentsV1, fake relay) not started.
- Part 1 opus review (code only): HIGH x3, MEDIUM x3, LOW x4. Fixed: H1 completion/progress/cancel go to the file's own sender (state.peerDeviceId) not the last-block device; H2 late sources get no new blocks while another works, hedge timer floor 1 s (no busy timer); H3 LAN blocks (no sender proof) are verified but never blamed; M2 non-primary source must still be an account device; M3 the sender is never dropped (rests). Unit tests + sabotage checks added in block_sources_test.dart. Open (noted for handoff): M1 (a hostile own device can poison via valid AEAD; only whole-file hash catches it, needs per-block hashes in the descriptor, wire change), L1 have_q rate, L2 failed-hedge removes index from requestedInFlight, L3 window x sources, L4 index flush. Debug.yml (before review fixes) run 41119024510 green.

## Resume here (maintainer, 2026-10-31)

Parts 1 and 2 are pushed (b13b02b). Before merging, a hardening round is still to do (its agent stopped on the weekly limit before changing anything; resets Nov 3, 10:00 MSK):
1. a per-blob read secret (sender-chosen, stored hashed, constant-time compare, carried in the end-to-end encrypted attachment_blobs; wrong secret = not found);
2. blobs OFF by default (operator enables with --blob-max-bytes > 0; installer asks, default no);
3. a per-address storage cap, counting accounts created per address;
4. hashing and file I/O outside the global SQLite lock;
5. blob_delete (owner token + hash); the sender deletes on decline or completion by another route;
6. (if small) a slow-receiver trigger (no block fetched for 60 s).
Each with tests and sabotage checks (Rust via a throwaway CI branch), then a full suite, debug.yml, and an Opus check before merge.

### Handoff: blob hardening (2026-10-31)
Branch agent/m27-sources-blobs; commits b4691b5 (all six items), fb394c0 (relay test fixes + slow-receiver test), merge 79b0548 (origin/feature/matrix-client; one conflict in `_topUpInboundWindow`, kept both the noFileRoute check and the source loop), 30815bf (blob timer cancelled on dispose; tests restore the network before cancel/completion).
1. Read secret: sender picks a random 256-bit secret per file; `blob_put` (first part) stores only its SHA-256; `blob_get`/`blob_has` need `secret`, compared in constant time over all holders; wrong/missing/short secret = "no such blob" (identical error). The secret travels in the end-to-end encrypted `attachment_blobs` (`BlobAnnouncement.readSecret`, required on parse). Blob key is now (hash, account), so another account cannot learn that a hash exists.
2. Blobs off by default (`blob_max_bytes` default 0); `--blob-max-bytes` enables; installer asks (default no) / `--blobs`; RELAY.md section added.
3. Per-address cap `--blob-address-bytes` (default 128 MiB) over all accounts registered from one address (table `blob_account_groups`, filled in `register`).
4. File writes, hashing (streamed) and reads outside the SQLite lock; per-upload busy guard replaces the lock for ordering.
5. `blob_delete` (owner token + hash; relay, `RelayClient.deleteBlob`); sender deletes on receiver cancel/decline, completion, local cancel/delete, and when the announcement was never delivered.
6. Slow-receiver trigger: one timer per file; uploads also when a started receiver fetched no block for 60 s (`blobSlowAfter`), same energy/metered rules.
Tests: Rust blobs::tests (secret, delete, address cap, busy, off-by-default, plus updated old ones) and registration test; Dart group "relay blobs" now 8 tests (secret in announcement, decline, completion, slow receiver, bounds). CI Rust run 41190255564 green.
Sabotage: Rust branch (deleted) run 41190280116 failed 6 tests as intended (secret compare, default on, address cap, busy guard, delete, registration group). Dart: wrong read secret, no secret in parse, no delete on decline, no delete on completion, and no slow trigger each fail their tests.
Full suite: only the known native Iroh failure. Analyze 28. debug.yml run 41196257064.
Not done / notes: migrating an existing blobs table (old schema, primary key hash) is not handled (blobs shipped only in nightlies, off by default now; delete the `blobs`/`blob_parts` tables on upgrade if a relay already ran them). A sender whose relay is unreachable at delete time relies on the 24 h TTL. Release note: "Relay operators: file blobs are now off by default (--blob-max-bytes), readable only with a per-file secret, and limited per address."

### Handoff: blob hardening 2 (review fixes, 2026-10-31)
Commit dc962fa on agent/m27-sources-blobs (pushed). Rust CI run 41198950707 green; debug.yml run 41199891055 green; full suite: only the known native Iroh failure; analyze 28.
- M1 file host: new `served` column per blob; once served >= factor x size (`--blob-serve-factor`, default 4, 0 = off) the blob answers "no such blob" (also in `blob_has`). Default `--blob-get-bytes-per-minute` lowered 64 -> 32 MiB.
- M2 restart: (a) read secret = HMAC-SHA256(file key, "conest-blob-read-secret|<attachmentId>"), so re-uploads keep it; (b) relay never overwrites a held blob's secret; (c) receiver accepts a later announcement from the same sender (relays and secret replaced).
- L1 migration: old `blobs` without `secret_hash` is dropped (with `blob_parts`); `served` added if missing; at start files named like ours (`<hash>...blob|part`) with no index row are removed (other files left alone, in case --blob-dir is shared).
- L2 address cap: peer address passed into `blob_put`, group filed on first upload (INSERT OR IGNORE); own earlier attempt of the same (hash, account) excluded from the sums. RELAY.md says "address" = registration address and that CGNAT/proxy/hidden-service users share one budget.
- L3 locking: sweeper and `blob_delete` delete rows under the lock, unlink after it, and hold the per-upload busy guard (skip busy keys), closing the rename/INSERT window.
- L4 indexes on blobs(account) and blob_parts(account). L5 `blob_delete` takes `hashes[]` (<= 64); `RelayClient.deleteBlobs`; sender sends one request per 64 blocks. L6 timer re-arms when uploads are not allowed (metered, saver) and when a leave attempt left nothing; still one timer per file.
Tests: Rust `a_blob_is_served_only_a_few_times_its_size`, `an_old_layout_is_dropped_and_stray_files_are_removed_at_start`, `an_account_without_a_group_is_filed...`, `deleting_takes_many_hashes_and_the_sweeper_leaves_busy_uploads`, held-blob secret check in the dedupe test. Dart (group "relay blobs", now 11): sender restart keeps secret and file arrives from blobs alone, later announcement replaces, metered then unmetered, batched delete.
Sabotage: Rust branch (deleted) run 41199559108: 6 tests failed as intended (serve factor, secret overwrite on held, startup cleanup/migration, group filing, restart double count, busy guard / delete limit). Dart: derived secret, receiver replacement, batch size, and re-arm each fail their test. Indexes and unlink-after-lock are not observable in tests (reviewed by reading only).
Left open (as the reviewer listed): delete after a throwing `_deliverToContact`; deletes after a sender restart rely on the 24 h TTL (`_leftBlobs` is in memory); the slow trigger can race the stall timer; a mid-transfer upload resends early blocks.
Note: the session's primary directory switched to agent-m25 mid-task; all work was done by absolute path in agent-m27 only.
Draft release note (relay operators): "File blobs stay off unless you set --blob-max-bytes. A blob is readable only with a secret the sender shares with the receiver, stops being served after a few times its size (--blob-serve-factor), and counts toward a per-address budget (--blob-address-bytes). Older blob data is dropped at the first start of this version."

### Handoff: blob hardening 3 (second review, 2026-10-31)
Branch agent/m27-sources-blobs, head c1f4bfe (code in 1fb8509, 2b6d99a, 27218ca). Rust CI 41202451870 green (2b6d99a; later commits are Dart-only). Debug run 41204227739 green on 27218ca; a new run 41236594910 was started on c1f4bfe (a test-timeout change only). Full suite: only the known native Iroh failure. Analyze 28.
1. `blob_delete` skips busy hashes and reports them (`busy: [...]`), always unlinks what it deleted; Dart `deleteBlobs` returns the busy set, the rest of the batches go on, and busy ones are asked once more after `blobSlowAfter`.
2. `blob_get`: cap check, rate check and `served` increment run under one DB lock (`UPDATE ... AND served < size*factor`, exactly one row).
3. Default `--blob-serve-factor` 8; RELAY.md updated.
4. Blob dir owner marker `.conest-relay-owner` (relay identity); a different relay's marker makes start-up fail (`try_new` returns Err); RELAY.md says so.
5. Slow-receiver/leave timer: nothing is armed without a usable relay token; metered, battery saver and paused files wait in `_blobWaiters` and are woken by connectivity change and resume (no timer); failed attempts back off (doubling, 5 tries). Battery-saver changes have no event in EnergyPolicy, so they are only picked up at the next connectivity change or resume. Not done: uploading only the not-yet-sent blocks after an aborted mid-transfer upload (backoff used instead).
Tests: Rust `a_busy_hash_does_not_stop_the_rest_of_a_batch_delete`, `concurrent_reads_cannot_overshoot_the_serve_cap`, `the_default_serve_factor_leaves_room_for_retries`, `a_blob_directory_belongs_to_one_relay`. Dart: no timer while metered then upload on the switch to wifi, no timer without a registered relay, busy blob retried (fake busy for each relay's first ask).
Sabotage: Rust throwaway branch run 41203745074 (deleted) failed the targeted tests (busy batch, serve cap/default factor, owner marker; the removed SQL guard also broke unrelated reads, so some failures are collateral). The atomicity itself (one lock scope) is not separately provable by a test. Dart: parking changed to a timer, token check removed, and the busy retry disabled each fail their tests. Note: an earlier first attempt at the Rust sabotage did not compile (my mistake), redone.
Test fix: the busy-retry test first used a relay that reported busy only once; with two relays that was vacuous, now it is per relay. The tampered-blob test's wait for the relay source was raised from 20 s to 45 s after one failure in a loaded full run (passes alone 3/3).
Left as noted by the reviewer: the HMAC (read secret) and AEAD use the same file key with different inputs (changing it would be a wire change).
