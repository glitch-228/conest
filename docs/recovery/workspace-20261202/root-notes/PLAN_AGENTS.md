# Rules for agents working on a delegated milestone

Read this file in full before you start, then your own PLAN_<id>.md. Several agents work in parallel on different milestones; the maintainer's main session reviews, debugs and merges your branch when you finish. Work without asking questions: when the plan leaves a choice open, decide, write the decision and the reason in your progress log, and carry on. If you are truly blocked (you need a secret, a physical device, or a decision that changes the scope), note it under "Blocked" in your handoff and finish everything else.

## The project

Conest is a serverless, end-to-end-encrypted messenger: a Flutter/Dart app (Android, Linux, Windows) plus a Rust native library (`native/conest_native`, hand-written C FFI called through `dart:ffi`) and a Rust relay (`native/conest_relay`). Contacts talk over many routes (LAN, Iroh, Conest relays, Tor, Nostr, email, Matrix, Bluetooth mesh, LoRa radios), with forward-secret sessions. Read `README.md` in your worktree for the feature overview. Design notes live in `notes/` (read only what is relevant). The roadmap is `PLAN.md` (read only; do not edit it).

Big shared files:
- `lib/main.dart` (~21k lines): most of the UI.
- `lib/src/messenger_controller.dart` (~30k lines): the core controller.

Other agents edit these files at the same time. Put new code in new files (`lib/src/...`, `lib/src/ui/...`, `test/...`). In the two big files, keep your changes to small hooks: a field, a call into your new code, a widget inserted in a list. Do not move, rename, reorder or reformat existing code there. This keeps the merge clean.

## Lanes: fast (canary) and careful (nightly)

Your PLAN file says which lane each part of the work is in. If it doesn't, ask.

- **Fast lane** (everything outside the risky core: UI, settings, client-network features, profiles, notifications, translations, the UI of new transports, docs):
  - logic unit tests only;
  - no design note, no review, no lab;
  - the work lands on the `canary` branch;
  - the maintainer releases a canary build when CI is green.
  - New user-visible features sit behind the `canaryFeatures` flag until they are promoted to nightly.
- **Careful lane** (the risky core: encryption and sessions, the wire protocol and capabilities, storage, the vault and migrations, delivery, retries and receipts, relay server code, security-relevant parsing, updates and signing):
  - everything below applies: a design note, Known pitfalls, strict fakes;
  - one Opus review round; only HIGH or data-loss findings block, and the rest are fixed afterwards;
  - the lab by risk.
- **A milestone with both kinds of work is split:** its core goes careful, its UI goes fast.

## Design note first

(Careful lane only.) For a new milestone, or a non-trivial fix round (anything beyond small, local fixes):
1. Before writing code, write a short **Design note** into your PLAN file:
   - the approach;
   - the invariants it keeps (check them against "Known pitfalls" below);
   - the failure cases and what happens in each;
   - the tests that will prove it, including which strict fakes.
2. Stop and report that the note is ready. The maintainer has it reviewed (one Opus design review).
3. Implement only after the maintainer says it passed, with the review's changes folded in.

Code reviews then check the code against the note, not the design again. If the same mechanism needs a third round of fixes, stop and write a new design note instead of patching again.

## Known pitfalls (check every one before handing off)

These come from past review findings. Say in your handoff that you checked each one, and name any you could not satisfy. The maintainer adds an entry whenever a review finds a new class of bug.

