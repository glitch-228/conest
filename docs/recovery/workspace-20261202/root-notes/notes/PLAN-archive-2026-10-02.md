# Archived PLAN.md (2026-10-02)

Verbatim copy of PLAN.md before it was compacted on 2026-10-02 (after stable
v0.3.10 and nightly v0.3.11-nightly.20261002.1). Milestone detail, evidence
logs and release records live here; PLAN.md keeps only current state.
Older plans: notes/PLAN.md.old, notes/PLAN160426upgrade.md, notes/PLAN.md.

---

# Conest implementation roadmap

Approved 2026-09-09; compacted 2026-09-22; revised 2026-10-02 (after the
v0.3.10 stable cut; initial goals and roadmap A–H added). References: README.md, RELEASE_NOTES.md,
NIGHTLY_RELEASE_NOTES.md. Stable `v0.3.10` is tagged at `a08312b` (head of `main`); nightly
`v0.3.11-nightly.20261002.1` is tagged at `b713e7c` (head of
`debug/m4-midimplementation-20260915`). PLAN.md
is local/ignored by request and is not pushed.

## Status

M1–M5 remain **done — not battle-tested**. M6–M10 are active. Future work remains
planning only.

> **Merged 2026-10-02:** the 2026-09-24/28 repair batch is merged into the
> debug branch (`c539eca`). The repair branch is deleted. Items marked
> *(merged `c539eca`)* came from it. Integration choices:
> - media_kit playback kept and the mpv helper dropped;
> - the inline composer embeds the slider preview player;
> - the in-app calls preference defaults to on, under the build flag;
> - double-tap reply/edit restored.

| Milestone | Implemented scope | Status | What's left |
| --- | --- | --- | --- |
| M1 — Transport reliability | Relay retirement, authenticated contact/group transport, receipts and route recovery | 97% — durable pairing state, retry/cancel and removal tombstones merged (`c539eca`); pairing tests updated for queue-until-accepted | Physically verify cold-start QR/Beam approval, rejection, retry/restart, queued-message release, cancellation/removal races and receipts over isolated Iroh |
| M2 — Group synchronization | Signed durable history, partition catch-up, admission policy and mutations | 99% — done, not battle-tested | Four-device partition/convergence qualification |
| M3 — Group files | Verified multi-provider transfers, LAN/Iroh bridge, receive/sharing controls and resume | 99% — done, not battle-tested; cancel/clear-all transfers added (`5875c69`) | Provider failure/restart/route and size-boundary matrix |
| M4 — Telegram-style client | Courier default, adaptive navigation, search and everyday chat interactions | 98% — tap opens actions, long-press selects, double-tap replies/edits; inline voice composer | Physically verify actions, media exceptions, selection and compact layouts; compare with Telegram references |
| M5 — Performance groundwork | Worker recovery, bounded transfers, reduced persistence/rebuild work and diagnostics | 99% — done, not battle-tested; performance/battery targets unverified | Profile manual vs automatic transfers and measure UI/power |
| M6 — Chat folders | Encrypted local folders, folder tabs, membership editing and folder-scoped search | 99% — persistence regression passes in every current debug run | Compare mobile/desktop folder, archive and search behavior with Telegram references. Automatic filters and cross-device folders remain deferred |
| M7 — Scheduled messages | Durable UTC outbox, staged direct/group files, edit/reschedule/cancel/send-now and retry-safe dispatch | 99% — revocation (direct contact + group membership) and staged-copy cancel covered (`63a9d8c`) | Android overdue wake/Doze and process restarts; attachment crash-handoff case |
| M8 — Group polls | Signed poll events, voter identity, retract/change, close checkpoints and deterministic projection | 98% — reordered/duplicated carriage and restart convergence covered (`63a9d8c`) | Mixed-version history, removal/admission combined with partitions; isolated devices |
| M9 — Voice messages | Ogg/Opus recording, destination-bound preview/send/delete, playback and attachment metadata | 98% — inline composer with recording states and slider preview; media_kit playback reports errors | Android → Linux and Windows physical checks; interruption recovery, device loss, direct/group transfer integrity |
| M10 — Direct voice calls | Authenticated signaling, encrypted Iroh datagrams, replay filtering, native Opus, AEC3 and sound cues | 98% — call overlay/return bar and calls preference merged; late media-open leak fixed (`63a9d8c`); nightly-only | Android/Windows physical calls; LAN/direct/relay fallback, handoff, packet loss, echo, latency, CPU and battery |
| M11 — Forward secrecy | vodozemac Olm sessions per device pair (keyed by device id + static key); v3 envelopes; bulk epoch keys for group files; per-call media keys; plaintext control outbox; capability re-advertisement | 97% — shipped in `v0.3.11-nightly.20261002.1` (`b713e7c`, nightly/debug only); independent review fixed; headless suite + debug run `37031303037` green | Physical qualification (checklist); scheduled fallback-key rotation; enable in stable after qualification |

