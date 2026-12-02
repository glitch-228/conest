# CANARY: a canary release channel (careful lane: updates and signing)

First read `PLAN_AGENTS.md` in full (the shared rules); everything there applies here. Note the new "Lanes" section. This milestone is in the **careful lane**, because it touches updates and signing: write the design note first, stop, and wait for the review before writing code.

- Worktree: `.worktrees/agent-canary`
- Branch: `agent/canary-channel`
- Base: `integration/g7-g8` (7fc3f7e); it becomes feature/matrix-client after its gate.

## Why

The user wants three release lines running in parallel:
- **canary:** a release for every new feature or fix, with minimal testing;
- **nightly:** reviews and the lab;
- **stable:** the full gate.

Canary sits between debug and nightly. Users opt in.

## Today

- `UpdateChannel { stable, nightly, debug }` in `lib/src/build_info.dart`. `parse` maps 'nightly' and 'beta' to nightly; anything else is stable.
- `lib/src/update_service.dart`:
  - only accepts 'stable' and 'nightly' manifests (~239);
  - picks nightly releases by `tagName` containing 'nightly' (~715);
  - checks the release key signature on the manifest.
- `.github/workflows/release.yml`:
  - the channel comes from the tag (`*-nightly.*` means nightly, otherwise stable; ~47-61);
  - builds pass `--dart-define=CONEST_BUILD_CHANNEL=<channel>`;
  - it can also be dispatched with `-f tag=`.

## Do

1. **Channel:** `UpdateChannel.canary('canary')`, appended. `parse` accepts 'canary'.
2. **Release:** `release.yml` treats tags `vX.Y.Z-canary.N` as channel canary (prerelease), and builds with `CONEST_BUILD_CHANNEL=canary`. The canary manifest is signed with the same release key as the others.
3. **Updater:**
   - A canary install takes canary releases, and also newer nightlies and stables (canary is the newest line).
   - A nightly install never takes canary.
   - Switching the channel in Settings changes what it takes. Switching down (canary to nightly) waits for a nightly at least as new as the installed build, and says so; no downgrade.
   - The signature check is unchanged.
4. **Settings → Updates:**
   - a channel choice: Stable / Nightly / Canary;
   - a short explanation of each;
   - a "Canary: new features, may break" banner on canary builds.
5. **Feature flag:** `canaryFeatures` is true only on canary builds (and debug). Fast-lane features check it until they are promoted to nightly. It is a simple read of the build channel, not a remote flag.
6. **"Report a problem"** (Settings, and the crash banner): builds a file holding:
   - the error history;
   - crash records;
   - version, build, channel and platform;
   - transport states (no message content, no keys).

   The user shares or saves it. Nothing is uploaded automatically. Reuse the existing error-history export and the crash catcher.
7. **l10n:** all six languages.

## Tests

- channel parse and labels;
- the updater's choice per channel: canary takes newer canary, nightly and stable; nightly never takes canary; switching down waits;
- a manifest for the wrong channel is refused; the signature is still required;
- the flag is on only for canary and debug;
- the report contains no message text or key material (scan a fixture snapshot).

Each sabotage-checked. Also a CI check that `release.yml` maps a `-canary.` tag to channel canary: a small script test, or a dry run of the meta step.

## Design note

Written 2026-11-03 against base 7fc3f7e, from reading `build_info.dart`, `update_service.dart`, `release.yml`, `tool/release_manifest.dart`, `tool/verify_release_manifest.dart`, `crash_catcher.dart`, `error_history.dart`, the relay supervisor (`native/conest_relay_supervisor/src/main.rs`) and the Settings → Updates code in `lib/main.dart`. Nothing is built yet.

### 0. What the code reading changed in the plan

These are findings that shape the design; the reviewer should confirm each decision (list at the end).

1. **Semver does not order canary against nightly.** For one `X.Y.Z`, `-canary.*` sorts below `-nightly.*` (identifiers compare alphabetically). With plain `Version` ordering a canary install would never see any canary as newer than a same-core nightly, and would be offered older nightlies as "updates". The updater needs its own release order (section 3).
2. **The signed manifest's `channel` is never checked today.** The manifest is emitted as `version: 1`, and `ReleaseManifest.fromJson` validates `channel` only for `version >= 2`. A signed manifest of one channel attached to a release of another is accepted. Real manifests do carry `channel` (checked v0.4.2 and v0.4.3-nightly.20261030.1 on GitHub), so the updater can start requiring it.
3. **`tool/release_manifest.dart` derives the channel from the tag on its own** (a second copy of the `release.yml` rule, with `contains('rc')` and so on). Left alone, a canary tag would be signed as `channel: stable`. Two copies of the rule is how that drifts, so the channel becomes an explicit input to the tool.
4. **Deployed relay supervisors would stall.** `resolve_manifest_url` on channel `nightly` takes the *newest pre-release carrying `RELEASE-MANIFEST.json`*, then refuses it when `manifest.channel != "nightly"`. With canary pre-releases every few hours, nearly every nightly relay would be refused until its supervisor is updated, and supervisors are updated rarely. No Rust change can help binaries already deployed. Decision: canary releases publish their manifest under different asset names (section 4), so old supervisors do not see a manifest and skip the release.
5. **Old app builds.** Old stable apps list releases and keep only `!prerelease`; old nightly apps keep `prerelease && tag contains 'nightly'`. A canary release is safe for them only if it is a pre-release and its tag does not contain `nightly`. `release.yml` enforces both (section 4).
6. **GitHub's release list is one page (30).** Old clients read page 1 only. Several canaries a day would push the last nightly and stable off the page; old clients would then say "no releases found". The canary workflow therefore prunes old canary releases (keep the newest 10), and the new updater asks for `per_page=100`.
7. **A switch during a check is a race.** `checkForUpdate` returns early while `_checking`, and `loadPreferences` sets `_preferencesLoaded` before the read finishes. A check running under the old choice would publish its result after the user switched (a nightly follower offered a canary), and a second caller could run with the build default before the saved choice is read. Both are fixed (section 3).