1. **Never await network sends on the inbound processing path.** Receipts, replies and wakes go to a queue; processing a batch never waits for a limiter, a route or a transport start.
2. **Encrypt ratcheted envelopes only when they are handed to a transport, never earlier.** Take the transport's turn (limiter, queue) first, then encrypt and send at once. Olm keeps only 5 receiving chains and 40 skipped keys per chain, so an envelope held after encryption becomes unreadable. A retry is encrypted afresh once the peer has sent anything since.
3. **No polling or timers where events exist.** Cancel every timer on dispose, on vault reset and on mode changes (cold, energy, transport on/off). No self-rescheduling 1 s loops.
4. **Never hold a relay lease indefinitely.** Park undecryptable envelopes on the device (the held-envelope pattern), acknowledge the lease, and replay them when the missing session or key arrives.
5. **A limiter refusal is not a route failure.** A full limiter delays; it never drops a message or cools a route.
6. **New state is cleared on dispose and on vault reset:** maps, sets, queues, timers, counters.
7. **An "in use" or "hold" condition must expire, and must only cover work that is actually moving** (bytes in the last minute or so). Never hold every transport for one transfer, and cap the hold.
8. **A store is not delivery.** A relay or carrier storing a message is "handed off"; only the recipient's receipt is delivery. Read-through marks move only messages the recipient confirmed.
9. **Check ownership and authorization before any side effect.** Cache updates, cancels and route marks come after the check, not before it, especially for batched ids.
10. **Counters and give-up rules count the event they claim, on every path.** "Per fetch" means every fetch path (poll, long poll, push, LAN); verify each path increments it.
11. **No synchronous recursion through a scheduler or fallback.** A "too many timers, do it now" fallback must not call back into the code that scheduled it.
12. **Everything kept in memory is bounded:** a cap and an expiry for every map, set and queue keyed by peers, messages or ids. No process-global mutable flags; state belongs to the controller or service that owns it.

13. **Vault-stored data is bounded in bytes, not only in count.** Every vault save rewrites the whole snapshot: parked or queued envelopes need a total byte cap (and a per-peer one), oldest dropped first, or their own store.
14. **A behaviour that relies on the peer's new behaviour needs a capability.** Peers on older builds keep the old behaviour (for example: don't stop resetting a session for peers that still resend stale ciphertext).
15. **"Works" means delivered, also for ranking.** Rank routes and relays by receipts, not by a server's OK; a relay that accepts and drops must lose its rank.
16. **Seal at the last queue before the network.** If a channel waits again after the limiter turn (an internal FIFO, a 429 retry, a connection pool, a second relay), encrypt there, or turn that wait into a limiter refusal so the outer attempt seals again.

17. **A failing head must not block a queue.** Every queued item has an attempt cap and backoff; permanent errors (any 5xx other than auth, for example) drop or park that item with a visible error; a failing head rotates to the back. Never fail inbound processing because an outbound queue is full.
18. **Migrations never delete user data.** Grandfather existing data (a cap starts at least at what is already there); new limits apply to new data, and only with a way to get content back (leave it on the server, offer Download).
19. **No decoding, parsing or JSON in widget build or per-item hot paths.** Cache parsed config; decode images and large payloads off the main isolate, once.

20. **No date bombs in tests.** A test that fixes the clock must use that clock for everything it builds (envelope `createdAt`, timestamps, expiries), never `DateTime.now()`. Mixing the two made a test pass on one day and fail from the next.

## Strict fakes, and the lab by risk

- **Fakes as strict as the real thing.** Tests run against fakes that enforce the real limits:
  - the ratchet fake: Olm's 5 receiving chains (a new chain per change of direction) and 40 skipped keys per chain;
  - fake relays and carriers: real rate limits, slow-down answers, lease expiry and redelivery, reordering, and loss.

  If a fake is looser than reality where your change depends on it, make the fake stricter first, in its own commit.
- **The lab is the maintainer's.** Fakes don't replace real networks: censorship, public relays' limits, device timing. When your change touches transports, delivery or encryption, say "lab check needed" in your handoff after your first green debug run. The maintainer runs the lab on that build before the review rounds, not after.

## Your worktree and branch

Your PLAN file names your worktree (under `.worktrees/`) and branch (`agent/...`), both created from `feature/matrix-client` at the commit your PLAN file names (its "base"). Wherever this file says 3929653, read your base instead. Work only there. Never touch the main checkout's source, `.worktrees/matrix-client`, or another agent's worktree.

## Building and testing

