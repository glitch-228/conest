# M29: groups by account (D1)

First read `PLAN_AGENTS.md` in full (the shared rules: Lanes, Design note first, Known pitfalls, Strict fakes).

- Worktree: `.worktrees/agent-m29`
- Branch: `agent/m29-groups-by-account`
- Base: `integration/g7-g8` (7fc3f7e). It becomes feature/matrix-client after its gate.
- **Lanes:**
  - **Careful:** the group membership model, authorization, wire changes and capability, delivery.
  - **Fast:** the UI. That means the group settings switch, members shown as accounts, the "device was replaced" notice and the pending-device approval screen.
  - Do the careful core first. The UI parts may go to `canary` separately once the core is merged.
- **Start with the design note** in this file (approach, invariants against Known pitfalls 1–20, failure cases, tests and strict fakes). Then stop and report. Implement after the review passes.
- **Background:** the maintainer's plan `<private-plans>/plans/velvet-seeking-walrus.md` (read only), section "D1. Groups by account (M29d, `groupAccountsV1`)" under "Designs (user decisions 2026-10-30)". It is the agreed design; summary below.

## User decisions (2026-10-30)

- **Membership is by account** when the member has one (several devices), and by device otherwise, as today.
- **A device-only member who becomes an account** (links a second device, or upgrades) has its entry replaced by the account automatically.
  - A group can instead require the creator's or an admin's confirmation. This is a group setting; the default is automatic.
- **Delivery is hybrid.**
  - Over free, fast routes (LAN, direct Iroh): to every device of a member account.
  - Over slow or paid routes: to one gateway device per account, which passes it on to its siblings.

## Today

- Membership is device-based and admin-signed: `GroupRecord` (`ownerDeviceId`, `adminDeviceIds`, `memberDeviceIds`, `GroupMemberProfile`s with accountId, deviceId and keys) in a DAG (`lib/src/group_membership_history.dart`: `import`, `_adminUpdateAllowed`, `canReceive`, `canForward`).
- Accounts have a signed `AccountDeviceList` (account key → device certs, revocations, monotonic version) and an `AccountUpgrade` proof from M29a.
- Mirrored groups through own devices (`_groupsToMirror` / `_mayMirror`) are a workaround this replaces.
- `electGateway` exists in `lib/src/transfer/gateway_election.dart`.

## Design (from D1; the note refines it)

1. **`memberAccounts` in the membership record:** accountId, account public key, role (owner, admin, member) and the device-list version admitted. Roles belong to the account. Device-only members stay in `memberDeviceIds`.
2. **Device lists in the group:** an account member's devices are those in its newest signed `AccountDeviceList` the group has seen.
   - Lists are carried as group-history side records, verified against the account key in the membership.
   - Only higher versions are taken, and revocations are kept for good.
3. **Authorization:** an event by device D is valid if D is a device-only member, or is in an account member's list and was not revoked before the event's lamport. `canReceive` and `canForward` resolve the same way.
4. **Joining:**
   - **automatic:** a newer device list adds devices with no admin step, and a revoked device leaves every group at once;
   - **confirm:** a new device stays pending until an admin device approves it, through an ordinary admin-signed change.
5. **Upgrade:** an `AccountUpgrade` proof (signed by the old device key and the account key) lets any member publish "device X is now account A". Its entry is replaced, roles kept. Groups set to confirm wait for an admin.
6. **Older members** (without `groupAccountsV1`, appended): every record also carries the derived `memberDeviceIds`.
7. **History:** sibling devices see the account's history since the account was admitted.
8. **Delivery:**
   - **gateway:** `electGateway` per member account (reach and route scores), published as a hint;
   - **pass-on:** the gateway passes messages on through own-device sync, exactly once;
   - **fallback:** senders go direct when no ack comes within the escalation interval.
   - This replaces the mirroring workaround.
   - Own devices become real group-file providers.
9. **Group parity:** this milestone is about groups. Also check that 1:1 behaviour is untouched.

## Tests (strict fakes; each sabotage-checked)

- **Accepted and refused events:**
  - a second device of an account member posts, and the post is accepted;
  - a revoked device is refused;
  - a forged list (wrong account key, rollback) is refused.
- **Upgrades:** a device-to-account upgrade replaces the entry, automatically or by confirmation.
- **Old apps:** an old app sees the derived device list.
- **Gateway delivery:** reaches the siblings exactly once; the fallback works when the gateway is away.
- **History visibility:** for a sibling.
- **Group files:** an own device serves group files.

Opus security review: the design note first, then one code review round. Only HIGH or data-loss findings block.

## User decisions (2026-11-03, on the design note's open points)

- **Point 4, a new device of an admin account:** it reads and posts as the account at once, but may change membership or roles only after **24 hours**, the same delay accounts use for adding devices (rule R1). After that it is a full admin; no approval is needed.
- **Point 2, rule G1:** accepted. A group whose owner or an admin runs an old app stays device-based until they update, then switches by itself.
- **Point 6, delivery to a member account:** the member counts as **delivered when any of its devices has the message**. Delivery **keeps going to the member's other devices until one of them has read it**, through the gateway or directly per the hybrid rule. Once any device reads it, the remaining sends to that member stop; the read reaches the other devices through own-device sync. Read and delivered marks follow G7's rules (store is not delivery; read-through only over confirmed messages).

- **Point 15.1, owner offline** (user, 2026-11-03): after 7 days with no word from the owner's devices, an admin may **fork the group**. If a fork is not feasible, an admin steps in after 7 days instead.
  - **The fork:** a new group with the same title, owned by that admin, which invites all current members. The old group stays as it is and becomes read-only history, linked from the new one ("continued in …"). The old group's authority rules don't change, so no deputy takeover protocol is needed.
  - **Members:** they see "<admin> continued this group" and join with one tap (or automatically for own devices).
  - **If the owner returns:** they see the fork and can join it, or keep the old group.
  - **The fork is a fast-lane UI flow** on top of existing group creation and invites. It may land after M29's core.

## Design note

Status: design note rev 2 (after the Opus design review, 2026-11-03): sections 2-4 and 8.3 rewritten for the short re-review. No code written.

### 0b. Rev 3: changes from the Opus re-review (2026-11-03). These override sections 1-15 where they differ.

**HIGH**
- **N1.** A record's author is refused if it is in `revokedAt(incoming)` (the union of `revoked` over every parent's ancestry and every list the incoming record pins), even when the authority record still projects it. This closes "revoked owner signs a multi-parent resolution and hands ownership to an accomplice (R11a)". Test: a thief owner's resolution is refused.
- **N2.** No local cap may refuse a record. Lists referenced by retained records are kept unconditionally; the byte cap evicts only unreferenced lists (1.4, pitfall 13). The owner's automatic re-pins are rate-limited per account: at most one per debounce window and only when the effective set or the revocations changed. Test: cap pressure never refuses a record (permutation test plus a filled store).