### 1. Approach: channel enum and build flag

- `UpdateChannel` gets `canary('canary')`, appended after `debug` (append-only rule). `parse` accepts `'canary'` (trimmed, case-insensitive). Unknown strings still fall to `stable`, the safest channel: no canary features, no canary updates. `'beta'` keeps mapping to nightly.
- `ConestBuildInfo.canaryFeatures` => `channel == canary || channel == debug`. A plain getter on the build channel (compile-time `CONEST_BUILD_CHANNEL`), never the update preference, never remote. A stable install that follows the canary line does not get the features until the canary build is installed. Fast-lane features read `buildInfo.canaryFeatures`; the flag only gates UI and client behaviour. Anything on the wire still goes through `ApplicationCapability` (pitfall 14); the flag is not a negotiation.
- `debugProtocolId` stays null for canary (diagnostic offers never auto-accept outside debug builds). `keepErrorHistory: channel != stable` already keeps the error history on canary. No change to either.
- New file `lib/src/release_order.dart` (pure Dart, no I/O) holds the release line, classification and ordering, so they are unit-tested without HTTP.

### 2. Approach: `release.yml` and the manifest tools

- New `tool/release_channel.sh <tag>`: the one place that maps a tag to `channel` and `prerelease`, printed as `key=value` lines; non-zero exit and a message for an invalid tag. The `prepare` job's `meta` step calls it instead of the inline `case`. Rules, in this order:
  1. Contains `canary`: must match `^v[0-9]+\.[0-9]+\.[0-9]+-canary\.[0-9]{8}\.[0-9]+$` exactly (this also rules out `nightly`, `debug` and any extra suffix) => `channel=canary`, `prerelease=true`. Otherwise fail, before any build starts.
  2. Else the existing rule unchanged (`*nightly*|*beta*|*rc*|*alpha*|*dev*|*pre*` => nightly, prerelease; anything else stable).
- **Tag format: `vX.Y.Z-canary.YYYYMMDD.N`** (a date, like nightly), not the plan's `vX.Y.Z-canary.N`. The date is what lets canary and nightly be ordered against each other (finding 1). Decision for the reviewer in section 8.
- `tool/release_manifest.dart` and `tool/verify_release_manifest.dart` take `--channel stable|nightly|canary` (required; the inference from the tag is removed). The tool refuses a channel that disagrees with the tag shape (`canary` iff the tag has `-canary.`). The signed manifest then carries `channel: canary`. The workflow passes `${{ needs.prepare.outputs.channel }}`, the same output that goes to `--dart-define=CONEST_BUILD_CHANNEL=` in the three app builds, so the build define and the signed channel cannot differ.
- **Asset names.** Stable and nightly keep `RELEASE-MANIFEST.json` and `RELEASE-MANIFEST.ed25519.sig`. Canary publishes `RELEASE-MANIFEST.canary.json` and `RELEASE-MANIFEST.canary.ed25519.sig` instead (the tools pick the names from `--channel`). Same Ed25519 release key, same format. The `softprops` `files:` list is made channel-dependent (the canary pair only on canary; the old pair only otherwise) because `fail_on_unmatched_files` is on.
- Notes: canary embeds no signed notes (no `NIGHTLY_RELEASE_NOTES.md` into a canary manifest). The GitHub body is the `git log --no-merges` list since the previous *canary* tag (`git describe --match 'v*-canary.*'`, falling back to any tag for the first one).
- Release object: `prerelease: true` always for canary, and `make_latest: false` for every pre-release, so a canary can never become "latest" (stable supervisors use `releases/latest`).
- Prune step (canary only, after publish, `continue-on-error`): list releases whose tag matches the canary regex above, keep the newest 10 by version order, `gh release delete --cleanup-tag --yes` the rest. The filter is the regex, so it cannot touch a stable or nightly release.
- `release.yml` stays `workflow_dispatch` only; the canary secrets are the release key, so a canary run is as sensitive as a stable one. No trigger on pushes to `canary`.
- Nothing in `native/` changes (finding 4). No Rust CI is needed.

### 3. Approach: the updater

**Lines and order** (`release_order.dart`):