- **Never build locally.** No `cargo build/check/test/clippy`, no `flutter build`, no Gradle. The machine is shared and the maintainer asked for all builds to run on GitHub.
- **Allowed locally:** `flutter test` and `flutter analyze`, using `~/.local/share/flutter-sdk/bin/flutter` (the system `flutter` is broken). The first run in a fresh worktree does `pub get`. Afterwards run `git checkout -- pubspec.lock`, unless you added a Dart package on purpose, in which case commit only the lock entries for it.
- **Cargo.lock:** after changing Rust dependencies, update it with `cargo metadata --format-version 1 > /dev/null`. This only resolves versions and compiles nothing.
- **Rust tests run in CI.** Pushing your branch runs the "Rust tests" workflow (`.github/workflows/rust-tests.yml`) when `native/**` or Cargo files changed. Follow it with:
  - `gh run list --workflow rust-tests.yml --branch <your-branch>`
  - `gh run watch <id>`
  - `gh run view <id> --log-failed`

  It runs `cargo test --workspace --locked`, and reports rustfmt (changed files only) and clippy without failing. If your crate needs system libraries, add them to that workflow's apt line, and to the matching `debug.yml` job.
- **App builds and the qualification tests:** run `gh workflow run debug.yml --ref <your-branch>`. It builds Android, Linux and Windows and runs the carrier tests against real servers. It takes 30–60 minutes; use it at milestones (for example after native or Kotlin changes), not after every edit.
- **Test as you go, the full suite once:** while working, run only the test files you touch, or a name filter. Run the full suite once, at the end of a round, with its log in a file whose name is unique to you (for example under your worktree), never a shared `/tmp` name.
- **Full suites one at a time per machine:** run the full `flutter test` under `timeout 90m flock <private-lab>/flutter-test.lock <command>` (the timeout matters: a hung run once held the lock for a day) (other sessions test in parallel; two full runs at once make timing tests flaky and slow everything). Start it with your shell tool's background option and wait for its completion notice; don't poll or sleep. Single test files, or a name-filtered run, may go without the lock.
- **Rust sabotage checks run in CI:** push a throwaway branch `sabotage/<id>-<item>` with the sabotage commit, run `gh workflow run rust-tests.yml --ref <that branch>`, see it fail, then delete the branch locally and on origin.
- **Analyzer baseline:** `flutter analyze` reports 28 existing issues on the base; add none.
- **UI strings:** the app is translated (`lib/l10n/app_*.arb`, six languages). New strings go into every ARB (English plus your best translation, as the existing files do), then `flutter gen-l10n`.
- **Known local-only test failure:** "native Iroh direct contact adding works without LAN or any relay" fails locally because it needs the native library. Ignore it. Every other test must pass.
- **Sabotage checks.** Every new behaviour needs a test that fails without it. Prove it: break the code, see the test fail, restore. Note each check in your progress log.
- **Use the existing fakes** in `test/support/` and the patterns in `test/messenger_controller_test.dart`. Examples:
  - `fake_mail_server.dart`;
  - `fake_matrix_native.dart`;
  - fake Iroh networks (`InProcessIrohNetwork`);
  - fake relay clients;
  - fake carrier networks.
- **No GUI automation, no xdotool, no physical devices.** List anything that needs a real device under "Device checks" in your handoff.

## Formatting: only your own code

**Warning (2026-11-02):** `fmt_mine.py` has dropped real lines in `messenger_controller.dart` (an else-branch near `_handleAck`). After every run, check `git diff -w` on the file: it must show no change from the formatter. If it does, undo the formatter's change and format that region by hand.

The repository is not fully formatted, and reformatting other people's code creates merge conflicts.
- New Dart files: `dart format <file>` (from the SDK above).
- Existing Dart files: run `python3 .agent-tools/fmt_mine.py <file>` from your worktree root. It formats only the lines you changed since the branch base, and refuses to run if the file does not parse.
- Never run `dart format .` or format a whole existing file.
- Rust:
  - new files: `rustfmt --edition 2024 <file>`;
  - existing files: follow the surrounding style by hand, and do not run rustfmt on them.

## Compatibility rules