Percentages are rough estimates of implemented core scope and crucial verified
regressions, not measured test coverage. Calls are enabled only in nightly and
debug builds (`CONEST_EXPERIMENTAL_VOICE_CALLS`); stable keeps them off.

## Evidence (latest)

- **Green debug runs** on the development branch, all jobs passing (debug-build
  cadence check, focused Flutter verification, native audio/AEC3/recording
  tests, Linux group-transport qualification, Android APK, Linux and Windows
  bundles):
  - `36913826997` (`8675033`, review fixes)
  - `36991757221` (`039c3ca`, Iroh relay contact add)
  - `36997731828` (`3a93af6`, call sound cues).
  The latest run passed 47 + 49 + 13 + 35 (2 skipped) Flutter tests, native
  cargo suites, and 8 Linux qualification tests.
- **Nightlies:**
  - `v0.3.10-nightly.20261001.1` at `12f2ba4` (release run `36916364915`)
  - `v0.3.10-nightly.20261002.1` at `231a978` (release run `36993723251`)
  - Older: `20260924.1`, `20260922.1/.2`, `20260916.1`.
- **Physical, Linux only (2026-10-02):** a release build was checked end to end
  against a headless second peer, using an isolated data directory and
  passphrase unlock. Recording and sending, playing a received voice message,
  outgoing and incoming calls, output selection, mute and hang-up all worked.
  Call sound cues were recorded per PipeWire stream and analysed for frequency
  and pattern; the user confirmed they play correctly.
- **Physical, older:** the user reported debug #17 passing the full direct-LAN
  file matrix. Iroh needed one retry after leaving LAN and timed out at
  100 MiB; smaller tested sizes passed. Later recovery fixes still need device
  retesting.
- **Not yet physically tested:**
  - anything on Android: calls, sound cues, the ring channel, background
    service, recording → Linux playback
  - anything on Windows
  - multi-device partitions, the file-provider matrix, performance and battery.
- Successful CI does not establish device results. Builds go through GitHub
  workflows (`gh workflow run debug.yml --ref <branch>`), not local
  `flutter build`.

## Work since the 2026-09-28 revision (on debug)

- `5875c69`: cancel and clear-all transfers action.
- `fa8400a`: WebRTC AEC3 replaces the 128-tap NLMS echo filter on desktop.
  Android keeps the platform echo canceller.
- `8675033`: review fixes in calls, groups and capabilities:
  - muted calls send silence;
  - unknown advertised features no longer drop contact profile/route updates;
  - legacy removals and pre-capability polls are handled;
  - a scheduled group file with a caption sends to older builds as file + text.
- `b384e2f`: desktop voice recording fixes (background startup failure), a fix
  for the non-English-locale playback crash, media_kit playback, and desktop
  call audio fixes.
- `df5ed9d`:
  - action errors appear as notices in the Courier and Garrison shells;
  - voice preview gains position and volume sliders;
  - calls are enabled in nightly builds.
- `039c3ca`: contact add over the public Iroh relays (opt-in live test) and
  direct Iroh with LAN and relays disabled.
- `3a93af6`: call sound cues:
  - synthesized WAVs, a pure transition function, a serialized player;
  - Android uses the ringtone usage for incoming calls and the signalling usage
    for other cues;
  - the silent, vibrating `conest_calls_v2` notification channel replaces
    `conest_calls`.

## Delivery rules

- Work in larger core-feature batches. Run the crucial authorization,
  integrity, recovery and affected integration checks.
- **Testing split (set 2026-10-02):** I test only what runs headless (unit,
  widget, controller and native-loopback tests; GitHub workflows). All physical
  and GUI testing is left to users. Every item that needs it goes into
  "Needs physical/GUI testing" below.
- **Cadence:** dispatch the debug workflow at every half-milestone; cut a
  nightly at every finished milestone. No local builds.