- `enum ReleaseLine { stable, nightly, canary }`, rank = index. `UpdateChannel` maps to the line it follows (debug has none: updates unsupported, as today).
- `classifyRelease(tagName, prerelease)`: parse the tag with `Version`. No pre-release part => `stable`, and only if `prerelease == false`. `pre.first == 'nightly'` => `nightly`, canary likewise, and only if `prerelease == true`. Anything else (rc, beta, a stable-looking tag flagged pre-release, a canary-looking tag flagged stable, an unparsable tag) => `null`: never offered, on any channel. Today nightly is `tagName.contains('nightly')`; the tightening to "first pre-release identifier" matches every tag published so far (`vX.Y.Z-nightly.YYYYMMDD.N`).
- `compareReleases(a, b)`: (1) compare `major.minor.patch`; (2) a stable release is newer than any pre-release of the same core; (3) both pre-release, same line: normal semver order (identical to the existing behaviour for nightly); (4) different lines (canary vs nightly): compare `(date, n)` from `[line, YYYYMMDD, n]`, a missing date counting as 0; on a full tie, canary is newer. The current helper `isReleaseTagNewerThan` stays (existing tests) and gets a sibling built on `compareReleases`.
- `allowedLines(followed)`: stable => {stable}; nightly => {stable, nightly}; canary => {stable, nightly, canary}. Canary is the newest line, so it also takes a newer nightly or stable; nightly never sees a canary.
- `chooseRelease(releases, followed)`: filter drafts, classify, keep allowed lines, take the maximum by `compareReleases`. "Is it an update" is then `compareReleases(candidate, installed) > 0` where the installed identity is `buildTag` or, without one, `version` (as today). Equal or older is never offered: no downgrade, no replay of an old tag.

**What the user follows** (`UpdateService`):

- `receiveUnstableUpdates` (bool) becomes `updateChannel` (`stable|nightly|canary`). Default = the build's channel (stable, nightly or canary build; unchanged for stable and nightly installs). `receiveUnstableUpdates` stays as a derived getter (`updateChannel != stable`) so the existing call sites and tests compile; `setReceiveUnstableUpdates(bool)` stays and maps to nightly/stable.
- `update_preferences.json`: reading accepts the new `{"channel": "canary"}` key; if it is missing or not one of the three known strings, the old `receiveUnstableUpdates` bool is used (true => nightly, false => stable), and if that is missing too, the build default. Writing keeps `receiveUnstableUpdates` in the file next to `channel` (`channel != stable`), so an older build that reads the file after a downgrade still behaves. Nothing is deleted (pitfall 18). The file is not vault data and is not touched by a vault reset; it holds no secret.
- `loadPreferences` runs once through a shared `Future` (not a flag set before the read), so a concurrent `checkForUpdate` never runs on the default while the saved choice is being read.
- `setUpdateChannel(channel)`: if a download is running, it is refused (no state change); otherwise it stores the choice, clears `_availableUpdate`, bumps an epoch counter, saves, and checks again. `checkForUpdate` captures `(channel, epoch)` at its start; when it finishes and either changed, its result is discarded and one fresh check is started after `_checking` is cleared (no recursion inside the check, pitfall 11). `downloadAndApplyAvailableUpdate` re-classifies the release it was handed and refuses it if its line is not allowed by the current choice (belt and braces; the offer is cleared on a switch anyway).
- **Switching down.** The installed build's line comes from `buildInfo.channel`. If the followed line has a lower rank than the installed line, and no allowed release is newer than the installed build, the check ends with `waitingForNewerThanInstalled = true` and a status that names it: "You are on a canary build. Staying on it until a nightly newer than this build is released." Nothing is downloaded or offered. The UI shows the same state from a service getter (localised text; the service message stays English like the other status lines). As soon as an allowed release is newer than the installed build (a nightly cut after the canary, or a stable of a higher core or the stable of the same core) it is offered as usual. "At least as new" in the plan is read as strictly newer, since two different builds never compare equal. Switching down never installs anything older, and it never reinstalls.
- Switching up (stable/nightly => canary) takes effect on the next check, which is started at once; the Settings choice asks for confirmation first (section 5).
- Stable at a canary's own core: a canary `0.4.3-canary.*` install is offered stable `0.4.3` when it ships (plan: canary takes newer stables, and semver says it is newer). Fast-lane-only content on the canary branch means no vault migration is ahead of stable on that line (Lanes section); the migration rule (pitfall 18) and the build-number rule below cover the rest.

**Verification** (`_fetchVerifiedReleaseManifest`; the signature check itself is unchanged, same key, same Ed25519 over the exact bytes):

1. The manifest asset names are chosen from the release's classified line (`.canary.` names for canary, the standard names otherwise). A canary release without the canary pair, or a standard pair on a canary release, is refused.
2. Signature verified (unchanged). Only then is the JSON parsed.
3. `manifest.tagName` equals the release tag (unchanged); `manifest.releaseVersion`, when present, equals the tag without `v`.
4. **New:** `manifest.channel` must be present and equal the release's line name. Absent or different => refused. `ReleaseManifest.fromJson` accepts `canary` in its `v2` check (it currently rejects anything but stable/nightly).
5. The asset size and SHA-256 checks are unchanged.

`_availableUpdate` is set only after all five (pitfall 9: no side effect before the check). Any failure ends the check with `lastError` and no offer; the updater does not fall back to an older candidate (unchanged), and a failing canary blocks canary updates only until the next canary.

**Request:** `/repos/.../releases?per_page=100` (the existing list limit is 128 entries).

### 4. Compatibility with what is deployed