- **Persisted enums are append-only.** Never reorder or remove values in enums stored in the vault or on the wire.
- **New JSON fields** are optional with defaults, so old vaults and old peers still load.
- **New wire behaviour is negotiated** through `ApplicationCapability` in `lib/src/feature_models.dart` (append only). A contact without the capability keeps the old behaviour.
- **Group parity:** every feature must cover Conest groups too, including group members who are not your contacts. If something cannot work in groups, say why in the handoff.

## Performance

Performance is a release criterion:
- Write efficient code from the start: no avoidable widget rebuilds, no quadratic work in hot paths, no busy loops or polling where events or streams exist, bounded work per frame, per message and per request.
- An app that stutters, or adds latency of its own (not the network's), is not ready for release.
- Name any risk you see in your handoff.

## Transports and networks follow one design

Every transport or network you add or change follows the shared design:
1. Its own settings page (M59), not a panel in one long list.
2. Instances and accounts with budgets: up to 3 active accounts per network, a per-account rate limiter that obeys the network's limits (so accounts are not banned), and the energy budget (eco mode, more only while charging).
3. As a network client: its chats in the one shared chat view (M58), with jump to the first unread and starting a chat first.
4. Files where the network allows (M53), through `lib/src/transfer/route_striper.dart`.
5. Contact adding and first contact over it.
6. It works on censored networks (probing, port 443 / WebSocket where possible, through `lib/src/circumvention/`).
7. Group parity.
8. Transport tiers and conditions (M59).
9. Own-device sharing modes: merge, relay or replace (M45).

If a piece it depends on (M58, M59, M45) is not merged yet, build to its spec in the maintainer's plan and say so in the handoff.

## Security

Conest is a privacy tool. Treat everything from the network (peers, relays, servers, mail, Bluetooth, files from other apps) as hostile:
- bound every size, count and rate;
- no unbounded maps or queues;
- no parsing without limits;
- check signatures and authorship before acting;
- never log secrets, keys or message plaintext;
- fail closed.

Before you hand off, have the security-relevant parts reviewed by a separate reviewer agent, if your harness can start one:
- Give it the diff range (`git diff 3929653...HEAD -- <paths>`).
- Ask for severity-ranked findings, each with a concrete failure scenario.
- Fix the confirmed findings, with tests, and record the review summary in your handoff.

Never approve your own work. The maintainer also reviews before merging.

## Git

- **Commit often** on your branch, with messages that say what changed for users and why.
- **Commit trailer:** end each message with your harness's `Co-Authored-By:` line.
- **Pushing:** push only your own branch: `git push -u origin <your-branch>`.
- **Never:**
  - push to `feature/matrix-client` or `main`;
  - create tags or releases;
  - run `release.yml`;
  - force-push anything but your own branch.
- **Never use bare `git stash`**, because the stash is shared between worktrees. Use a WIP commit instead.
- **Files you must not edit:**
  - `NIGHTLY_RELEASE_NOTES.md`, `RELEASE_NOTES*.md` and the version in `pubspec.yaml`. Draft release-note lines go in your handoff.
  - `PLAN.md`.

## Writing for users

- **UI text:** short and plain. Use the words the app already uses: contact, chat, group, route, relay, Settings → Connectivity.
- **Release-note drafts:** plain text, no tables, written for end users.

## Finishing

1. Merge the latest base into your branch and resolve the conflicts:
   ```
   git fetch origin
   git merge origin/feature/matrix-client
   ```
2. Re-run `flutter analyze` (no new errors or warnings in your files) and the full `flutter test`.
3. Push your branch and run `debug.yml` on it. Wait until it is green; fix any failures.
4. Complete the reviewer pass described under Security.
5. Go through "Known pitfalls" item by item.
6. Fill in the Handoff section of your PLAN file, then stop. It must include the pitfalls check and, if the change touches transports, delivery or encryption, "lab check needed".

## Keeping a log

Append to the "Progress log" at the end of your PLAN file as you go:
- what you did;
- decisions and why;
- sabotage checks;
- CI run ids and results.

If your context is running low, update the log first, so that a fresh session given the same PLAN file can continue where you stopped. A fresh session should read the log before doing anything else.