**MEDIUM**
1. The resolved view drops projected devices that are revoked or compromised in the view (no sends, not recipients per E1); E3.1 rejects them on compromise too.
2. Cutoffs: the `publisher` flag cannot be verified and is dropped. The provisional cutoff is the minimum over cutoffs from non-revoked siblings; the DAG checkpoint replaces it once the owner's revocation pin lands.
3. Identity pinning uses a per-record identity map over the whole ancestor set (union of the parents' maps, cached), because the journal keys author chains by device id (`_checkChain`).
4. R12 bans re-admission only for keys with R9 compromise evidence. An ordinary removal or leave allows re-admission with a new `admission`.
5. Chain rule without holding: pull the cutoff event by id, walk `previousEventId` with `events(ids)`; drop below-cutoff events of revoked authors that arrive by ascending sync unless they are the predecessor being walked to; cache the chain's id set for `canReceive`; an anchored event replaces a fork event imported earlier instead of hitting the `StateError` in `_checkChain`.
6. "Byte-equal `payload['group']`" compares the membership fields only (`memberAccounts`, projection ids, roles, owner, keys, digests) and allows owner profile-only refreshes that change none of them.
7. Pass-on: pokes coalesced per (sibling, group) carrying the newest lamport or a bounded id set; queued for every effective sibling and sent when it is reachable (or `needsCatchUp`); an author's own events reach its siblings by the same poke (the author's account is "own" for the author's other devices: the author device pokes its siblings after signing); a sibling that pulled sends its delivery receipt to the sender, so the next-device send of 8.2 goes only to devices without a receipt; the "keep sending until read" entries are bounded per message and device, with expiry.
8. Local send rule (not consensus): do not deliver new messages to devices or accounts admitted by a record whose author is revoked or compromised in the local view; show "added by a revoked device, waiting for the owner".
9. Re-arm the 24 h wake from the vault's first-seen times on restart and after cold mode; the owner's app re-checks revocation and compromise at signing time.

**Decisions**
- Owner as single automatic writer is kept. After 7 days of owner silence an admin may fork the group (fast-lane UI flow, after the core). In groups where every member is capable, a projected, non-revoked sibling of the same account may sign the revocation pin for its own account (R8), so a stolen admin phone loses power without the owner.
- Mutual revocation as the compromise signal is accepted; the account's own list publishing is serialized through account sync so honest forks almost never happen.
- Held events: no holding, walk by id (M5).
- `AccountUpgrade.accountId` equals the device's account id (verified, `createAccount`). A device-only member X that links into **another existing account** gets no upgrade and stays device-only (or rejoins).

---

### 0. Summary, and what changed after the design review (rev 2, 2026-11-03)

Grounded in: `group_membership_history.dart` (`GroupMembershipRecord.fromEvent`, `_import`, `_adminUpdateAllowed`, `_resolutionAuthority`, the departure fences, `canReceive`, `canForward`), `GroupRecord` / `GroupMemberProfile` (`models.dart`), `AccountDeviceList` / `DeviceCert` / `AccountUpgrade` (`account/account_model.dart`), `verifyAccountDevices`, `GroupHistoryCoordinator.prepareMembership`, `GroupHistoryReplica` (`group_history_sync.dart`), the journal (`group_history_journal.dart`), `_handleGroupMembership` / `_handleGroupMessage` / `_isAuthorizedGroupMembershipUpdate` / `_groupMemberContact`, `_groupsToMirror` / `_mayMirror`, the 1:1 own-device pass-on (`_syncReceivedMessage`, `_passOnDelayTo`), `gateway_election.dart`, and `EscalatingFanout`.

**Core idea (kept).** The signed record keeps the facts an admin must vouch for (`memberAccounts`, with a content-addressed pinned device list per account). Two views exist:

- **Signed view** (the DAG, on the wire, consensus): `GroupRecord` with `memberAccounts` and the *projection* (`memberDeviceIds` / `adminDeviceIds` / `memberProfiles` ... that old apps read).
- **Resolved view** (local, what the ~41 controller sites keep reading as `GroupRecord`): `resolveGroup(signed head, DeviceListView)`. It is a cache that can always be rebuilt.

**The rule that the review made central (H1): record acceptance is a pure function of the DAG plus the content-addressed lists the DAG pins by digest.** It never reads anything that depends on arrival order (the local list view, the clock, contacts, `_identities` as a global map). Whatever is not yet known gives a retriable `missingDeviceLists` / `missingParents` result, never a throw and never a permanent refusal. The arrival-order-dependent `DeviceListView` is used **only to decide message events** (a local, per-device serving and display decision that cannot split the DAG).

**Decisions folded in from the review and from the user (2026-11-03):**

- H1 pure acceptance; authors of records come only from the authority record's signed projection; revocation is a signed record that pins the revoking list and carries the cutoff in `checkpoints`; a revocation pinned in any ancestor is permanent; O1 needs DAG evidence and a deterministic tie-break.
- H2 old members cannot split off: while any member lacks `groupAccountsV1`, every record a new app produces passes the **unchanged old validator**; the golden test covers every record kind; O1 only when every member advertises the capability; only the owner changes the projected set of a non-member account; folds of an admin or moderator X by a non-owner project X only.
- H3 device ids and account ids are random strings and only a name: first pinned identity wins; a certificate that collides with a pinned or known identity is ignored; an account id known with another key is flagged unverified and never merged.
- H4 a revoked or excluded author's event is admitted only if it is the cutoff event or an ancestor of it on the `previousEventId` chain; imported backwards from the cutoff.
- H5 threat model: every linked device holds the account key, so a stolen device is a compromise of the account. Mutual revocation, or a revoked set at its cap, means "account compromised": no device of it is effective; recovery is "remove the account and admit a new key". Revocations are never refused for bytes.
- H6 pass-on works on the **signed history events** (all kinds), by a small poke that makes the sibling pull through the authenticated history sync; every account device that received from a non-own sender queues it, ranked, cancelled by `have`; a dropped pass-on triggers an event-driven catch-up. Legacy (history-less) senders use the 1:1 `rx` content path.
- H7 a content-addressed store of pinned lists, retained while any retained record references it, counted in the vault byte budget; the `AccountUpgrade` proof is embedded in the fold's `memberAccounts` entry (inside `group`, never a 6th payload key).
- User: **a new device of an admin account** has member powers (reads, posts) at once; the **owner's app re-pins it into the admin projection automatically 24 h after it first saw that device**. The 24 h is enforced by the owner's signing behaviour, deterministic in the DAG, not by verifiers (nobody can tell when a device was linked or which device signed a list).
- User: **delivery** to a member account counts as *delivered when any device has it*; sending to the member's other devices goes on until *one has read it*; per-device state stays internal.

**Other deviations from D1 (unchanged from rev 1, for confirmation):** the owner stays a device (`ownerDeviceId`); accounts mode is gated by G1 (the owner and every admin advertise `groupAccountsV1`, accepted by the user); device lists are not a `GroupEventKind` (old apps call `byName`); the derived device list for old apps is budgeted to 16.

**Single automatic writer.** To keep the DAG free of concurrent equivalent records (each would be a competing head that freezes history serving until the owner resolves), every *automatic* record (fold, re-pin of a list, revocation pin, 24 h admin re-pin, `confirmNewDevices` approval of the existing set) is signed by **the owner's app only**. Admins sign only explicit human actions (add, remove, approve, exclude, manual fold). Owner-signed records also pass the old validator through its owner shortcut, which makes H2 easy to hold. While the owner is away, nothing breaks: members' new devices already act through the `DeviceListView` for message events; only old-app visibility, admin powers and DAG-level revocation wait.

---
### 1. Data model

New file `lib/src/group_accounts.dart` (pure Dart, no controller, no I/O) holds the types and rules; the three big files get only small hooks.

**1.1 `GroupAccountMember`** (an entry of `GroupRecord.memberAccounts`, part of the signed group snapshot):

| field | meaning |
|---|---|
| `accountId` | the account's id (<=128 chars) |
| `accountKeyBase64` | the account's Ed25519 key. The only trust anchor for lists of this account in this group; it enters the DAG only inside a signed record. Never changes for an entry; a removed account key may not re-enter (derived from ancestors, 4.1 R12). |
| `role` | `member` / `moderator` / `admin`, plus `owner` for the owner's account. Roles belong to the account. `GroupMemberRole` is not extended. |
| `listVersion`, `listDigest` | the pinned list: `listDigest = sha256(canonical JSON of the AccountDeviceList)`, `listVersion` its version. Content-addressed, so the meaning of the record never depends on which list a member happens to have. |
| `admission` | digest of the record that first admitted the account (null in JSON = this record). Fixed for an existing account. |
| `approvedDeviceIds` | only when `confirmNewDevices` is on: the devices of this account an admin approved. Ids revoked in the pinned list may be pruned. |
| `excludedDeviceIds` | devices of this account an admin refused. Same pruning rule. Bounded 16 *live* ids. |
| `upgrade` | optional embedded `AccountUpgrade` JSON, present only in the record that folds a device-only member into this account (6). It stays inside `group`, so the event payload keeps exactly its 5 keys. |

`GroupRecord` gets two appended JSON keys, omitted when empty/false, so existing groups serialize byte-identically: `memberAccounts` (<=16 entries, unique `accountId`, unique account keys) and `confirmNewDevices` (owner-only bool). Members = device-only members + accounts <= 16; effective devices <= 16 per account, <= 256 per group (the existing `memberProfiles` bound).

**1.2** Device-only members stay in `memberDeviceIds` exactly as today.

**1.3 Projection (for old apps, and for admin powers).** The record's `memberDeviceIds` / `memberProfiles` / `adminDeviceIds` / `moderatorDeviceIds` also carry devices of each account. **The author of a record chooses the projection; validators do not recompute it.** They check (4.1 R4 to R7) that it is a subset of the pinned effective devices, within the 16-device budget, and that the role rules for old validators hold. `wireProjection(entry, list, budget)` is the producer's helper: certificate order, minus excluded, minus unapproved, round-robin under the budget with at least one device per account, preferring recently active devices; profiles are built from the certificates (`publicKeyBase64` = cert encryption key, signing key, `irohEndpointId` = cert's, which must equal `hex(signingKey)`). Roles: devices of an admin/moderator account are projected into `adminDeviceIds` / `moderatorDeviceIds` **only by the owner** (R7). A device that is effective but not projected is a *sibling*: it acts for message events (3.3) and has no part in records.

**1.4 Two stores, kept apart.**

- **`PinnedListStore`** (content-addressed, vault, **shared per account across groups**): `digest -> AccountDeviceList JSON`. Retention (H7): kept while any retained membership record (in any group) references the digest, plus the highest verified list of each account for the `DeviceListView`. Referenced lists are never evicted; unreferenced ones go oldest first when the byte budget is hit. A list is <= 16 certificates (about 1 KB each) plus a revoked map (<= 1024 ids, about 60 KB worst case); typical size is a few KB. Rebuilding the DAG after a restart (`GroupHistoryReplica.open` imports retained proofs in order) depends on it; if a referenced list were missing that rebuild already throws "missing a dependency", so the retention invariant is tested (13).
- **`DeviceListView`** (per group, local, arrival-order independent by construction, only for message events and for `resolveGroup`): per account `current` (highest verified `version`, ties by smaller digest), `revoked` (union of the revoked maps of every verified list seen, plus every revocation pinned in the DAG), `cutoffs` (3.4), `compromised` flag (3.2). It is a deterministic function of the *set* of verified lists seen, so two devices with the same set agree whatever the order.

**1.5 Wire objects (`lib/src/group_device_wire.dart`)**, in the capability-gated envelope `group_devices` and as an optional extra field (`lists`) beside `proof` in `group_membership` payloads and in membership history pages (old apps ignore unknown keys; the signed event stays as is):
- `list`: `AccountDeviceList.toJson()` (self-authenticating);
- `cutoff`: `{groupId, accountId, deviceId, sequence, eventId, listDigest, publisher, signerDeviceId, signature}`, signed by the signer's device key over `conest.group-device-cutoff.v1\n` + canonical JSON;
- `announce`: the sender's own `GroupMemberProfile` (route hints, carrier addresses, capabilities), accepted only for the sender's own device id and only if its keys equal its certificate's;
- `gateway`: hint (8.1), accepted for account A only from an effective device of A;
- `poke` / `catchup`: pass-on (8.3).
Parsed as strictly as `GroupHistoryEvent.decode`: a message <= 256 KiB; <= 16 lists, <= 64 cutoffs; ids <= 128; unknown top-level keys dropped; any `FormatException` drops the item.

**1.6 Capability.** `ApplicationCapability.groupAccountsV1` already exists (append-only rule kept); only its comment changes. It is a fact about the app, advertised in the group profile and the contact exchange. A member without it keeps the device-only behaviour (pitfall 14).

---
### 2. Resolution: `resolveGroup(head, view, localIdentities)`

Pure given its inputs; no clock, no I/O. It builds the local resolved `GroupRecord`; it never feeds back into record acceptance.

1. Start from the head's signed record (device-only part and projection, as signed).
2. For each `memberAccounts` entry A: `effective(A) = ( view.current(A).devices  U  pinned(A).devices ) - view.revoked(A) - excluded(A)`, intersected with `approved(A)` when `confirmNewDevices`; certificates that fail the keys-equal-profile checks are out. If `view.compromised(A)` then `effective(A) = {}` (H5). A device that is in the projection is always listed with the keys of the *projection's* profile (the DAG's identity wins; a certificate with other keys for that id is ignored, 3.5).
3. **Local identity guard (H3).** A certificate whose `deviceId` equals a known local contact's device id (or this device's own id) with different keys is not effective locally and is flagged "unverified device"; `_groupMemberContact` never sees it. An entry whose `accountId` equals a known contact's account id but whose account key differs from the contact's is marked "unverified account": shown as such, never merged with the contact, never given the contact's trust or lists.
4. A device id is effective for at most one member. Inside a record this is a refusal (R6); in the view it means "effective for neither" until a record removes one claim.
5. Output: one `GroupRecord` whose device fields hold the projection plus effective siblings (profiles from certificates, merged with the device's own `announce`), `memberAccounts` kept, `mirroredVia` cleared for any device now effective.

Recomputed on a record change, a view change and vault load; cached per `(head id, view.epoch)`; the controller reads the cache (pitfall 19).

---

### 3. Side records: acceptance rules

Side records never decide record acceptance. They decide message events and the resolved view.

**3.1 Pinned lists (record side).** A list becomes *pinned* only because an imported signed record names its digest. `PinnedListStore.put(list)` stores any parsed list by digest (the digest is recomputed from the content, so a wrong digest is simply a different key); it needs no key and has no effect until a record references it. Verification happens in the record import (4.1 R2) against the key *in that record's entry*, once per `(digest, key)`, cached.

**3.2 `DeviceListView` (event side).** A list of account A is offered to the view only if A has an entry in the current head and `list.verify(entry.accountKey)` holds (signature, every certificate with its device proof, no duplicate, no revoked device listed, <= 16 devices). The key is never taken from the list or the sender. Then:
- `revoked(A) |= list.revoked`, for any version. A revocation pinned in any ancestor of the head is also in `revoked(A)` and permanent.
- `current(A)` = the highest version seen, ties by the smaller digest. **No step rule**: in a group, a version jump protects nothing (whoever holds the key can publish any list, H5) and a step rule could not converge between members with different views. A lower or equal version never adds or removes a device; it only contributes its revocations. That is the rollback defence.
- A device in `revoked(A)` is never effective again.
- **Compromise (H5).** `compromised(A)` is set when two verified lists La, Lb of A exist such that La lists a device that Lb revokes and Lb lists a device that La revokes (mutual revocation, a fork where each side revoked the other), or when `revoked(A)` reaches `maxRevokedDevices` (the cap cannot hold the truth any more). Then no device of A is effective (fail closed); admins see "Alice's account needs to be removed and added again". The flag is a function of the set of lists seen and never clears while those lists exist. Recovery: an admin removes the account (4.1, departure fences apply), then admits the person with a new account key (or as a device-only member); the old key can never re-enter (R12).
- **Byte caps.** Revocations are always merged: they are kept as a per-account id set (<= 1024, plus the flag above), outside every byte cap. Caps apply only to certificate bodies (the lists), and refuse a *new* list body, never a revocation (13).

**3.3 Sibling effectiveness, and joins.** Automatic mode (default): a sibling (a device in `current(A)`, not revoked/excluded, not in the projection) acts for message events as soon as the view holds its list. It reaches the view because the account's already-effective devices announce the list in `group_devices` (4.5). Confirm mode (`confirmNewDevices`): only projected (approved) devices act; siblings stay pending and are shown to admins.

**3.4 Cutoffs (event side; H4).** A cutoff says "the last event of device D that still counts is (sequence, eventId)".
- The authoritative source is the DAG: `checkpoints[D]` of a record that removed D from the projection (revocation pin, exclusion, account removal), the existing departure fences (`_departureCheckpoint`, `departuresMissingCheckpoints`). Owners and admins may also supply one through the `checkpoints` of any record they sign.
- For a device that was never projected, a `cutoff` side record is used: verified (signer is a non-revoked device in a verified list of the same account whose `listDigest` revokes D, signature, `deviceId` in `revoked(A)`). **The first cutoff wins; a later one replaces it only if it is lower and has `publisher = true`** (signed by the device that issued the revoking list). No "minimum of any later sibling". A DAG checkpoint overrides any side cutoff.
- No cutoff known for a revoked author: fail closed (events held, 3.6).
- **Chain rule (H4).** A revoked or excluded author's event is admitted only if it is the cutoff event or an ancestor of it on the `previousEventId` chain. The journal imports such an author's events *backwards from the cutoff*: an event below the cutoff is held (not indexed, not projected, not served) until a held-and-admitted successor names it as `previousEventId` (`_checkChain` today only checks neighbours it holds, which a backdated fill-in would pass). Holding is bounded (3.6). Sequence number alone is never enough.

**3.5 Identity pinning (H3).** Device ids and account ids are random strings; they name, they do not prove. Rules:
- Pure, in the DAG: a record is refused if a device id appears with different keys than in any *parent* record (this replaces the global arrival-ordered `_identities` map, with the same effect on a linear history and a deterministic result on a DAG), or in two entries, or both device-only and in an account.
- A certificate in a pinned list for a device id already present in the signed identity of any ancestor with other keys (signing key, encryption key, Iroh id) makes the record that pins it refused; in the view such a certificate is ignored.
- Local only: contacts and own identity (section 2, step 3).

**3.6 Parking (pitfalls 4, 12, 13, 17).** Anything that cannot be decided yet is parked on the device and the lease acknowledged: envelopes from an unknown sibling (the held-envelope pattern: sealed bytes kept, replayed when the list arrives), cutoff side records before their list, a revoked author's events below the cutoff before their successor, a record with `missingDeviceLists`. Bounds: <= 64 items and 512 KiB per group, 2 MiB in all; 7-day expiry; attempt cap with backoff; the oldest goes first; a failing head rotates to the back; cleared on dispose, vault reset and group removal. Replay is triggered by the arrival of the missing anchor, never by a poll.

---
### 4. Authorization: the exact checks

#### 4.0 Principles

1. **Record acceptance** (`_import`) is a pure function of: the record, its ancestor closure, and the lists whose digests the record and its ancestors pin. No arrival order, clock, contact, view or global map.
2. **Unknown is retriable, not refused.** Results: `accepted`, `duplicate`, `missingParents`, and the new `missingDeviceLists` (carrying the digests). A `FormatException` is thrown only for refusals that are pure (a bad signature, a wrong digest, a rule broken by the content). `_import` must not throw for anything that depends on what has arrived (today `group_membership_history.dart:249,280-289` throws on some of these; those spots are made pure or retriable).
3. **The author of a record is looked up only in the authority record's signed projection** (`authority.group.memberProfileFor`, `ownerDeviceId`, `adminDeviceIds`), exactly as today. A sibling that is not projected cannot sign a record. The signature is verified against the *profile's* signing key from that record.
4. **The side-record store is used only for message events** (4.3).

#### 4.1 Record import: rules R1 to R12

`fromEvent` gets the pure shape checks; `_import` the rest. `ancestors(R)` and `revokedAt(R, A)` (the union of `revoked` of every list pinned by `R` or an ancestor, per account) are cached like `_ancestorCache`.

- **R1 shape.** `memberAccounts` parsed with `TypeError`/`ArgumentError` mapped to `FormatException`; <= 16 entries; unique account ids and keys; keys 32 bytes; `listVersion` in 1..`maxDeviceListVersion`; digests hex; id lists <= 16 live entries; `confirmNewDevices` a bool. `payload.length == 5` unchanged. The old `activeMemberDeviceIds.length > 16` check now applies to the *projection* (so the old validator and this one agree).
- **R2 pinned lists.** For each entry the list for `listDigest` must be in the store, else `missingDeviceLists`. When present: `sha256(canonical(list)) == listDigest`, `list.accountId == accountId`, `list.version == listVersion`, `list.verify(accountKey)`. Any failure is a pure refusal (the content is fixed by the digest).
- **R3 gate G1.** If `memberAccounts` is non-empty, the record's `ownerDeviceId` and every `adminDeviceIds` entry have a profile advertising `groupAccountsV1`.
- **R4 projection is a subset.** For every entry, the projection devices carrying that `accountId` are a subset of `effective(entry) = pinned.devices - revokedAt(R, A) - excluded`, intersected with `approved` in confirm mode, and each profile equals its certificate (account id, device id, encryption key, signing key, Iroh id). If the account is in `compromised` state per the DAG (R9 evidence), the projection of it is empty.
- **R5 old-validator compatibility (H2).** The record passes the **unchanged old rules** on its projection: the 16-device cap, `admissions` over exactly the projected active devices (`incoming.id` for a device that is new in this record, the parents' value otherwise), roles only for projected active devices, and `_adminUpdateAllowed` for non-owner authors. Concretely, a non-owner author may:
  - add an account as `member` with a projection of devices all projected as `member`;
  - remove an account whose role is `member` or `moderator` (its whole projection leaves; `canRemoveMember` semantics);
  - in confirm mode, add ids to `approvedDeviceIds` (their devices enter the projection as `member`) or to `excludedDeviceIds` (they leave it), for `member`-role accounts;
  - re-pin a `member`-role account to a list with a strictly higher `listVersion` (same digest = no change), adding devices only as `member` and dropping revoked ones;
  - **fold** a device-only member X into an account (R10). For an X of role `admin` or `moderator`, a non-owner's fold projects **X only** (siblings would be new devices with a non-member role, which old validators reject); for an X of role `member` it may project the account's effective devices.

  A non-owner may **not** change `role`, `accountKey`, `admission`, `confirmNewDevices`, `ownerDeviceId`, the title, history visibility, or the projected set of an `admin`/`moderator`/`owner` account (**only the owner changes the projected set of a non-member account**). The owner is unrestricted by `_adminUpdateAllowed` (the old owner shortcut) but still bound by R6, R8, R9, R11, R12.
- **R6 no collisions.** A device id appears in at most one of: device-only members, the projection of one account; a certificate id never equals a pinned id with other keys (3.5).
- **R7 admin powers only by the owner.** `adminDeviceIds` / `moderatorDeviceIds` may gain a device only in an owner-signed record, and only a device that is in `effective(entry)` of an `admin`/`moderator`/owner account. This is the 24 h re-pin: the owner's app signs it automatically 24 h after it first saw that device (5); verifiers do not check the 24 h, they cannot.
- **R8 revocation (H1).** If a pinned list revokes a device that is in the authority's projection, the record must drop it from the projection (R4 forces this) and carry the device's cutoff in `checkpoints` when the signer's journal has an event of it; if not supplied, the existing fallback (`_departureCheckpoint`: a later record supplies it, meanwhile new-carried events are rejected) applies. A revocation pinned in an ancestor stays: no later record may project the device, list it as effective, or approve it. The revoking record is owner-signed by default; an admin can sign it for a `member`-role account by the R5 re-pin rule.
- **R9 compromise evidence.** An account is *compromised in the DAG* when two lists pinned in ancestors-or-self are mutually revoking or one pinned revoked set has reached the cap. Its projection must then be empty and it can only be removed (R12).
- **R10 fold.** A device-only active member X in the parents becomes an account entry only if the entry carries `upgrade` with `AccountUpgrade.verify(accountId, X.deviceId, X's pinned signing key from the parent profile)` and `upgrade.accountKey == entry.accountKey`, the pinned list contains a certificate for X whose keys equal X's pinned profile, the entry's role equals X's role, `admission` equals X's admission from the parents, and X's device-only entry is gone. X's projected profile stays byte-identical to the parent's (so the old validator's `_sameIdentity` holds). To verify at implementation: the upgrade's `accountId` is the device's existing account id (M29a); if the account id ever differs from X's profile account id the fold cannot be old-compatible and is allowed only when every member advertises the capability. Confirm-mode groups: only an admin or the owner signs a fold; automatic groups: the owner's app does.
- **R11 ownership (O1, H1/H2).** `ownerDeviceId` changes only (a) by the current owner (the old rule, plus the new owner is an existing member) or (b) by **O1**: the authority's owner account A has a pinned list (pinned in the incoming record, or already in an ancestor) that revokes `authority.ownerDeviceId`; the author is a projected admin device of A; the author is the **claimant**, the smallest device id among the projected admin devices of A not in `revokedAt` and not excluded; the record sets `ownerDeviceId := author`; **and every member profile in the authority record advertises `groupAccountsV1`** (an old validator rejects a non-owner ownership change, so with any old member O1 is simply not allowed; the group then needs the old owner or a re-creation). Competing O1 records (different claimants because different lists were pinned) are resolved deterministically: a multi-parent record resolves them only if its author is the claimant under the highest-version list pinned among the parents, and it pins that list. O1 evidence is in the DAG; no store, no clock.
- **R12 account removal and re-admission.** Removing an account is a removal like any other (an admin removes `member`/`moderator` accounts; only the owner an `admin` account; nobody the owner's); a missing `memberAccounts` key means "all removed", so it needs that authority. An account key that was in an ancestor entry and was removed can never re-enter. The departure fences (4.2) cover every device of the account.
- **R13 existing rules kept:** pinned identity (now per parent, 3.5), admission continuity (`entry.admission` equals the parents' for an existing account, all parents agreeing), ownership only to an existing member, redundant resolution parents, version = max(parent)+1, dissolved groups.
- **Confirm toggle.** `confirmNewDevices` changes only in an owner-signed record. Turning it **on** requires, in that same record, `approvedDeviceIds == effective(pinned)` for every account (all currently effective devices approved, so nobody is locked out by the switch). Turning it off clears the id lists.

#### 4.2 Departure fences generalised (H4)

`_departures` / `_isBeforeRemovalFences` treat the projection as today (a device in a parent projection but not in the record departed, with `checkpoints[device]`). New: an **account** that is in a parent's `memberAccounts` but not in the record departs with all of its devices, projected or not; the removing signer's `prepareMembership` collects a checkpoint for every author in the journal whose `authorAccountId` is that account (`journal.authors()` plus `authorHead`), and for every device the record revokes. Dropping a device from the projection only to fit the old budget is *not* a departure for the account (its events keep counting through R4's effective set); only the old apps see it as one, which is the accepted limitation (10). The chain rule of 3.4 applies to every departed author.

#### 4.3 Message events: `canReceive` / `canForward` (the store is used here only)

`membership` is the record the event references; `head` the current one.

- **E1 recipient.** `r` is a device-only active member of `head`, or in the projection of `head`, or a **sibling**: in `effective(A)` per the view for an account `A` in `head` (not in confirm mode). `head.admissions[r]` becomes `admissionFor(head, r)`: the old per-device value for a device-only member, `record(entry.admission)` for an account device.
- **E2 history visibility.** Unchanged logic with that admission: `sinceAdmission` requires `_isAncestor(admission.id, membership.id)` and `event.sequence > admission.checkpoints[author].sequence`, so a sibling sees the account's history from the account's admission, never earlier.
- **E3 author `d` with `authorAccountId a`:**
  1. `d` is in the projection of `membership` (device-only or projected account device) and not departed/revoked: the old check plus fences. The signature is verified against the *projection profile's* signing key.
  2. Else, `a` has an entry in `membership.group.memberAccounts`, the view has a verified certificate for `d` in `effective(a)` (not in confirm mode), and the keys are the certificate's: authorized. The signature is verified against the certificate's signing key, never against a key in the event.
  3. `d` revoked/excluded (per the DAG, or per the view for a device the DAG still projects): authorized only through the **cutoff and chain rule** of 3.4; otherwise not (fail closed, held).
  4. The author's account must still be a member of `head`, or removed with the usual fences (4.2).
- **E4 carrier.** `canForward` requires the carrier (a sibling gateway included) to pass E1 as a recipient, and both `canReceive` calls, as now.
- **E5 consistency.** The re-check `current?.id == head.id` after each `await` is extended with the view's `epoch`: a revocation, exclusion or compromise that lands while a signature verification yields makes the check fail (pitfall 9).
- **E6 projection rules.** `GroupMessageProjection.canMutate` and reactions compare **account** for account members: an edit or deletion by any effective device of the author's account is valid (`authorAccountId` equal, both authors passing E3); device-only members keep the device-equal rule. Reactions are one per account per emoji for account members.

#### 4.4 Record sending and the wire (MEDIUM 3)

- The only source of an account key or a list digest on the wire is a signed record that was imported. In `_handleGroupMembership`, for a group in accounts mode (or an incoming `memberAccounts`), the stored `GroupRecord` is derived **from the imported signed proof**, and `payload['group']` must equal the proof's `group` byte for byte (canonical JSON). If the proof is missing, fails, or differs, nothing is stored and the envelope is parked, not applied (today the code stores `payload['group']` even when the proof import fails; for accounts mode that path is closed).
- Records travel with their `lists` (extra field), and the membership history pages carry the lists for the digests of the records they return.

#### 4.5 Controller-side authorization

- `_handleGroupMembership` and `_isAuthorizedGroupMembershipUpdate` call the same shared rules (`group_accounts.dart`) as the DAG (one source of truth), on **resolved** `existing` and the incoming signed record; comparing a resolved `existing` with an unresolved wire `incoming` would read siblings as removed. `sameMembership` also compares `memberAccounts` and `confirmNewDevices`. `!incoming.memberDeviceIds.contains(me.deviceId)` becomes "me is in the projection or effective in an account".
- Every handler that awaits (decrypt, verify) **re-resolves membership after the await and before any side effect** (pitfall 9). In particular `_handleGroupMessage` (it reads `group` before `await decryptMessage`, ~26524-26540) re-reads `_groupById` and re-checks `hasActiveMember` for the sender and this device after the decrypt, before the history-order claim, the receipt queue, route marks and the notification. The same for `_handleGroupLeave`, `_handleGroupFilePart` and the call gates.
- `_isRevokedGroupMember` / `_groupMemberContact` treat a view-revoked or unverified-identity device as revoked (never prefer a contact over a certificate with other keys, H3).
- A message, leave or ack from a device that resolves to not effective gets no ack, no receipt, no cache update.
- **Leave is account-level.** A `group_leave` from any effective device of A removes A (all of its devices stop), by the same owner/admin follow-up as today. Removing only one device is a device-list matter (the user unlinks it).
- Gateway hints and `group_devices` list announcements for account A are accepted only from an effective device of A (hints) or a member device (lists, which are self-authenticating); an unknown sibling's first envelope is parked (3.6), and its first list is announced by an already-effective device of A.

---
### 5. Joining: automatic and confirm

**Automatic (default).** An account member's already-effective devices announce its newer list (`group_devices`) to the group when it changes (link, revoke, upgrade, start). Receivers verify it into the `DeviceListView` (3.2) and recompute the resolved view. A **new device of a member account** then reads and posts at once, for message events, with no record; it bootstraps the group from an own device (`group_state` with the proof chain and lists, imported through `importMembership`, trust the same as an accepted contact) and pulls history under E2. A **revoked device leaves every group at once**: its revocation is merged the moment any verified list carries it; its events beyond its cutoff stop counting, and sends to it stop.

**The DAG catches up through the owner's app (single automatic writer).** It signs, without asking:
- a **re-pin** of the account's newer list with the projection updated for old apps (member devices as `member`), after a short debounce (one timer per group, rescheduled only on events, cancelled on dispose);
- a **revocation pin** for a revoked projected device: new list pinned, device dropped from the projection, cutoff in `checkpoints` (R8);
- the **24 h admin re-pin** (R7): for a new device of an `admin`/`moderator`/owner account, the owner's app records the time it *first saw that device in a verified list* (vault, per group and device, bounded, cleared with the group). 24 hours later, on the next event or at the single scheduled wake for the earliest due device, it signs a record that pins the account's list and projects the device into `adminDeviceIds`/`moderatorDeviceIds`. If the device was revoked meanwhile, nothing is signed. Until then the device reads and posts but cannot sign records. Deterministic in the DAG; a verifier cannot and does not check the 24 h;
- the **fold** of an upgrade (6).
If the owner is away these wait; nothing is lost and message events already work. Admins may do the same by hand for `member`-role accounts (R5).

**Confirm (`confirmNewDevices`).** New devices of existing member accounts stay pending: not effective, no sends, nothing received, their events fail E3. Admins see "Alice's new phone wants to join"; approval is an ordinary admin-signed record (R5) adding the id to `approvedDeviceIds` (and to the projection as `member`); refusal adds it to `excludedDeviceIds`. A new device of an *admin* account is pending too, and approval by an admin gives member powers only; admin powers still need the owner's re-pin (R7). `confirmNewDevices` is owner-set, default off, and covers new devices of existing accounts and the fold; adding members is always an admin act.

**R1 (24 h) restated.** The delay is a product rule implemented by the owner's app, not a consensus rule. A hostile owner can skip it, which is the owner's right anyway.

---

### 6. Upgrade replacement (device-only -> account)

1. A device X that became an account announces to every group where it is a device-only active member and gate G1 is open: `group_devices` with the `AccountUpgrade`, the list containing X's certificate and its `announce`. Nothing is applied to the resolved view yet: **an account key is trusted only from an imported signed record** (4.4).
2. **Fold (automatic groups).** The owner's app verifies the upgrade against X's pinned signing key and the list against the upgrade's key, then signs a record that replaces X's device-only entry with a `memberAccounts` entry: key and list from the verified material, role = X's role, `admission` = X's old admission (X's history window does not change), `upgrade` embedded (H7), X's profile byte-identical. For a `member` X the projection may include the account's other effective devices; for an `admin`/`moderator` X, **every** fold (owner's or not) projects X only, and X's siblings get member powers at once and the admin projection through the 24 h re-pin (5), the same as any new device of an admin account. An owner X keeps `ownerDeviceId`.
3. **Confirm groups:** the same record, but only after an admin or the owner approves it ("Alice's account joins the group"). Until then X is a device-only member and the group works as today.
4. **Gate closed** (an owner/admin is on an old app): the upgrade is kept (bounded) and nothing applies; when the gate opens the owner's app folds.
5. Idempotent. A repeated upgrade, or one for a device that is no longer device-only, is ignored.

---
### 7. History visibility

- `historyVisibility` stays an owner-set group property. For a sibling device `s` of account `A`: `admissionFor(head, s) = record(entry.admission)`, i.e. **the account's boundary, not the device's**. Under `sinceAdmission` the sibling reads exactly what the account was entitled to since the account was admitted (events with `sequence > admission.checkpoints[author]` for every author, authors being any member device), under `allRetained` everything retained.
- No privilege escalation: a sibling never reads more than its account already could. In confirm groups the approval is exactly the act that exposes that history to the new device.
- The checkpoint set that makes `sinceAdmission` work is captured when the account is admitted (the admitting record carries every author's journal head, as `prepareMembership`'s `needsAdmissionBoundary` does). `needsAdmissionBoundary` in `prepareMembership` is extended with "a new account entry exists" (not only "a device without admission"), since an account's siblings never get an individual admission.
- Upgrade fold keeps X's admission, so X's history window is unchanged.
- Visibility is a function of the pinned record (the account's `admission`) and the event, never of the view, so two devices agree on what a sibling may read.
- A removed or revoked sibling keeps nothing new: removal fences (E4) apply.

---

---

### 8. Delivery: hybrid, gateway and pass-on

**8.1 Which devices a sender writes to.** Per member account A with effective devices E(A) (device-only members unchanged; "effective" from the resolved view):
- **Free, fast routes** (LAN, direct Iroh): to every `d in E(A)` it can reach.
- **Slow or paid routes** (relays, carriers, radio, Tor): to one gateway `g(A)` only, chosen by `electGateway(groupId|accountId, scores)`. The account's effective devices publish the choice as an advisory `gateway` hint in `group_devices` (`{accountId, gatewayDeviceId, rank, seq}`, re-published at most every 5 min unless it changes, valid 20 min), **accepted only from an effective device of A** and only naming ids in E(A). A sender with no valid hint ranks E(A) by its own reachability. A hint can only misroute, never authorize.
- The ranked list (gateway first) is what fallback walks.

**8.2 Delivery state (user decision 2026-11-03).** `recipientStates` stay per device, internally. The account-level state shown is: **delivered when any device of A has the message** (a device receipt, never a relay's store: pitfall 8); **read when any device of A has read it**. Sending to A's devices keeps going until one has **read** it: until then, retries and the per-device pending entries of the other devices stay alive (free routes: all devices directly; slow routes: the gateway, whose pass-on reaches the rest, and, if nothing is read within the pass-on grace (15 min), the sender sends once to the next ranked device by its best route, using the existing retry pass, not a timer). Once any device reads it, `_awaitsReceipt` is false for every device of A and the remaining sends stop; the read reaches A's other devices through own-device sync. Read marks follow G7: a read counts only for messages the reading device confirmed (store is not delivery; read-through moves only confirmed messages). Fallback ("gateway away"): no ack from `g(A)` within `escalationInterval` (the existing `EscalatingFanout`) goes to the next ranked device, with a fresh encryption (pitfalls 2, 16), capped by `_maxExtraCopies`.

**8.3 Pass-on (H6).** Work on the **signed history events**, not on the live envelope. Reasons: the live `group_message` carries only a `historyOrder` claim (`crypto_service.dart:795-826`), not the signed event; the live path is gated by the local `GroupRecord`; old senders have no event id; and edits, deletions, reactions, receipts and attachments are all history events, so one mechanism covers them.

- **Trigger.** In the coordinator, when an event is imported and verified into the journal whose `authorAccountId` is **not this account** (any kind), every effective device of A that imported it queues one `gpoke` for each *other* effective sibling it is connected to: `{groupId, eventId, lamport}`, a few hundred bytes, no content. Queue: the existing own-device queue (`PendingAckDelivery`, kind `accountSync`, new sync event type `gpoke`), keyed `(sibling, 'gpoke:' + eventId)` so a second enqueue is a no-op; persisted; sealed only at the transport turn (pitfall 2).
- **Rank and cancel.** Delay = `passOnDelay(self, rankGateways(groupId|authorDeviceId, scores))` plus the energy-mode wait `_receivedSyncDelay`, exactly as the 1:1 `rx` pattern: the best placed device pokes first, the others after their rank; a sibling that already has the event (it usually got it from the sender on a free route) answers `have(groupId, eventId)` and every queued poke for it is cancelled. Not a designated sender: every device that received queues it, so a vanished gateway loses nothing.
- **Receive.** The sibling checks `have` (a journal index lookup). If missing, it schedules the existing authenticated history sync **from the poking sibling** (`_scheduleGroupHistorySync(groupId, sibling, passOn: false)`, bounded and coalesced per group). The pulled events are verified under E1 to E4 like any history, so the poke is not trusted for content or authorization: a lying or revoked sibling can at most cause a pull that returns nothing.
- **Exactly once in effect.** At most one enqueue per (event, sibling) per device; the wire may duplicate (several devices poke, retries); the journal is idempotent by `eventId`, projection is keyed by message id, and the notification fires only on the first projection. So: at-most-once enqueued, at-least-once on the wire, exactly once in effect.
- **Dropped or expired pass-on triggers a catch-up (pitfall 17).** If a queued poke is dropped (byte cap, expiry, attempt cap), the device sets a per-(group, sibling) `needsCatchUp` flag and sends one coalesced `catchup {groupId}`; the flag is also acted on, event-driven, when the own-device link to that sibling next comes up (the existing `reach` events). A `catchup` makes the receiver schedule a full history sync for the group from that sibling or any effective peer. No timer is added.
- **Legacy senders (no history, no event id).** For a `group_message` from a sender that does not provide signed history, the receiving device passes on the decrypted message by the 1:1 `rx` content path (event `grx`: `{groupId, id, from, createdAt, payload}`), accepted by the sibling only for a text message from a sender it resolves as an effective member, shown `viaOwnDevice`, and deduplicated by message id. Other kinds from such senders do not exist (they need history), so nothing else is lost.
- **Bounds.** Per-sibling and total byte and count caps on queued pokes and `grx` entries, oldest first (`maxQueuedReceived`-style, vault-counted, 13); pokes are small, `grx` is bounded by `_maxSyncedPayloadChars`.
- **Gating.** Pass-on is only for events the device itself accepted, and to siblings that pass E1 now; a revoked sibling gets nothing. The old mirror-posting `gtx` / `_postForOwnDevice` path is not used for resolved groups.

**8.4 Files.** Siblings are effective members, so `fileForPeer` (`hasActiveMember(peer)` on the resolved record) and the group file providers include them; `ownDeviceFilesV1` / `multiSourceTransferV1` have/ask traffic works across siblings. Group parity G1-2 (own devices as group-file providers) is solved by this. A revoked sibling is refused.

**8.5 What replaces what.** `_groupsToMirror` / `_mayMirror` return nothing for devices that are now effective (they already fail `!group.hasActiveMember`), so mirroring switches itself off per device and per group.

---

### 9. Migration

- **Existing device-only groups:** no stored data changes; absent `memberAccounts` = empty; `toJson` omits it; signed records and digests are byte-identical; old vaults load (pitfall 18).
- **A member that later gets an account:** applied lazily and only by a signed fold (6), when the gate is open. Nothing is rewritten before.
- **Mirrored groups (`mirroredVia`):** the sibling already shows the group through the gateway. When a record or `group_state` (with proofs and lists) makes this device effective, `mirroredVia` is cleared, the proofs and lists are imported, and the history sync runs. Mirrored messages stay as they are (no deletion), deduplicated against the history projection by message id. **Sender ids:** a message the user wrote on this sibling and the gateway posted as the account carries the gateway's device id in the signed history; locally it keeps `senderDeviceId` as written; ownership checks (edit, delete, react) use the **account**, so it stays editable from either device (E6). While the gate is closed or the account is not folded, mirroring continues as the fallback; no group loses its view.
- **Downgrade:** an old app reads the projection as plain members and ignores unknown fields; re-upgrade rebuilds the resolved view from the pinned lists.
- **Vault:** `pinnedLists`, the view, parks and the owner's first-seen times are optional keys; bounded (1.4, 3.6, 13); cleared with the group.
- **Derived list refresh for old apps:** owner re-pin records (5); they pass the old validator by the owner shortcut.

---

### 10. Old members (no `groupAccountsV1`)

- **Invariant (H2):** while any member lacks `groupAccountsV1`, **every record a new app produces passes the unchanged old validator** (`fromEvent` + `_import` + `_adminUpdateAllowed` as in the base). The golden test (13) runs a frozen copy of that validator over every kind of record a new app can emit: add, remove, approve, exclude, fold (member, moderator, admin X), re-pin, revocation pin, 24 h admin re-pin, budget reshuffle, confirm toggle, O1, owner resolution.
- They see the derived device list (budgeted, from the pinned list) as plain devices, roles included (`adminDeviceIds`/`moderatorDeviceIds`), and keep sending to those devices; they do not hear siblings added by automatic joins until the next owner refresh ("nothing breaks, they just do not hear the new device yet").
- They cannot be admins or owner in an accounts-mode group (G1), so no old app ever signs a record that drops `memberAccounts`. A plain old member sending messages is unaffected. O1 is not allowed while an old member exists (R11).
- **Limitation.** An old member accepts history events only from authors in its derived device list (it cannot know a sibling outside the projection), so it does not see posts by siblings that did not fit the budget or were added after the last owner refresh. Events stay signed by their author and are never re-signed or relayed under another identity, so there is no way around this without breaking authorship. The projection therefore prefers the account's most recently active devices within the budget, and the handoff lists it as a known limitation.
- Group file / call parity for old members is unchanged (device-based).

---

### 11. Invariants against Known pitfalls 1-20

1. **Inbound never awaits sends.** `group_devices`, `gpoke`, `catchup`, hint and approval handling is compute, vault save and queueing; announcements, pokes, replays and catch-ups go to the existing queues (`PendingAckDelivery`, `_scheduleGroupHistorySync`). No limiter, route or transport start on the inbound path.
2. **Encrypt at hand-off.** Pokes, `group_devices`, `grx` and fallback copies are queued as plaintext JSON and sealed only when the queue sends; a fallback copy is encrypted afresh. Signed history events are not ratcheted and can be held.
3. **No polling or timers.** Everything is event-driven (list change, own-device reach, route change, journal import). The only timers are one per group for the owner's debounced re-pin, one for the earliest due 24 h re-pin, and the pass-on delays inside the existing queue; all cancelled on dispose, vault reset and mode changes (cold, energy, transport on/off). No self-rescheduling loop; hint validity is checked on use.
4. **No indefinite lease holding.** Envelopes from an unknown sibling, records missing lists, and a revoked author's events below the cutoff are parked on the device (3.6) with the lease acknowledged, replayed when the anchor arrives.
5. **A limiter refusal is not a route failure.** Pokes and fallback copies delay on a refusal; they never drop the item or cool a route.
6. **State cleared on dispose and vault reset:** the view and its `epoch`, the resolved-record cache, parks, hints and their timers, pass-on done-sets and `needsCatchUp` flags, the owner's first-seen times, pending-device sets.
7. **Holds expire and cover moving work only.** Parks 7 days; hints 20 min; queued pokes expire like `rx` entries; no transport is held for a transfer.
8. **Store is not delivery.** A device receipt is delivery; a relay or carrier store stays "handed off". The account is delivered when a device receipts, read when a device reads, per G7 (read-through only over confirmed messages).
9. **Authorization before any side effect.** 4.5: re-resolve after every await and before cache updates, acks, route marks and queueing (including `_handleGroupMessage` after its decrypt); batched ids checked per item; the view `epoch` re-check in `canReceive`; record acceptance never touches state before it is fully decided.
10. **Counters count what they claim, on every path.** Park and pass-on attempts count on every path (queue send, retry pass, replay); list refusals and "compromised" are counted at the single `store.put` / `view.offer` entry points that envelope, membership payload, history page and own-device sync all call.
11. **No recursion through a scheduler.** The debounce and the park replay do not call back into the code that scheduled them; a replay is one microtask per anchor arrival.
12. **Memory bounded:** accounts <= 16/group, devices <= 16/account, revoked ids <= 1024/account (reaching the cap means "compromised", not "drop"), cutoffs <= revoked, parks <= 64 items and 512 KiB/group, pass-on per sibling and total, hints <= 16/group with expiry, first-seen times <= 16 per account.
13. **Vault bytes bounded, revocations excluded from the cap.** `PinnedListStore` <= 4 MiB in all, referenced lists never evicted (a *new* record that would exceed it is refused with a visible status, after dropping unreferenced lists), shared per account across groups; parks <= 512 KiB/group, 2 MiB in all; pass-on entries share `_maxQueuedReceivedChars`. Revocation id sets are kept regardless of any byte cap (<= 1024 per account); the caps apply to certificate bodies only. (This replaces rev 1's contradictory "never drop a revocation" next to a byte cap.)
14. **Capability-gated.** `groupAccountsV1` for `memberAccounts` records (G1), `group_devices`, `gpoke`/`catchup`, hints, O1. Old members keep the device-based behaviour, and every record passes the old validator (10).
15. **Rank by receipts.** Gateway rank uses reach and receipts, not a relay's OK; a gateway that accepts and never receipts loses its rank through the fallback and the next reach report.
16. **Seal at the last queue.** Pokes and fallback copies are sealed at the transport hand-off; no new internal FIFO is added.
17. **A failing head must not block a queue.** Attempt cap and backoff on every park and pass-on item; a malformed item is dropped with a debug log; a failing head rotates; a dropped pass-on triggers the catch-up (8.3); inbound handling never fails because an outbound queue is full.
18. **Migration never deletes user data.** No record is rewritten; mirrored messages stay; a revoked or removed sibling's old messages stay shown (only serving beyond a cutoff stops); lists and revocations are only ever added.
19. **No parsing in hot paths.** Lists are parsed once at `put`, certificates verified once per `(digest, key)`; `resolveGroup`, `effective(A)` and `revokedAt` are cached by `(head, epoch)`; `canReceive` does map lookups like `_ancestorCache`; the UI reads the resolved record.
20. **No date bombs in tests.** Every fixture (`issuedAt`, `linkedAt`, revocation times, `AccountUpgrade.issuedAt`, `createdAt`, event times, the owner's first-seen time and the 24 h wake) uses the injected clock. Authorization reads no clock at all.

---

### 12. Failure cases

| case | what happens |
|---|---|
| **Forged list: wrong key** | `list.verify(entry.accountKey)` fails; as a pinned list the record is refused (pure); as an offered list it is dropped whole, revocations included. |
| **Forged certificate / stranger's device** | `DeviceCert.verify` (account signature and the device's own proof, which contains the account key) fails; whole list refused. |
| **Digest mismatch / list for another account** | Refused (the digest binds the content). |
| **Record pins a list we do not have** | `missingDeviceLists`: retriable, parked, fetched with the proof; never a permanent refusal. Two members with different arrival orders converge. |
| **Rollback (older version)** | Contributes only its revocations; never adds or removes a device; an admin re-pin cannot lower `listVersion` (R5). |
| **Skip-ahead** | No step rule: the highest verified version is `current`; nothing is gained by it that the key did not already allow (H5). |
| **Stolen device (= account key)** | It can publish any list. Honest side revokes it: revocations are a union and permanent. If the thief also revokes the honest devices (mutual revocation) or fills the revoked cap, the account is *compromised*: no device effective, admins see "remove and add again"; the old key can never re-enter. |
| **Revoked device mid-event** | Revocation list and a cutoff arrive. Events at or below the cutoff **on the previous-event chain** are accepted, backdated fill-ins and anything above are refused (held, never delivered, acked or forwarded). No cutoff yet: held and parked. Already imported events stay shown. |
| **Revoked admin device signs a record** | If it is still in the authority's projection the record is accepted (as for any admin); after the revoking record it is not in the projection, so the actor lookup fails. A concurrent record is a competing head, resolved by the owner as today; a resolution cannot re-project a revoked device (R8). |
| **Owner device lost** | O1, only when every member advertises the capability; otherwise the old owner or re-creation. |
| **Gateway disappears** | Hint expires (20 min) or the sender escalates (no ack in `escalationInterval`) to the next ranked device; every other receiver's queued pokes are not tied to the gateway. |
| **Gateway got the message, never poked** | The sibling gets it from the sender's fallback copy, from another receiver's poke, or by `catchup`/link-up history sync. |
| **Dropped or expired pass-on** | `needsCatchUp` and a coalesced `catchup`; also on link-up. |
| **Poke from a revoked or lying sibling** | The pull is authenticated; it returns nothing it should not (E1-E4). |
| **Cert id collides with a known contact or pinned id** | Ignored and flagged unverified; `_groupMemberContact` never prefers the contact for a certificate with other keys (H3). |
| **Account id known with another key** | "Unverified account", never merged. |
| **Duplicate delivery on the wire** | One message, one notification (journal idempotent). |
| **Old member** | Derived list (10); may not hear new siblings; nothing breaks. |
| **Old admin appears in accounts mode** | R3 refuses the record; the group shows "update the app" for that admin. |
| **Lists/cutoff/envelopes before their anchor** | Parked, bounded, replayed. |
| **Two members claim one device id** | Record refused (R6) / effective for neither in the view. |
| **Zero effective devices** | Member stays; delivery shows unreachable; `electGateway` returns null without a crash. |
| **Owner offline** | Re-pins, folds, revocation pins and the 24 h admin re-pin wait; message events keep working through the view; admins can act by hand. |
| **Quota exceeded** | New side records and new list bodies are refused or dropped oldest first with a visible log; referenced lists and revocations are never dropped. |
| **Vault reset / dispose mid-flow** | All timers cancelled, maps cleared; queued entries are vault state and go with the vault. |

---

### 13. Tests, strict fakes, sabotage

New: `test/group_accounts_test.dart` (pure rules), `test/group_devices_wire_test.dart` (parsing and bounds), extensions of `test/group_membership_history_test.dart` and `test/group_history_sync_test.dart`, and `test/group_accounts_controller_test.dart` (in-process pairs; keeps the big test file untouched).

Strict fakes: **ratchet** `fake_ratchet_engine.dart` (5 receiving chains, 40 skipped keys per chain) for every pairwise envelope (`group_devices`, `gpoke`, `grx`, fallback copies), including a poke held across direction changes that is encrypted only at the transport turn, and a retry after the peer sent something encrypted afresh. **Relays and carriers:** `fake_homeserver.dart`, `fake_nostr_relay.dart`, `fake_mail_server.dart`, `fake_telegram_bots.dart` with rate limits, slow-down answers, lease expiry and redelivery, reordering and loss, for the slow-route path and the gateway fallback. **Free route:** `InProcessIrohNetwork` and the LAN fake. **Clock:** the injected controller clock for everything (pitfall 20), including the owner's 24 h wake. Before the first behavioural test, check the fakes enforce what the tests rely on; where one is looser, tighten it first in its own commit.

| area | test | sabotage |
|---|---|---|
| **Pure acceptance (H1)** | The same set of records and lists imported in every order (property test over permutations) gives the same head and the same accept/refuse for each record; a missing pinned list gives `missingDeviceLists` and a later import succeeds; no throw depends on arrival | read the `DeviceListView` in `_import` -> order test fails |
| Pure acceptance | A sibling not in the authority's projection cannot sign a record, even with a verified list; an admin-account sibling can after the owner's re-pin | look the author up in the view -> fails |
| Revocation (H1/H4) | Revocation pin: record pins the list, drops the device, carries the cutoff; a later record cannot project it; revoked device's event at the cutoff accepted, on the chain below accepted, **backdated fill-in with a free sequence number refused**, above refused, no cutoff held then accepted after | admit by `sequence <= cutoff` only -> backdated test fails |
| Journal chain | Importing backwards from the cutoff: an event is held until its successor link arrives | skip the hold -> fails |
| Compromise (H5) | Mutual revocation, and a full revoked set, make the account non-effective; revocations are never refused for bytes; a removed key cannot re-enter | cap the revoked set with a byte limit -> fails |
| Forged / rollback | Wrong key, forged cert, swapped account id, digest mismatch refused; older list adds nothing and keeps revocations; no step rule, convergence under permutations | use `supersedes` only -> fails |
| Identity (H3) | Cert with a pinned or contact device id and other keys ignored/flagged; `_groupMemberContact` never returns the contact for it (no leak to a non-member); account id with another key shown unverified | prefer the contact -> fails |
| **Old validator (H2)** | A frozen copy of today's `fromEvent` + `_import` + `_adminUpdateAllowed` accepts **every** record kind a new app emits (add, remove, approve, exclude, folds of member/moderator/admin X by owner and non-owner, re-pin, revocation pin, 24 h admin re-pin, budget reshuffle, confirm toggle, owner resolution); O1 is refused when any member lacks the capability; a non-owner cannot change a non-member account's projection | emit a non-owner fold of admin X with siblings -> golden test fails |
| Gate G1 | Accounts mode refused with an old admin | remove R3 -> fails |
| Embedded proof (H7) | Fold with a matching embedded `AccountUpgrade` accepted; wrong key, wrong device, missing proof refused; payload keeps 5 keys; DAG rebuild after restart needs only the `PinnedListStore` | omit retention -> rebuild fails |
| Wire (MEDIUM 3) | `payload['group']` != proof group is refused; nothing stored when the proof import fails (accounts mode) | store the payload group -> fails |
| 24 h re-pin | Owner's app re-pins an admin-account sibling exactly 24 h after first seen (injected clock), not before, not when revoked meanwhile; before that it posts but cannot sign | sign at once -> fails |
| Confirm | New device pending: not a send target, events refused; approval makes it effective; switching confirm on approves all current devices; pruning revoked ids | ignore the flag -> fails |
| Upgrade | Device-only -> account via fold (member, moderator, admin X), history window unchanged; confirm group waits; gate closed waits | accept without the pinned-key check -> fails |
| Owner (O1) | Owner device revoked: claimant takes over only with every member capable, evidence in the DAG, deterministic tie-break between two claimants | drop the capability condition -> golden test fails |
| History | `sinceAdmission` for a sibling and for a newly approved device uses the account admission | per-device admission -> fails |
| Pass-on (H6) | Message, edit, deletion, reaction, receipt and file offer from a non-own sender reach the sibling through poke and authenticated pull; ranked delay and `have` cancel; duplicates give one message and one notification; legacy `grx` for a history-less sender; dropped poke triggers `catchup`; link-up triggers a sync | enqueue ignoring `have` / drop the catch-up -> fails |
| Delivery | Slow-route fake: gateway only; gateway away: fallback after `escalationInterval`; free route: all devices; delivered on first receipt, sends continue until one device read, then stop for all devices; G7 read-through only over confirmed messages | stop at first delivered -> fails |
| Hint | A hint from a non-effective device, naming a non-member, or stale is ignored | trust the hint -> fails |
| Unknown sibling | Envelope from a sibling before its list is parked and replayed; its first list announced by an effective device | drop instead of park -> fails |
| Account semantics | Leave removes the account; edit/delete/react by account; mirrored message editable from either device | device-equal check -> fails |
| Files | Sibling serves a group file part; revoked sibling refused | skip resolution -> fails |
| Mirrors | Mirrored group becomes normal when effective; no duplicates; fallback while gate closed | clear `mirroredVia` early -> fails |
| Migration | Existing vault with device-only groups serializes byte-identically (no `memberAccounts`/`confirmNewDevices` key) | always write the keys -> fails |
| Bounds | Caps on lists, parks, pass-on, vault bytes; timers cancelled on dispose/reset | remove a cap or cancel -> fails |
| 1:1 | Unchanged: direct chats, `rx` pass-on, account sync suites stay green | existing suite |

Lab by risk: delivery, wire, authorization -> "lab check needed" after the first green debug run (two phones as one account in a three-member group over a relay-only network; kill the gateway; revoke a device; an old-build member).

---

### 14. Implementation order (after the design review)

1. Strict-fake audit (own commit if a fake is looser than the tests need).
2. `group_accounts.dart`, `group_device_wire.dart`, `PinnedListStore`, `DeviceListView`, with pure unit tests, including the permutation property test and the frozen old-validator copy.
3. `GroupRecord` appended fields; `fromEvent` R1; `_import` R2-R13 and the new import result; fences 4.2; `canReceive`/`canForward` E1-E6 and the journal chain rule; `fork()` carrying what it needs.
4. Controller hooks: resolve on load and update, `group_devices` handling (park, apply, save, queue), `_handleGroupMembership` / `_handleGroupMessage` re-resolve, the owner's automatic writer (re-pin, revocation pin, fold, 24 h re-pin).
5. Delivery: hint, route-class fan-out, account delivery and read state, fallback, pass-on (poke, `grx`, catch-up), files.
6. Migration of mirrored groups; then the UI to canary separately (group switch, members as accounts, "device was replaced", pending-device approval, unverified-device and compromised-account notices).

### 15. Open points for the re-review

Decided by the review and the user: owner stays a device; G1; the 24 h admin delay (as the owner's re-pin); delivered-when-any / keep-sending-until-read. Remaining for confirmation:

1. **Owner as the single automatic writer.** It keeps the DAG free of concurrent equivalent records and makes the old validator trivially satisfied, at the price that joins and revocation pins wait for the owner's app (message events do not). Acceptable, or should one deterministic admin deputise after N days of owner silence?
2. **Resolved:** a fold of an `admin`/`moderator` X projects X only, for owner and non-owner alike; siblings follow the 24 h rule.
3. **Mutual revocation as the compromise signal** is a heuristic: two honest devices concurrently revoking each other would also trip it (recovery: remove and add again). Acceptable?
4. **Chain-rule holds** for a revoked author can strand an author's older events that nobody retained (fail closed, no data loss for what exists).
5. **`AccountUpgrade.accountId` equals the device's existing account id** (M29a) is assumed for the byte-identical fold profile; to be verified in code before step 3.

## Handoff

### Status (2026-11-04): the careful core is implemented; delivery optimisation and the UI are not

Branch `agent/m29-groups-by-account` (worktree `.worktrees/agent-m29`), base 7fc3f7e.

**Done (code and tests)**
- `lib/src/group_account_member.dart`, `lib/src/group_accounts.dart`: account entries (`memberAccounts`, `confirmNewDevices`), the content-addressed `PinnedListStore` (pinned lists never evicted, never refuse a record), `AccountFacts` (revocation union, fork detection: a list that lists a device another list revokes with a not-newer version, or a full revoked set), `DeviceListView` (arrival-order independent), `AccountCutoff`, `resolveGroup`, account-level delivery folding (`foldAccountDeliveryStates`, `accountHasRead`).
- `group_membership_history.dart`: acceptance is a pure function of the DAG and the digest-pinned lists (new `missingDeviceLists`, never a throw for unknown inputs). Rules R1-R13 (shape, pinned list checks, G1 gate, projection subset, old-validator compatibility, owner-only admin projection, revocation, compromise, fold with embedded `AccountUpgrade`, O1 ownership handoff, self-revocation by a sibling, no re-admission of a forked key, confirmation switch). N1: an author revoked anywhere in the incoming record's ancestry is refused. Identity pinning over the whole ancestry (H3). Message events: siblings and pending/revoked devices (E1-E5), account admission boundary for history, revoked authors only along their own `previousEventId` chain below the cutoff (H4).
- `GroupModels`: `GroupRecord` gets `memberAccounts`, `confirmNewDevices` (appended, omitted when empty) and local-only `siblingProfiles`/`suppressedDeviceIds` (never serialized); `AppSnapshot` gets `pinnedDeviceLists`, `groupDeviceFirstSeen`.
- Sync: device lists by digest (`DeviceListExchange`, wire op `lists`), chain backfill for revoked authors, siblings may sync history.
- Controller (`lib/src/group_accounts_controller.dart`, small hooks in `messenger_controller.dart`): resolved groups on every `_upsertGroup`; `devices` messages (type inside `group_history`, no new envelope kind) with lists, cutoffs, own profile, sibling routes and upgrade proof; announcements on account changes and group changes; the owner's app as the single automatic writer (fold of an upgraded member, re-pin of newer lists, revocation pin, 24 h admin re-pin, rate limited, debounced, cancelled on dispose); accounts-mode `group_membership` handling derived from the proof (wire copy must match the proof, lists travel beside it, stored group follows the verified head); `_handleGroupMessage` and `_handleGroupHistory` re-resolve membership after decrypt; `groupAccountsV1` advertised; account-level delivery state (delivered/read when any device has it; sends to the other devices stop once one read it).
- Tests: `test/group_accounts_test.dart` (pure rules, permutation, forks, folds, confirmation, siblings, limits, resolution, delivery fold), `test/group_accounts_old_validator_test.dart` (frozen pre-accounts validator accepts every record kind a new app emits), `test/group_accounts_controller_cases.dart` (three end-to-end controller tests: a member becomes an account and is folded by the owner's app; a linked phone joins by itself and posts; a revoked phone leaves and its later messages are refused).

**Added after the first handoff (phase 2, each with tests and sabotage checks)**
- Review findings H-A to H-D and the MEDIUMs: in groups with accounts a record is signed and accepted by the history **before** it is stored (`_commitGroupChange`; refusals leave the group at its head; admin edits start from `signedView`; the writer skips colliding lists and checks room); a new member joins a group with account members by pulling the signed history from the inviter (pending, never stored or announced until verified); the DAG checkpoint governs projected authors (view cutoffs only for devices no record listed); device lists are saved before the record is appended, and a restart without them is `behind` (nothing signed, catch-up fetches them) instead of failing; the first holder of a device id keeps it; view lookups check the account key; first-seen times however a list arrives; the 24 h re-pin is no longer lost; stop-once-read only for messages with signed history.
- Pitfall gaps: envelopes from an unknown sibling are parked (`parkedSiblingEnvelopes`, 64 KiB each, 128 KiB / 32 per group, 512 KiB total, 24 h) and read again when the list arrives; re-check after decrypt in file parts, call signals and leave; pending upgrades and announced profiles expire (7 days); identity reset clears all account state (tested).
- E6: edits, deletions and reactions belong to the account (`GroupMessageProjection(accountIds)`, journal `targetMutations`); leave and removal of an account as a whole; role of an account.
- Producers: cutoffs signed by a sibling and sent with its list (`_cutoffsFor`); a projected sibling pins the revocation for its own account and takes over ownership (O1) when the owner's app is away (`_runDeputy`, after `_deputyDelay`, only where every member knows accounts).
- Pass-on: pokes (`poke`/`have`/`catchup` inside `group_history`), coalesced per sibling and group, ranked delay, cancelled by `have`, catch-up when a queue overflows or a send fails; every device that imports an event of someone else, and an author's own events, tell the account's other devices. The gateway of an account on slow routes (`_deferForGateway`, `electGateway`): the other devices wait up to `_gatewayGrace` (30 s) unless directly reachable.
- Confirm mode: `setConfirmNewDevices`, `decideAccountDevice` (approve/refuse), pending devices listed in `groupAccountStatus`; "unverified account" flag (`unverifiedAccountIds`); local send rule (nothing new to devices admitted by a revoked author).

**Not done**
1. `grx` (content pass-on for history-less senders) and persisting the pass-on queue across restarts (in memory; a restart relies on the start-up catch-up). A sibling that pulled a message does not send its own delivery receipt for it: the sender sends to it directly once the 30 s grace is over.
2. Gateway election uses reach only (no mains/desktop/rtt scores); "free route" is approximated by a recent two-way success.
3. Producers have unit/controller tests for the validator side and for the self-revocation pin; the O1 writer is not driven end to end (the account founder's device cannot be revoked by the app, so the scenario needs a linked owner device).
4. Confirm mode: a new device of an admin account needs the owner (admins cannot approve it); the toggle projects approved-but-unlisted devices only through the owner's next record.
5. Owner fork after 7 days, all UI (fast lane). Mirrored-group migration of locally mirrored messages is untested. Ownership transfer is refused in groups with account members.
6. Pinned lists are never unpinned (retained records may need them); growth is bounded by the number of retained records.

**Known limitations**
- A member without `groupAccountsV1` sees only the projected devices; a sibling outside the projection is not heard by it.
- A fork of an account's list (mutual revocation) makes that account non-effective; recovery is remove and add again. If it is the owner account, the group needs O1 (only when every member knows accounts).

**Sabotage checks run** (each: break, see the test fail, restore): N1 revoked author, chain rule, identity pinning, new account member-only, G1 gate, fold proof check, banned key, fork detection, account admission boundary, view order independence, projection excludes revoked, list key verify, fold key match. Controller-level tests not sabotage-checked yet.

**Pitfalls 1-20 (checked against the code as written)**
1 inbound never awaits sends: announcements, membership updates after a `devices` message and the owner's records run through `unawaited` calls and the existing pending-membership queue. 2 nothing ratcheted is held: `devices` and membership go through the existing encrypt-at-send path. 3 no polling: the writer is one debounced timer per group (rearmed from stored first-seen times at start), cancelled in `dispose`. 4 no lease held: records missing lists or parents are not applied; catch-up fetches them (`lists` op) and `_adoptMembershipHead` applies the verified head. NOT done: parking of envelopes from an unknown sibling (a sibling's announcement can arrive before the already-effective device's; routes of siblings therefore travel with the effective device's list message). 5 n/a (no limiter use added). 6 state cleared in `dispose`/`_clearGroupAccountState`; NOT cleared on a vault reset path (none found that clears other maps either; check in review). 7 no holds added. 8 delivery: account is delivered/read only on a device's receipt. 9 membership is re-resolved after decrypt in `_handleGroupMessage` and `_handleGroupHistory`; record acceptance checks everything before storing. NOT done in `_handleGroupLeave`, `_handleGroupFilePart`, call gates. 10 counters: no new counters. 11 no scheduler recursion. 12 maps bounded (views per group, <=64 announces/group, <=16 pending upgrades/group, first-seen <=512); pending-upgrade and announce maps have no expiry. 13 `PinnedListStore`: pinned lists never evicted, unpinned limited to 1 MiB; revocations are kept inside lists (<=1024 ids each) and never refused for bytes. 14 `groupAccountsV1` gates accounts mode (G1), O1 and self-revocation; `devices` messages are sent only to members that advertise it. 15 n/a (no ranking added). 16 n/a. 17 no new queue. 18 existing data is not rewritten; groups without accounts serialize as before (golden). 19 lists parsed once at `put`, verification cached per (digest,key); resolution runs per group update only for groups with accounts. 20 all new test fixtures use a fixed epoch (`fixtureEpoch`), the controller tests use the real clock only through the existing helpers.

**Sabotage checks (controller level):** owner record without dropping a revoked device, owner never folding, groups not resolved on update: each makes the controller tests fail (restored).

**Verification:** `flutter analyze`: no new issue against the base. Full `flutter test`: 2274 passed, 24 skipped, 1 failed (the known "native Iroh direct contact adding" test). Debug workflow run 41812438544 on the branch: green (all jobs). A later commit (leave by account) is covered by the controller tests only.

**Lab check needed** (delivery, wire, authorization): two phones as one account in a three-member group over relay-only Wi-Fi; revoke a device; an old-build member in the same group; kill the owner's app and link a new device (joins the DAG later, can post at once).

**Release-note lines (draft, plain text):** Groups now know accounts. When a member links a second device, that device takes part in the group by itself, reads and posts as that person, and a device you remove leaves every group at once. A new device of an admin account becomes an admin after 24 hours. (Needs the owner's app online to update the group record.)

**Device checks:** none beyond the lab list above.

## Progress log

- 2026-11-03: read PLAN_AGENTS.md and the code named in the task; wrote the design note; stopped for the design review. No code changed.
- 2026-11-03 (rev 2): reworked after the Opus design review (H1-H7 and the medium items) and the user's 2026-11-03 decisions: record acceptance is a pure function of the DAG plus digest-pinned lists; owner's app is the single automatic writer; old-validator invariant; pass-on by signed-event poke; account-level delivery. No code changed.
- 2026-11-04: core implemented and tested (see Handoff): branch pushed, full suite green except the known Iroh test, debug.yml run 41812438544 started. Remaining work listed in the Handoff.
- 2026-11-04: debug.yml 41812438544 green. Added leave-by-account (owner record) with test. Stopped before gateway delivery, pass-on, E6 and the UI: listed in the Handoff for the main session to schedule.