- Use reviewable commits. Push from a clean worktree.

## Release record — v0.3.11-nightly.20261002.1 (2026-10-02)

- M11 forward secrecy (phase B): commits on `feature/forward-secrecy`,
  fast-forwarded into the debug branch at `b713e7c`; branch deleted.
- Debug runs: quick `37021105378` (M11-Q1), half `37022975095`, complete
  `37031303037` — all green. Release run `37033337892` published 12 assets
  with a signed manifest (prerelease).
- An independent review found 11 issues; 10 fixed, directory fsync
  documented as a limit (`notes/FORWARD-SECRECY.md`).
- Not physically tested; see "Needs physical/GUI testing".

## Release record — v0.3.10 stable (2026-10-02)

- Merge `c539eca`:
  - the full controller suite exposed 21 failures that the repair branch's
    CI subset had hidden;
  - fixed a real double-tap regression and a pairing-reply timestamp that
    used the wall clock instead of the injected clock;
  - other tests were updated for queue-until-accepted pairing.
- `63a9d8c`:
  - closes media that finishes opening after its call ended (a held-microphone
    leak);
  - adds the M7/M8/M10 gap tests and puts them, plus the pairing, double-tap,
    routing and heartbeat tests, into the debug workflow.
- Local runs:
  - unit batch: 114 passed;
  - full `messenger_controller_test`: all passing after fixes;
  - new tests: stable over three runs.
- Debug run `37005005524` (`a08312b`) passed every job. `main` was
  fast-forwarded to `a08312b`, and tag `v0.3.10` started release run
  `37007158969`. Stable builds compile calls out.
- Not physically tested: the merged pairing flow, call overlay and composer on
  devices; anything on Android or Windows.

## Needs physical/GUI testing (users)

Tick and date items as testers report. Add new items at every checkpoint.

- [ ] Pairing between two devices: request, accept, decline, retry, cancel;
      messages queued until acceptance are then delivered (v0.3.10).
- [ ] Contact removal while a pairing or scheduled send is in flight.
- [ ] Tap opens the action menu, long-press selects, double-tap replies/edits
      (Android + desktop).
- [ ] Inline voice composer: record, pause, preview sliders, send, delete.
- [ ] Voice message Android → Linux and → Windows playback.
- [ ] Calls (nightly) on Android: LAN and Iroh relay, background service,
      Activity teardown, ring under silent mode, `conest_calls_v2` vibration.