- Old stable apps: canary is a pre-release => ignored. Old nightly apps: the tag has no `nightly` => ignored. Old relay supervisors: no `RELEASE-MANIFEST.json` on a canary release => skipped. `releases/latest` stays stable (`make_latest: false`).
- New apps reading old releases: they carry `channel` and the standard names, so they pass the new checks (verified on two real manifests; the implementation also unit-tests against a copy of a real manifest as a fixture).
- Android: canary and nightly share the package and signing key and update in place. Android refuses a lower `versionCode`, but accepts an equal one. The build number comes from `pubspec.yaml`, which only the maintainer edits, so a canary built from `canary` has the same build number as the nightly of that cycle. Rule for the maintainer: bump the pubspec build number on `canary` and the nightly branch together, never on one of them alone.
- Desktop: `conest_updater` applies the verified zip as today; it does not read the channel.

### 5. Settings, banner, "Report a problem" (fast-lane UI on top of the careful core)

- New files `lib/src/ui/update_channel_picker.dart` and `lib/src/ui/report_problem.dart`. In `lib/main.dart` only small hooks: the `SwitchListTile` `receive-unstable-updates` is replaced by `UpdateChannelPicker(updateService: ..., palette: ...)`; the update prompt's `prerelease ? releaseNightly : releaseStable` label becomes a three-way label from the classified line (new `releaseCanary`); a "Report a problem" tile next to the Error history tile; an action in `CrashReportDialog`.
- Picker: three radio rows (Stable, Nightly, Canary), each with a one-line explanation; disabled while checking or downloading (as now). Choosing Canary from a lower line first shows a confirm dialog: "Canary builds come first and may break. Going back to Nightly or Stable waits for a release newer than the build you have; Conest does not downgrade." Choosing a lower line shows the same sentence as a note when it will wait. It reads cached service getters only, no parsing in build (pitfall 19).
- Banner: on `buildInfo.channel == canary`, a card at the top of Settings → Updates: "Canary: new features, may break." (shown on canary only, not debug).
- The waiting state is shown under the picker from `updateService.waitingForNewerThanInstalled`.
- **Report a problem** (Settings → Updates, and the crash notice's "Details" dialog). A pure function `buildProblemReport(ReportInputs)` in `lib/src/problem_report.dart` returns the text; nothing is uploaded and no network call is made. The user sees a preview and chooses Copy or Save to file (`FilePicker.saveFile`, the pattern in `ErrorHistoryScreen`; no new package, so "share" means those two).
  - Sections: header (app version, build number, tag, commit, channel, update channel followed, platform and OS, report time, a plain "Review this before you send it" note); transport states; crash records; error history.
  - Transport states are an allowlist built from public getters only (`carrierStatuses`, `matrixStatus`, local relay and beacon running, relay health score count): per transport its kind, ready/not ready, and "has an error". No address, no user id, no relay URL, no endpoint id, and no error text. (The error text is in the error history, which is redacted.)
  - Crash records: the previous-run records (`CrashCatcher.previousRun`) and this run's records (a new bounded getter `CrashCatcher.thisRun`, at most 32). Crash records that the user already dismissed are gone from stable builds (the catcher deletes them on dismiss); on canary and nightly they are also in the error history. Said in the report header; not changed here.
  - Error history: entries with `kind != 'log'` (the debug log lines are left out; they are the chattiest and least reviewed), oldest first, the entry `subject` is dropped.
  - Every free-text field (crash text, error text) goes through `redactReportText`: it replaces long token-like runs (24+ of `[A-Za-z0-9+/_=-]`, or 32+ hex), `Bearer ...` and `access_token=` style values, e-mail addresses, Matrix `@user:server` and `!room:server` ids, `.onion` hosts, URL user-info and query strings, and the user's home directory in paths (`/home/x`, `/Users/x`, `C:\Users\x` => `~`). Each entry is cut to 1000 characters; the whole report to 256 KB (the newest entries kept; the header always kept). The redaction runs once, on tap, off the UI thread (`Isolate.run`), over at most about 1 MB of input, never in a build method (pitfall 19).
  - Redaction is a net, not the guarantee. The guarantee is source discipline: the implementation audits every `recordError` / `appendDebugLog` / crash `record` call site that interpolates a value (`$error`, `_boundedLogValue`) for message text or key material and fixes the ones that can carry it at the source; the audit result goes in the handoff. The preview exists so the user reads it before sharing.
  - In the crash notice at start the vault may still be locked: the report then has the header and crash records, and says "error history and transport states are not available until Conest is unlocked".
- l10n: new strings in all six ARBs (ar, en, fa, id, ru, zh), then `flutter gen-l10n`: channel names and explanations, the canary banner, the confirm dialog, the waiting note, the update-prompt label `releaseCanary`, "Report a problem", the preview title, Copy, Save, the saved/copied snackbars, the locked-vault note. The report body itself is English (it goes to a developer).

### 6. Invariants (checked against the pitfalls)

- The signature check, key and byte-exact verification are unchanged; nothing new is acted on before it. Fail closed on every mismatch.
- A nightly or stable follower can never be offered a canary, by any path: the classifier excludes it, the manifest names exclude it, the signed channel excludes it, and the download re-check excludes it.
- No downgrade and no same-version reinstall via the updater, whatever the choice.
- A canary release is always a pre-release, never "latest", and its tag never contains `nightly` (old clients stay safe).
- `canaryFeatures` depends on the compiled build channel only.
- The report contains no message text, no key material, no addresses or ids of contacts, and is only ever written where the user puts it.

Pitfalls, one by one:
1, 2, 4, 5, 7, 8, 10, 13, 15, 16: not applicable (no message path, no transport send, no relay lease, no limiter, no vault write is touched). 3: no timer or polling is added; the re-check after a switch is a single follow-up, not a loop. 6: `UpdateService` keeps no per-peer state; its new fields (epoch, shared preferences future, waiting flag) are a few scalars owned by the service; it has no vault state and nothing to clear on a vault reset; the preferences file is app-level. 9: all checks before `_availableUpdate`/download, see Verification. 11: the follow-up check starts after `_checking` clears, from a microtask, never from inside the check. 12: the report is capped (1000 per entry, 256 KB total), the error history and crash files keep their own caps, the pruned canary list is capped at 10, `CrashCatcher.thisRun` is capped at 32. 14: `canaryFeatures` is UI/client-only; anything that changes what peers see is still capability-negotiated. 17: a failing release candidate fails the check visibly (`lastError`), it does not block the app or any queue; the prune step cannot fail the release. 18: the preferences file is read with the old key still honoured and the old key is still written; no data deleted; the prune step deletes only canary releases beyond the newest 10, by regex. 19: report built on tap, redaction off the main isolate; pickers read cached getters. 20: tests inject `nowProvider` and use fixed tag dates; no `DateTime.now()` mixed with a fixed clock.

### 7. Failure cases

| Case | What happens |
| --- | --- |
| Signed manifest of channel X on a release of line Y | Refused ("manifest channel X does not match release line Y"), `lastError`, no offer. Also for a canary-signed manifest uploaded to a nightly release and the reverse. |
| Manifest without `channel` | Refused (all current releases carry it). |
| Canary release lacks the `.canary.` pair, or has only the standard pair | Refused: missing asset. |
| Signature missing, malformed or invalid; key missing | Refused exactly as today; build without key => updates unsupported, as today. |
| Manifest `tagName` or `releaseVersion` differs from the release tag | Refused (replay of an older release's manifest on a newer tag). |
| Newest allowed release is older than or equal to the installed build | "Already on the latest ..."; nothing offered; no downgrade. |
| Canary install switched to Nightly/Stable, nothing newer in that line | `waitingForNewerThanInstalled`; shown in Settings; checked again on the next check; no download. |
| User switches while a check runs | The finished check's result is dropped, one new check runs under the new choice. |
| User switches while a download runs | The switch is refused (picker disabled; service also refuses). |
| Stored channel string unknown | Falls back to the old bool, then to the build default. |
| Preferences file unreadable or unwritable | Build default / kept for the session, as today. |
| Release flagged pre-release but a stable-looking tag, or the reverse; tag with both `canary` and `nightly`; unparsable tag | Classified `null`, never offered on any channel. The workflow also refuses to build such a canary tag. |
| Canary tag not matching the exact format | `release.yml` prepare fails before any build. |
| Build has no `buildTag` | Installed identity is `version`; compares sanely (a `0.4.3` stable is not "newer" than itself, a canary of the same core is older). |
| Canary pruned from GitHub while installed | No effect: installed identity is local; ordering needs no list. |
| Report: vault locked / no error history (stable) | Sections say so; the header and crash records still work. |
| Report: huge or hostile error text | Per-entry and total caps; redaction runs on whatever is there; a timeout-free pure function, off the UI thread. |
| Report: Save cancelled or the write fails | Status line message; nothing is retried; nothing is uploaded. |

### 8. Decisions for the reviewer

1. Canary tag format `vX.Y.Z-canary.YYYYMMDD.N` instead of `-canary.N` (needed to order against nightly). Alternative: keep `-canary.N` and order lines by core version only, which cannot interleave canary and nightly of one core.
2. Separate canary manifest asset names (protects deployed relay supervisors) versus one name plus a Rust change that deployed binaries will not have. I recommend separate names.
3. Canary prune (keep 10) in `release.yml`; the alternative is trusting `per_page=100` in new clients only, which leaves old clients exposed.
4. Manifest `channel` becomes mandatory for all lines (verified on current releases).
5. Nightly classification tightened from `tagName contains 'nightly'` to "first pre-release identifier is `nightly`".
6. "Share" is Copy + Save to file, without adding `share_plus`.
7. Lanes: the whole milestone goes through this note and one review; the Settings picker, banner, Report UI and l10n are fast-lane UI and get logic tests only, landing after the core.


### Review changes (Opus design review: passes with changes, 2026-11-03)

These override the sections above where they differ.

1. **List size.** The release list is requested with `per_page=40` and has its own cap (4 MB); other metadata keeps 1 MB. The strict fake serves realistically sized JSON (about 25 KB per release). Supervisors and the install script read `per_page=20` (not 30), so at most **10 canaries are kept, never raise that**. The "many canaries" test asserts what old clients see (first 20 and first 30 entries) with 10 canaries plus nightlies.
2. **Order.** One lexicographic key `(core, isStable, date, lineRank, n)`; `n` is never compared across lines. On the same date canary wins; a canary user moves to a nightly only when its date is later. Canary is classified only on the exact regex `^v\d+\.\d+\.\d+-canary\.\d{8}\.\d+$` with a valid calendar date; the looser rule stays for old nightlies.
3. **Tag guards (`tool/release_channel.sh`, run by `prepare`).** Refuse: a date that is not a real date, later than today UTC+1, or earlier than the previous canary's date; a canary or nightly tag whose core already has a stable `vX.Y.Z`; a canary core lower than the newest nightly core. (Existing tags in the repo are read with `git tag`; the guards that need history take the tag list on stdin or a file so they are testable.)
4. **Android `versionCode`.** `release.yml` derives it from the tag (`--build-number`): `days since 2026-01-01 * 1000 + (stable ? 999 : lineRank*100 + n)`, offset above the current +59. It is signed into the manifest as `androidVersionCode`. On Android the updater skips (waits on) a candidate whose code is below the installed `buildNumber`.
5. **Signing.** `release_manifest.dart` and `verify_release_manifest.dart` run `tool/release_channel.sh` and require exact equality with `--channel`, for all three channels. `_isReleaseMetadata` and the verify tool know the `.canary.` pair. A test asserts a canary release never carries the standard pair.
6. **Preferences.** A canary build reading a legacy file (no `channel` key) follows canary. Writes are serialised (chained futures).
7. **Races.** `(channel, epoch)` is captured after `await loadPreferences()`; the shared load future is assigned synchronously on the first call. A stale check writes nothing (`_availableUpdate`, status, `lastError`). The follow-up check carries `userInitiated` and does nothing after dispose. The epoch is stored in `UpdateAvailability` and the download refuses on a mismatch.
8. **`release.yml`.** Nightly/stable notes: `git describe --tags --abbrev=0 --exclude 'v*-canary.*' "$tag^"`; canary: `--match 'v*-canary.*'`. The footer names the `.canary.` files on canary. `make_latest` is `'true'` for stable and `'false'` for pre-releases, asserted by the test. Pruning keeps the tags (no `--cleanup-tag`).
9. **Report a problem.** The controller passes a deny-list for exact replacement (contact and group names, own name, account user ids, configured server and relay hosts, account emails). Only the first line of each error-history entry is kept (`FormatException` carries a source excerpt); stack traces only for crash records. Extra patterns: IPv4/IPv6 and `host:port`, phone numbers, Android paths (`/storage/emulated/0`, `/data/user/0/<pkg>`, `/sdcard`). The crash `context` field is redacted. Fixture: an alias, a `SocketException` with an IP, a `FormatException` whose source is unique message text. The call-site audit table goes in the handoff.
10. The note's "30" for supervisors/install script is 20.

### 9. Tests

All with fixed dates and tags (pitfall 20). Each item is sabotage-checked (break the code, see the test fail, restore) and noted in the log.

- `test/build_info_test.dart`: `parse('canary')`, `' Canary '`, unknown => stable, `beta` => nightly still; labels; `canaryFeatures` true only for canary and debug (false for stable, nightly); canary has no `debugProtocolId`. Sabotage: add stable to the flag; make parse fall through.
- `test/release_order_test.dart` (new): classification table (stable, nightly, canary, rc, beta, flagged wrongly, both words, garbage); `compareReleases` table (core wins; stable above pre-release of the same core; canary vs nightly by date then n then tie => canary; nightly vs nightly equals semver; dateless nightly below dated canary); a brute-force check that the order is transitive and antisymmetric over a generated set of about 30 tags; `allowedLines`. Sabotage: swap line tie-break; drop the date compare (then canary < nightly returns).
- `test/update_service_test.dart` (fake first, in its own commit): make the existing `_serveReleases` fake as strict as GitHub: it signs `channel` and `releaseVersion` into every manifest, serves line-specific asset names, honours `per_page` (default 30 entries, newest first), and checks asset size. Then:
  - per-channel choice table over one release set (stable 0.4.2, nightly 0.4.3-nightly.20261029.1, canary 0.4.3-canary.20261030.1, canary 0.4.3-canary.20261103.2, stable 0.4.3): canary install takes the newest canary, a newer nightly over an older canary, and a newer stable; nightly install never takes canary even when it is the newest; stable takes only stable;
  - switching down: canary build with a nightly follow and only an older nightly => no offer, `waitingForNewerThanInstalled`; add a newer nightly => offered; same for stable;
  - no downgrade: installed newer than everything, an old tag replayed; installed equals candidate;
  - wrong-channel manifest refused: nightly release with a canary-signed manifest (and the reverse), canary release with the standard pair, manifest without `channel`, `releaseVersion` mismatch, tag mismatch;
  - signature still required: tampered manifest bytes, wrong key, missing `.sig`, on a canary release;
  - preferences: migration from the old bool file (true/false), new file, unknown string, corrupt file, both keys written, a concurrent `checkForUpdate` during load uses the saved choice;
  - switching during a check drops the stale result and re-checks; download refuses a release not allowed by the current choice; the switch is refused during a download;
  - 40 canary releases on top of one nightly: with `per_page=100` the nightly is still found; also assert the request carries `per_page`;
  - a copy of a real manifest (v0.4.2) as fixture parses and passes the channel check.
  Sabotage: remove the channel equality check; allow canary in nightly's allowed set; drop the epoch discard; read preferences without the shared future; remove `per_page`.
- `test/release_channel_script_test.dart` (new, the CI check for `release.yml`): runs `bash tool/release_channel.sh` over a table (`v0.4.3-canary.20261103.1` => canary/prerelease; `v0.4.3-nightly.20261029.1`, `v0.4.2`, `v0.4.3-rc.1` as before; rejects `v0.4.3-canary.1`, `v0.4.3-canary.20261103.1-debug`, `v0.4.3-canary-nightly.20261103.1`, `v0.4.3-canary.20261103`); asserts `release.yml` calls the script, passes `--channel` to both manifest tools, uses `make_latest: false` for pre-releases, and has no inline `case` left; runs the manifest tool end to end on a temp dist with a test key (`--channel canary`) and checks the signed `channel` and the `.canary.` file names, and that a mismatched `--channel` exits non-zero. Skipped where `bash` is missing. Sabotage: change the script to treat canary as nightly; drop `--channel` from the workflow.
- `test/problem_report_test.dart` (new): a fixture snapshot built from a real `ErrorHistory`, real `CrashRecord`s and a controller-built `ReportInputs` after a send over a failing fake transport with a unique message text. Assert: the message text, the identity private key, the vault key and the fake access token are absent; no run of 24 or more token characters survives in the free-text sections; emails, Matrix ids, `.onion`, URL queries and home paths are masked; `subject` and `log` entries are absent; transport section has only the allowlisted words; header has version, build, channel, platform; caps hold with 5000 hostile entries (size and time bound); locked-vault inputs still produce header and crash sections; nothing in the builder touches the network (no `HttpClient` factory is taken). Sabotage: turn redaction off; add `address` to the transport section; include `log` entries.
- `test/update_channel_picker_test.dart` (new, small): three rows, disabled while checking, the confirm dialog on switching up, the waiting note, and the canary banner only on canary builds. Widget logic only (fast lane).
- Existing tests that read `receiveUnstableUpdates` keep passing through the compatibility getter; `flutter analyze` must stay at the 28 baseline issues.

Strict fakes: the release server fake above is the only one this change depends on. The ratchet, relay and carrier fakes are not involved. "Lab check needed": no; the updater and workflow change need a real run instead (below).

Real-run checks for the maintainer (not done by me): dispatch `release.yml` for one real `v0.4.3-canary.YYYYMMDD.1` after the code is in, then check that (a) the release is a pre-release and not "latest", (b) it holds the `.canary.` pair and no standard pair, (c) an installed nightly does not offer it, (d) an installed canary does, and (e) the prune step is a no-op below 10 canaries. Android in-place update canary => nightly needs a device.

### 10. Order of work after approval

1. Strict release-server fake (own commit).
2. `release_order.dart` + `build_info.dart` + their tests.
3. `update_service.dart` (preferences, selection, verification, race fixes) + tests.
4. `release_channel.sh`, `release.yml`, the two manifest tools + script test.
5. `problem_report.dart`, `CrashCatcher.thisRun`, source audit + tests.
6. UI hooks in `main.dart`, picker, banner, report screen, l10n in six languages, widget test.
7. Full `flutter test` once, `flutter analyze`, push, Opus review round, handoff.

## Progress log

- 2026-11-03: read PLAN_AGENTS.md and this plan; read the code listed in the design note; wrote the design note. No code written. Waiting for the design review.
- 2026-11-03: design review passed with changes (see "Review changes" above); all folded in.
- 2026-11-03/04, branch agent/canary-channel (commits, oldest first):
  1. f582ea4 strict fake release server (own commit, as the pitfalls ask): paged list (per_page, default 30), release objects of realistic size (a page of 40 is about 1.3 MB, over the old 1 MB cap), signed channel and releaseVersion, per-line manifest names, signature/pair/gate switches.
  2. 50de2df `UpdateChannel.canary` (appended), `canaryFeatures`, `lib/src/release_order.dart` (classifier + one lexicographic order). Sabotage-checked: drop the date compare, reverse the line rank, let canary into nightly's lines, drop the flag check: each makes a test fail.
  3. 42f5679 + analyzer nits: `UpdateService` (channel choice, order, signed channel, canary pair, versionCode wait, epoch/stale-check discard, shared preference load, chained writes, `per_page=40` with a 4 MB list cap). Sabotage-checked (11): channel equality, epoch discard, shared load future, per_page, Android code, canary names, cross-pair refusal, legacy-canary rule, waiting flag, releaseVersion check, switch-during-download.
  4. 89bc35c release pipeline: `tool/release_channel.sh` (one rule + guards + versionCode), `tool/release_channel_lib.dart`, both manifest tools require `--channel` equal to the script's, canary pair names, `release.yml` changes, `test/release_channel_script_test.dart` (runs the script, reads the workflow, runs the signing tools end to end). Sabotage-checked (8): treat canary as nightly, drop --channel from the workflow, drop make_latest, drop the other-pair refusal, drop the stable-core guard, skip the tag/channel check, canary code tail, drop `--exclude` in the notes.
  5. 2cc8f2a problem report (`problem_report.dart`, `problem_report_sources.dart`, `CrashCatcher.thisRun`, the `_envelopeProcessingError` FormatException fix) + tests, including a controller fixture in `test/messenger_controller_test.dart`. Sabotage-checked (8): redaction off, log kept, full text instead of first line, deny-list off, size cap off, IPv4 off, contacts out of the deny-list, first-line rule off (controller fixture).
  6. aa088cb UI: picker, banner, Report a problem screen and tile, crash-dialog button, l10n in six languages, `test/update_channel_picker_test.dart` (5 sabotage checks; the busy guard in `onChanged` is redundant with the disabled tiles and is not separately provable).
- Decisions I took where the plan was open: the canary banner is not shown on debug builds; `setReceiveUnstableUpdates(bool)` stays as a compatibility wrapper; the same channel chosen again is a no-op; "Share" = Copy + Save to file; `--today` of the tag guard is the UTC+1 date.
- `fmt_mine.py` reformatted most of `lib/main.dart` when I ran it (as the warning says); I reverted that and applied the main.dart hooks by hand. `git diff -w` on main.dart shows only the hooks.

## Handoff

Branch `agent/canary-channel` (pushed), base 7fc3f7e, nothing newer on origin to merge. Working tree clean at aa088cb.

**Checks**
- `flutter analyze`: 28 issues, the baseline; none added.
- Full `flutter test` (log `canary-fulltest.log` in the worktree, run under flock): 2326 passed, 1 failed, the known local-only "native Iroh direct contact adding works without LAN or any relay".
- `debug.yml` run 41721238551 on the branch: success (43 min).
- No Rust changed, so no rust-tests run. No reviewer agent was started; the Opus review round is the main session's.
- Sabotage checks are listed in the progress log (about 35, all caught; the busy guard in the picker's `onChanged` is redundant with the disabled tiles and not separately provable; the epoch guard inside `downloadAndApplyAvailableUpdate` is unreachable in tests because a switch clears the offer first, so only that clear is tested).

**Pitfalls**: checked all 20. Applicable: 3 (no timers; the re-check after a switch is a single microtask, dispose-guarded), 6 and 12 (UpdateService adds a few scalars; report capped at 256 KB, 400 errors, 64 crashes, 2000 deny entries; `CrashCatcher.thisRun` 32; canary pruning keeps 10), 9 (nothing offered or downloaded before signature, tag, version and channel checks), 11 (follow-up check starts after `_checking` clears), 14 (`canaryFeatures` is UI/client only; nothing on the wire), 17 (a failing release fails the check visibly; the prune step is continue-on-error), 18 (preferences file keeps the old key; nothing deleted; prune only touches canary releases and keeps tags), 19 (report built on tap in an isolate; picker reads cached getters), 20 (fixed tags and clocks in all tests). Not applicable: 1, 2, 4, 5, 7, 8, 10, 13, 15, 16 (no message path, send, lease, limiter or vault write touched).

**Changes to your design note's plan that you should know**
- Deployed relay supervisors/install script read the first 20 releases and `RELEASE-MANIFEST.json`; hence the separate `.canary.` file pair and at most 10 canaries kept.
- The release list is 1.3 MB for a page of 40 (fake serves realistic size), so it has a 4 MB cap and `per_page=40`.
- `release_channel.sh` is the only tag-to-channel rule; both manifest tools call it and require `--channel` to match; `release.yml` uses its output for the builds, the Android `--build-number`, the signed channel and `androidVersionCode`.
- Tag guards read the existing tags via `git ls-remote` in `prepare`.

**Call-site audit (error history, non-log kinds; the 222 `appendDebugLog` sites are kind `log` and excluded from the report)**
| site | interpolates | treatment |
| --- | --- | --- |
| main.dart `Automatic run failed` | `$error` | debug builds only; first line + redaction |
| main.dart crash sink | crash text | full text only in the crash section (redacted, context too); error history copy first line |
| controller route test / report (4073, 4096, 4189) | contact alias, `$error`, report text | alias in deny-list; first line |
| controller route re-check (4341) | alias, error, subject | subject dropped from report |
| Tor (5750) | error, bounded 300 | redaction |
| email moved/could not move (8962, 8967) | server host, `$error` | server in deny-list (carrier address halves) |
| vault/receipt saves (21131, 27788, 27961, 42167, 42172) | `$error` (paths) | path/IP patterns |
| receive Dropped (21589) | kind, message id, short sender id, processing error | FIXED at source: a `FormatException` no longer carries its source excerpt (could be decrypted message JSON); other errors bounded 180; first line + redaction |
| send found no route (31754) | alias, short id, last route error | alias/hosts in deny-list; patterns |

**Known limits**: transport states come from public getters only (carriers, Matrix, local relay, beacon); Iroh/LAN/relay-registry states are private to the controller and not in the report. Redaction is a net; the preview is the user's check. Crash records dismissed on stable are gone (unchanged).

**Release notes draft (plain text)**: "New: you can choose which updates Conest takes, Stable, Nightly or Canary, in Settings, Updates. Canary gets every new feature and fix first and may break. Switching back later waits for a release newer than your build. New: Report a problem makes a text file with the version, errors and crash records for you to read, copy or save; Conest sends nothing."

**Review round (Opus, at aa088cb: passes)**, fixed forward: (1) crash records no longer carry a `FormatException` source (`describeError` in the catcher; the report keeps only a record's first line and its stack frames; frame lines like `a.dart:10:3` are no longer mistaken for host:port). (2) The build's default is saved as `"chosen": false`; a canary build ignores such a saved channel, so a sideloaded canary no longer follows a nightly install's default. Accepted LOW: after a stable release a canary may wait up to a day for a nightly of a later date (the order is date-based).

Release notes, extra line: "Android version codes now come from the release tag; a build made outside the release pipeline cannot install over a release. Never uninstall to install such a build, since that removes your data."

**Device checks / real-release checks (yours, after merge)**: dispatch `release.yml` for one `v0.4.3-canary.YYYYMMDD.1` from the canary branch and check: pre-release and not "latest"; only the `.canary.` pair; an installed nightly does not offer it; an installed canary does; the prune step is a no-op below 10 canaries; Android in-place update canary to nightly on a device (versionCode derived from the tag: 306201-style codes are far above the current +59; keep the pubspec build number out of it). Lab check needed: no.

**Blocked**: nothing.