- [ ] Call overlay and return bar; calls preference switch; sound cues.
- [ ] Windows: recording, media_kit playback, sound cues, call output switch.
- [ ] Forward secrecy (nightly): two devices updating from 0.3.10 nightly keep
      chatting; afterwards messages travel as v3 (debug log: no "Rejected
      static-key traffic"/repeated "offering a new session" lines).
- [ ] Forward secrecy: one device on nightly, one on stable v0.3.10 — messages,
      files and calls still work (static-key fallback).
- [ ] Forward secrecy: a call between two nightly devices connects with audio
      both ways (per-call media key); a group file between nightly devices
      downloads (bulk epoch key).
- [ ] Forward secrecy: reinstall or clear app data on one nightly device and
      re-add the contact — conversation recovers without manual steps.
- [ ] Four-device partition convergence; file-provider matrix; performance and
      battery (see "Remaining qualification").

## Initial goals ledger (scanned 2026-10-02)

Sources: `notes/PLAN.md.old` (2026-04-16, first roadmap),
`notes/PLAN160426upgrade.md`, `notes/PLAN.md` (May roadmap), README, code.

**North star:** connect without our own servers while staying as easy as
WhatsApp/Telegram/Discord. Prefer cheap existing networks (Iroh, Matrix,
Reticulum, Tor/I2P/Yggdrasil-style censorship-resistant networks) over running
Conest infrastructure.

- **Done:**
  - v0.1: 1:1 encrypted text, QR + codephrase pairing, LAN first with relay
    fallback, offline queue, safety numbers, tray / Android foreground service,
    separate `accountId` and device id.
  - v0.2: groups up to 16 with pairwise fanout, roles, signed durable history.
  - v0.3: standalone relay, quotas, signed lists, supervisor with signed
    self-update and rollback.
  - LAN lobby (`ConversationKind.lanLobby`), hotspot host/client LAN.
  - v0.6 files, well beyond the plan: resumable 2 GiB transfers, group swarm,
    Beam optical transfer.
  - Voice messages; voice calls (nightly only).
- **Deviations from the first plan:**
  - No forward secrecy: `crypto_service.dart` `sessionKeyFor` derives one static
    X25519 + HKDF key per contact. The plan required X3DH + Double Ratchet.
  - The vault is an encrypted JSON snapshot, not encrypted SQLite.
  - Calls shipped before multi-device.
- **Not started:** multi-device (v0.5), channels (v0.7), encrypted
  backup/restore (only a local `.bak` exists), video calls, web client, group
  governance. Reticulum, Delta Chat and LocalSend exist only as reserved
  `TransportKind` slots; Tor/I2P/Yggdrasil and Matrix are absent.
- **Deferred "if the app becomes popular":** Conest's own relay network —
  federation/mesh, WebSocket push, VLESS/REALITY-style obfuscated relay
  transports.

## Roadmap (recommended order, set 2026-10-02)

Ordered by dependency, not strictly by ease. Each phase has a half-milestone
debug run and a finishing nightly.

- **A. Close-out:** users work through "Needs physical/GUI testing"; calls move
  to stable once Android/Windows calls pass. I keep the remaining headless gaps
  (M7 crash-handoff, M8 mixed-version) moving.
- **B. Forward secrecy — before wider use.** Design: `notes/FORWARD-SECRECY.md` (vodozemac Olm, approved 2026-10-02). Done 2026-10-02 and shipped in `v0.3.11-nightly.20261002.1`; awaiting physical qualification before stable. Per-device
  X3DH-style prekeys + Double Ratchet for direct chats; sender keys for groups;
  out-of-order and multi-route delivery; offline queues; attachment key
  wrapping; mixed-version fallback. Write it in pure Dart
  (`package:cryptography`) so the web client reuses it, and key it per device
  so multi-device is additive.
- **C. Encrypted backup/restore.** Passphrase-encrypted export of the vault and
  managed files. A restore re-keys as a new device instead of cloning ratchet
  state.
- **D. Web guest client — near goal.** Opened just by visiting a site/IP that
  hosts a relay. All data lives in the browser (IndexedDB) and clears with site
  data, except downloaded files. Most features available, like Telegram or
  Discord web. Steps: feasibility spike (Flutter web build with native code
  stubbed; Iroh WASM over relays) → `dart:io`/FFI behind interfaces → guest
  identity and quotas → static bundle served beside an iroh-relay. Security:
  strict CSP, never upload a native device's private identity.
- **E. Existing censorship-resistant networks.** Spike document ranking Tor
  (Arti, embeddable Rust), Yggdrasil (Go mobile library), Matrix as an envelope
  carrier on public homeservers (matrix-rust-sdk), Reticulum (no mature Rust
  stack; Python is hard on Android) and I2P by embeddability, mobile cost and
  privacy. Then ship the first route behind the existing route abstraction.
- **F. Channels/broadcast.** Reuse signed group history with a publish-only
  role; sender keys or swarm carriage beyond the 16-member pairwise limit.
- **G. Multi-device identity.** Enrollment, revocation and encrypted history
  sync, building on B, C and D's device authorization.
- **H. Video calls.** Camera capture on all three platforms (reuse Beam camera
  plumbing), VP8/H.264, bandwidth adaptation over Iroh datagrams; after calls
  are qualified.
- **In parallel:** the Signature reskin (`notes/REDESIGN.md`) when `main.dart`
  churn is low.

## Housekeeping

- Done 2026-10-02:
  - the main checkout was reset to origin; its old uncommitted changes are in
    stash `conest-pre-sync-20261002` (`f3616923`);
  - removed stale worktrees and 13 merged `worktree-agent-*` branches;
  - deleted the merged remote repair branch.
- Kept, each with unmerged commits:
  - `feature/first-launch-storage-ghost` (its feature already exists on
    debug);
  - `design-rework`;
  - `design-rework-ui`.

## M1 — Transport reliability (95%)

- Retired bundled Conest relays, bootstrap/refresh paths and stale health state
  through idempotent migration. Explicitly configured/imported routes, the local
  LAN service and Iroh discovery/relay fallback are preserved. Stale
  advertisements and signed default manifests cannot silently reinstate retired
  endpoints.
- Signed group identities, pinned Iroh endpoints and capabilities authorize
  group-only peers without granting private-message permission. Contact
  approval/rejection, presence, queued sends and recipient-acknowledged delivery
  are preserved. Unknown advertised features no longer discard profile/route
  updates (`8675033`).
- Signed QR, pasted and Beam invites support contact pairing. Codephrase-only
  discovery still requires LAN or a shared configured Conest relay.
- Contact add is verified over direct Iroh with LAN and relays disabled, and
  over the public Iroh relays alone (opt-in live test, `039c3ca`).
- *(merged `c539eca`)* Contact import persists a durable request state before the
  network exchange; incoming acceptance/rejection is correlated and
  authenticated. Messages and files stay queued until approval, retry the same
  request after route changes, and stay blocked after decline/cancel. Removal
  tombstones stop a late approval from recreating a removed contact. The
  pairing status banner, retry-now and cancel are included. Debug currently has
  the older pending-request flow (`PendingContactRequest`).
- Simulated group-only direct/fallback Iroh, loopback LAN, native direct Iroh and
  a separate signed custom relay have automated coverage. None of these
  substitutes for physical cross-network fallback qualification.

## M2 — Group synchronization (99%, done — not battle-tested)

- Versioned author-signed events preserve original authorship through carriers.
  Author sequences, predecessor references and Lamport ordering deduplicate and
  order events independently of arrival order and wall-clock differences.
- Authenticated membership history validates older events and detects
  conflicting membership heads. The owner must resolve a conflict before
  disputed access is extended. Known removals stop service; disconnected peers
  learn of removals only on contact.
- Bounded inventory/range exchanges and durable cursors resume on startup,
  reconnect or chat opening. Any authorized holder can carry retained history.
- Encrypted append-only worker journal has rebuildable indexes, paginated reads,
  torn-tail recovery and bounded vault projections. Retain legacy history; only
  original authors may sign their outgoing legacy messages. A legacy removal
  without a checkpoint is bounded by the owner signing the removed member's
  last valid message (`8675033`).
- Owner-controlled history defaults to all retained history; since-admission
  uses event checkpoints. Changes affect future admissions, cannot retract prior
  disclosures, and preserve local removal until explicit re-admission.
- Replies, edits, deletions, reactions, attachment manifests and receipts travel
  with history. Persist tombstones, validate mutation authorship and retain
  messages after cache eviction. Preserve IDs, roles, 16-member cap and supported
  legacy text; negotiate capabilities and show upgrade requirements.

## M3 — Group files (99%, done — not battle-tested)

- Shared direct/group staging. Author-signed manifests carry whole-file hashes
  and hashes for each 4 MiB block. Serving providers remain distinct from
  authors.
- The authenticated LAN/Iroh binary bridge handles partial/complete provider
  announcements, LAN preference, scarce-piece selection and replacement of
  stalled providers. Each download is bounded to 3 providers, 4 outstanding
  blocks and 16 MiB of queued payload; messaging/control traffic gets priority.
- Verify before storage, acknowledgment and onward sharing; verify final files.
  Count unique verified bytes, persist ranges/preferences, resume after restart
  or provider return, and keep metadata while waiting or after cache eviction.
- Controls: Download, Pause, Resume, Stop sharing, Open, and Cancel /
  Clear all (`5875c69`). Availability is withdrawn when sharing stops or the
  cache is evicted. Group/history permission is rechecked around I/O.
- LAN auto-downloads remain subject to storage checks. Online auto-downloads are
  strictly below 15 MiB; larger files require explicit acceptance. Automatic LAN
  downloads do not become implicitly accepted when falling back online.
- Retain the 10% free-space reserve and its override, the default optional
  100 MiB Iroh cap, the 2 GiB ceiling and custom-relay restrictions. Acceptance
  never overrides route limits, and policy is rechecked on route changes. No
  provider means waiting, not loss.
- Inspiration: https://git.private.coffee/PrivateCoffee/transfer.coffee — piece
  availability/sharing concept, with discovery confined to authenticated groups.

## M4 — Telegram-style client (96%)

- Courier is the default once for existing installations, keeping colors,
  brightness, older layouts and later preferences.
  - Mobile: adaptive list, drawer and new-chat; full-screen conversations;
    profiles, settings and attachment sheets.
  - Desktop: resizable persisted sidebar, chat/details, shortcuts, menus, drop
    and paste.
- Headers, bubbles, avatars, timestamps, day separators, composers, selection
  and actions are consistent across direct/group chat, onboarding, invitations,
  contact requests, media, transfers and settings. Diagnostics live in details.
- Functional conversation/message and retained group-history search, highlighted
  results, navigation to matches and scroll preservation during older-page loads.
- Local encrypted drafts; pin, mute and archive.
- Swipe reply, selection, copy/forward, edits/deletes and reactions. Forwarding
  creates a new authored message or file. Direct reactions defer controls that
  arrive before their message and persist change clocks to reject stale
  toggles; group reactions rebuild from signed history.
- Errors from user actions (recording, calling, etc.) appear as notices in the
  Courier and Garrison shells, not only the Signature sidebar (`df5ed9d`).
- *(merged `c539eca`)* A message tap opens the shared action menu, a long-press
  selects, and an attachment long-press delegates to its parent message.
  Secondary-click opens the menu on desktop. The menu keeps save, copy, path,
  offline-cache, forward, cancel and retry. The merge restored
  double-tap reply/edit, which the repair branch had removed.
- Telegram Android/Desktop reference versions and screenshot comparison remain
  unrecorded; **exact visual parity is not established**.

## M5 — Performance groundwork (99%, done — not battle-tested)

- Off-UI crypto/file/history work, bounded queues, prioritized control traffic,
  reduced persistence/rebuild work and recoverable transfer workers. A slow
  voice frame no longer stalls transfers or messages during a call.
- Wider LAN connection setup window; Iroh range and endpoint-discovery retries,
  fresh catch-up correlation after route changes and returning-provider probes.
- Debug snapshots expose verified bytes, speed, route and build/raster frame
  timing, including frames over 100 ms, without new vault writes per sample.
- Native Iroh cancellation still joins tracked sends without a native abort.
  Throughput, responsiveness and battery improvements require measurement;
  instrumentation and automated tests do not establish those outcomes.

## M6 — Chat folders (99%)

- Encrypted local folder definitions persist names, order and conversation IDs.
  Create, rename, reorder, delete and membership editing work through
  controller APIs and Courier folder chips. Removing a folder keeps its chats.
- Folder selection filters the conversation list and existing search; the UI
  offers an explicit "Search all chats" action. "All chats" and the archive
  remain separate. The archive predicate applies during search in both views;
  the archive header no longer overflows at 352 px (`3b5bd57`).
- **Verified:** the focused folder test runs in every current debug run. It
  creates, renames, edits membership, reloads the vault, deletes the folder and
  confirms the conversation preference remains.
- **Remaining:** compare folder tabs, archive and "Search all" on mobile and
  desktop against Telegram references. Automatic filters and cross-device
  folders remain deferred.

## M7 — Scheduled messages (98%)

- Durable UTC scheduled text and files store destination, body/caption, due
  instant, state and failure reason. The scheduled list offers edit,
  reschedule, send-now and cancel. Direct and group attachments are copied into
  app-owned storage before confirmation. They are cleaned up only after
  cancellation or normal delivery hand-off.
- Startup and foreground dispatch:
  - sends overdue items;
  - rechecks authorization and group membership;
  - records actionable blocked states;
  - reuses stable outgoing identities.
- Group attachment dispatch uses an idempotent signed operation ID, so a crash
  between event publication and schedule commit is safe. Scheduled group-file
  captions travel in a version-2 signed manifest. Older builds receive the
  caption as a separate message (`8675033`).
- Returning to the foreground immediately pumps overdue items. Per-item
  dispatch locks make a simultaneous timer callback safe.
- With Android's optional background runtime enabled, an OS wake alarm notifies
  the running Flutter engine of the next due item. Delivery is not guaranteed
  while the app is stopped.
- **Verified:** `8360261` rereads the stored payload and the current due/waiting
  state before automatic dispatch. `scheduled messages recheck rescheduling
  during a due batch` and the recovery/authorization cases pass in every
  current debug run.
- **Remaining:**
  - coverage for approved-then-revoked direct/group authorization, staged-copy
    cancellation and the attachment crash hand-off;
  - physical Android overdue/wake/Doze checks.

## M8 — Group polls (97%)

- Poll definitions, authenticated voter changes and closure are carried as
  fields on existing signed group message events, keeping the old event kinds.
  Questions and options are immutable; options are bounded to 2–10.
- The local projection deterministically keeps the newest signed vote per
  member while a poll is open. It supports single and multiple choice, voter
  identities and retraction.
- The creator signs a close checkpoint. The closed projection resolves exactly
  the signed event IDs in that checkpoint and shows newer or unlisted votes as
  unconfirmed. An empty checkpoint confirms no votes.
- Malformed, oversized, duplicate and invalid-index votes are rejected, and
  single-choice is enforced at both send and apply. A reused poll ID with
  different contents is rejected. Unsupported projections disable controls.
  Legacy clients get readable fallback text. Polls created before members
  exchanged feature support are votable again (`8675033`).
- Low-level carriage still accepts a late signed vote so it can be shown as
  unconfirmed; the user-facing vote action rejects closed polls. Do not freeze
  the tally at receipt time or discard such events as malformed.
- **Verified:** after the simulator fix (bidirectional disconnect, explicit
  predecessor sync), `Iroh group history signed polls and scheduled file
  captions converge` passes in both the verify and Linux qualification jobs of
  every current debug run.
- **Remaining:** restart, duplicate/reordered carriage, admission/removal and
  mixed-version history; isolated physical devices. Partition convergence is
  not fully qualified yet.

## M9 — Voice messages (98%)

- Ogg/Opus capture asks for microphone permission only when recording starts.
  It uses a private app-owned path and limits recordings to ten minutes; an
  interrupted capture is kept as an unsent preview.
- Send/delete and direct/group hand-off use the normal verified attachment
  paths. Authenticated metadata carries a bounded duration and waveform.
- Previews are bound to their originating conversation. Leaving the chat or
  accepting a call stops capture into a recoverable preview.
- Linux and Windows capture through bounded CPAL queues and encode 20 ms mono
  Opus frames off the device callback. The Ogg mux writes pre-skip, the final
  granule, EOS and CRC. Android uses the platform Opus recorder. Recordings keep
  their last moment of audio and report a valid length.
- Desktop recording now starts correctly; it previously failed in the
  background (`b384e2f`). Desktop playback uses media_kit. The crash when
  playing on a non-English locale is fixed.
- The preview has position and volume sliders; the volume also applies to
  played messages (`df5ed9d`).
- Composer controls: hold to record, slide left to discard, slide up to lock,
  release to finish, and accessible click-to-toggle on desktop.
- Startup, stop, interruption, cancel and disposal are serialized and
  regression-tested (`d09070f`, `8360261`).
- *(merged `c539eca`)* Visible recording startup, timer, waveform, locked/stop,
  preview and send/error states in `_VoiceComposerPanel`; playback errors no
  longer destroy an unsent preview. The repair branch also had an mpv helper
  process, now superseded by media_kit — do not merge it.
- **Physical:** Linux recording, sending and playback were checked against a
  second peer on 2026-10-02.
- **Remaining:** Android → Linux playback, Windows, interruption recovery,
  device loss, seek/speed and direct/group transfer integrity on devices.

## M10 — Direct voice calls (97%)

- Signaling and setup:
  - versioned signaling with one-call-per-device arbitration, expiry,
    accept/reject, cancel/hangup, mute, reconnect timeout and cleanup;
  - pairwise-encrypted control envelopes, approved contacts only;
  - simultaneous-call arbitration replaces only an outgoing ringing call;
  - incoming acceptance and outgoing setup share a 15-second deadline;
  - terminal states are entered before asynchronous teardown, so late
    permission, media, mute or routing completions cannot revive a call.
- Media transport: bounded authenticated datagrams over Iroh, bound to call
  IDs, with replay/stale-frame rejection and route policy. Audio bypasses the
  message polling queue. Native datagram sends use pooled connections and a
  deduplicated background dial.
- Audio pipeline:
  - Linux and Windows use bounded CPAL capture/playback with 20 ms Opus
    workers;
  - Android uses `AudioRecord`/`AudioTrack` owned by the foreground service,
    via JNI to the same codec queues;
  - an adaptive jitter buffer (20–100 ms) and bitrate step-down under queue
    pressure;
  - Android audio-focus handling.
- **Echo:** desktop uses WebRTC AEC3 (`fa8400a`), which estimates the delay
  itself and keeps double-talk. Android uses the platform echo canceller. Muted
  calls send silence.
- **Sound cues** (`3a93af6`):
  - incoming and outgoing ring loops;
  - connected, reconnecting, ended, busy, mute and unmute cues;
  - tones are synthesized at runtime;
  - desktop plays through media_kit; Android uses just_audio, with the ringtone
    usage for the incoming ring;
  - the Android call notification channel is now the silent, vibrating
    `conest_calls_v2`.
- Watchdog and persistence: a media watchdog moves stalled media to
  reconnecting. Completed summaries and up to 128 terminal call IDs persist in
  the vault to reject replay after restart.
- Availability: calls are enabled in nightly/debug builds through the build
  flag. Android has a separate opt-in background-call setting and a
  call-aware foreground notification.
- **UI on debug:** an inline call banner with status and controls.
  *(merged `c539eca`)* adds a full-workspace `_VoiceCallOverlay`, a minimized
  `_CallReturnBar`, terminal outcome display, and an in-app experimental-calls
  preference (busy reply when disabled).
- **Physical:** a Linux release build placed and received calls, switched
  output, muted and hung up against a second peer (2026-10-02). Sound cues were
  verified on Linux.
- **Remaining:**
  - Android/Windows physical calls;
  - foreground-service survival across Activity teardown, background
    invitations;
  - LAN, direct Internet and Iroh fallback; packet loss/reordering; concurrent
    transfers; Wi-Fi/mobile handoff;
  - latency, intelligibility, echo, CPU and battery.
  Do not promise force-stop ringing, and do not enable calls in stable until
  these pass. Incoming arbitration under concurrent teardown and late native
  media-open completion still need focused concurrency tests.

## Remaining qualification — not new feature scope

- **Transport:** physical Android/Linux/Windows contact approval/rejection,
  retries/restart/presence/receipts through QR/paste/Beam. Group-only peers over
  isolated LAN, direct Iroh, Iroh fallback and a disposable custom relay. Prove
  the selected routes; retest LAN-to-mobile handoff and 100 MiB Iroh timeouts.
- **History:** four devices with external connectivity blocked:
  - A/B → C catch-up;
  - A/B/C on LAN1 → C/D on LAN2 carriage;
  - both partitions writing, then repeatedly converging.
  Include restart, delayed/duplicate/reordered events, forgery, removal,
  membership conflicts, admission boundaries and mixed capabilities.
- **Files:** multiple/partial/corrupt providers; disappearance/return, restart,
  eviction, sharing withdrawal, route changes, authorization/storage rejection,
  15/100 MiB boundaries and existing large LAN cases.
- **UI:** mobile/desktop navigation, gestures, keyboard, scaling, search/drafts,
  notification catch-up, scrolling, file states and reference screenshots.
- **Performance/power:**
  - Use repeatable profile/release workloads on Android/Linux/Windows, and
    record the build, hardware, network and power conditions.
  - Compare identical manual and automatic transfers. Targets: manual LAN within
    10% of automatic; no repeatable app-induced freeze over 100 ms.
  - Measure verified throughput, CPU/memory/disk, frame times, idle/background
    activity, wakeups and battery/thermal cost.
  - Explain bottlenecks and retained limits. Preserve integrity, authorization,
    bounded resources and reliable recovery under load.

## Open goals — easiest to hardest

Relative effort for a usable native/mobile/desktop implementation including
reliability and lifecycle work. The roadmap above orders them by dependency.

1. **Voice calls to stable — easy.** Qualification only.
2. **Signature reskin — moderate, visual only.** `notes/REDESIGN.md`.
3. **Encrypted backup/restore — moderate.**
4. **Channels/broadcast — moderate to hard.**
5. **Forward secrecy — hard.** Protocol migration with mixed-version support.
6. **Existing-network routes — hard, per route.** Tor/Arti easiest; then
   Yggdrasil, Matrix carrier, Reticulum; I2P least mature.
7. **Web guest client — very hard.** Browser storage/crypto/transport
   abstractions; Iroh in browsers uses relay paths only.
   Reference: https://www.iroh.computer/blog/iroh-0-33-0-browsers-and-discovery-and-0-RTT-oh-my
   An offline/installable web client and isolated-LAN browser transport remain
   later, separate work.
8. **Multi-device identity — very hard.**
9. **Video calls — very hard.**
10. **Advanced parity — hard.** Recurring schedules, automatic folder filters,
    anonymous polls, quizzes, richer poll timers, call transport switching,
    fuller background calling, group governance (admin council).
11. **Own relay network — deferred until the app is popular.** Federation/mesh,
    WebSocket push, obfuscated relay transports.
