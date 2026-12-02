# Forward secrecy — design (roadmap phase B, milestone M11)

Status: approved 2026-10-02 — vodozemac chosen; Rust and native-backed tests run in CI only (no local cargo builds). B1 in progress on `feature/forward-secrecy`.

## Problem

Every encrypted envelope between two devices uses one key that never changes:
`CryptoService.sessionKeyFor` (`lib/src/crypto_service.dart`) derives it with
X25519(identity private key, peer identity public key) + HKDF. The same key
also protects:

- all ~30 envelope kinds through `encryptPayloadEnvelope` (messages, edits,
  receipts, group history and membership, attachment control, call signals);
- group-file binary frames (`encryptGroupFile` passes the session key bytes);
- voice-call media datagrams (`_voiceCallPeerKeyFor` in the controller);
- contact-encrypted Beam payloads.

If a device's identity private key ever leaks (stolen phone, malware, a vault
backup), anyone who recorded envelopes can decrypt **all of them, past and
future**. Recordings are realistic: Conest/custom relay mailboxes store
envelopes, and the LAN path is plain HTTP carrying the encrypted envelopes.
Live Iroh paths already have TLS 1.3 forward secrecy, but the same envelopes
also travel over the other routes.

## Goals

1. **Forward secrecy.** Compromise today does not reveal envelopes captured
   earlier.
2. **Post-compromise healing.** After a compromise ends, new messages become
   private again within one round trip.
3. **Keep Conest's delivery model working:** multi-route delivery,
   duplicates, retries, offline queues, restarts, groups with non-contact
   members, mixed app versions.
4. **One protocol for native and the web guest client (phase D)**, and a base
   for multi-device (G) and channels (F).

Non-goals: protecting history that is still stored on the device (the vault
holds plaintext under the vault key, as every messenger does); the LAN lobby
(public, signed only); metadata privacy.

## Decision: use vodozemac (Olm), not a hand-written ratchet

Recommended library: **[vodozemac](https://docs.rs/vodozemac)**, the Matrix
Rust implementation of Olm (Double Ratchet with 3DH) and Megolm.

- Audited (Least Authority, 2022), Apache-2.0 (compatible with Conest's
  MPL-2.0), actively maintained (0.11.1, 2026-09-30).
- Rust fits the existing `conest_native` crate, which already exposes a C ABI
  and flutter_rust_bridge API.
- It compiles to WebAssembly (Matrix's web crypto SDK is built on it), so
  the web guest client can share it. This replaces the earlier idea of a
  pure-Dart ratchet; writing our own ratchet is the riskier path.
- Megolm is the natural sender-key scheme for channels and large groups.
- Known limits to design around (from the 2026-02 Matrix analysis):
  - at most **40 skipped message keys** per receiving chain;
  - a message index jump of more than **2000** is refused;
  - at most **5 old receiving chains**.
  - Olm has no associated data (AAD), so the envelope header must be bound
    inside the plaintext.

The alternative, a pure-Dart Double Ratchet on `package:cryptography`, avoids
FFI but means writing and reviewing our own protocol code. libsignal is ruled
out by its AGPL licence.

## Design

### Envelope classes

| Class | Keyed by | Kinds |
| --- | --- | --- |
| Bootstrap | existing static key (protocolVersion 2) | `contact_exchange`, new `ratchet_bundle`, new `ratchet_reset` |
| Ratcheted | Olm session (new protocolVersion 3) | everything else that is user content or control: messages, edits, deletes, reactions, receipts/acks, group history/membership/leave, attachment offer/control, `voice_call_signal`, `route_update`, `contact_remove` |
| Bulk | a key carried inside a ratcheted message: per attachment (exists), per call, or a rotating per-pair bulk epoch key | attachment chunks, group-file frames, call media |
| Public | signatures only | LAN lobby, pairing announcements |

Debug kinds keep the static key. Contact-encrypted Beam is a one-shot offline
transfer with no round trip, so it keeps the static key; that limit will be
documented.

**Why the bulk class:** a 2 GiB file is about 16,000 chunk envelopes, sent over
parallel routes and out of order. Pushing them through Olm would blow the
40-key window.

- **Direct attachments:** already fine. Chunk content is encrypted under the
  random per-attachment key from the descriptor, which travels in the offer
  message; the static-key chunk wrapper only hides metadata. Once the offer is
  ratcheted, the content is forward-secret.
- **Group files:** frames are encrypted directly with the static key, and
  requests travel as frames, so there is no ratcheted message to carry a
  per-transfer key. Instead, each device pair exchanges a random **bulk epoch
  key** inside a ratcheted `ratchet_bulk_key` message, rotated daily. Frames
  carry the epoch id and use HKDF(epoch key, frame context). Old epochs are
  deleted after a grace period, so forward secrecy holds per epoch.
- **Calls:** a random per-call media key inside the ratcheted
  `voice_call_signal` invite.

(Revised 2026-10-02: these need ratcheted delivery, so they moved from B1 to
B2.)

### Keys and sessions

- Each device gets one vodozemac `Account`, pickled into the vault.
  - Its Curve25519 and Ed25519 keys are new and separate from the Conest
    identity keys.
  - Invites, safety numbers and identity-reset detection are unchanged.
- **Bundle:** {Olm Curve25519 identity key, one one-time key reserved for this
  peer, the current fallback key}.
  - It is sent in a `ratchet_bundle` envelope encrypted with the static key.
    The static X25519 shared key proves who sent it, so no server is needed.
  - This works the same for contacts and for non-contact group members,
    since both already have static keys.
- Every bundle carries a fresh one-time key, so the fallback key is rarely
  used. Scheduled fallback rotation (7 days, previous kept 14) is not wired
  yet; `rotateFallbackKey` exists.
- **Establishment (as built):** once both sides advertise `ratchetV1`:
  1. The device with the lower id sends an `offer` bundle (static key),
     retried at most every 10 minutes until a session exists.
  2. The receiver records the sender's Olm identity, opens an outbound
     session from the bundle, replies with its own `answer` bundle (so the
     offerer learns its identity), then sends a v3 `ratchet_hello`.
  3. The offerer opens the matching inbound session from the hello, or from
     any later pre-key message.
- Group-only peers use the member profile the group carries for them to
  decide capability; sessions with them form the same way.
- **Simultaneous starts:** keep up to 4 sessions per peer.
  - Decrypt with each in turn, most recent first.
  - Send with the session that most recently decrypted something.
  - On a tie, use the session whose creator has the lower device id.

### The v3 envelope

The outer header stays as today; the version becomes 3 and a message type
(pre-key or normal) is added. The plaintext given to Olm is
`{"h": <outer header fields>, "p": <payload>}`. After decrypting, the receiver
rejects the envelope unless `h` equals the outer header exactly. This
replaces the AEAD associated data that Olm lacks.

### State, crashes and concurrency

- **Write before send.** A ratchet step must be durably saved before its
  ciphertext reaches any transport.
  - Otherwise a crash rolls the session back, and the next message reuses a
    message key: the peer rejects it, and two different plaintexts are
    encrypted with the same key and IV.
  - The vault is one debounced JSON snapshot, too coarse for this.
  - So add a small `RatchetStore`: one file per peer holding encrypted
    pickles, replaced atomically with fsync, in the same directory as the
    vault and under the vault key.
- **Stateless native calls.** The Rust API takes a pickle and an operation,
  and returns the new pickle plus the result. Dart owns persistence.
  Pickle/unpickle costs well under a millisecond, and there are no native
  handles to leak across isolates.
- **One lock per peer.** All encrypt/decrypt calls for one peer run in
  order, because ~50 controller call sites encrypt concurrently today.

### Retries and queues

- Chat messages already re-encrypt from plaintext on every retry
  (`_tryDeliverExistingMessage`), which suits a ratchet.
- `pendingAckDeliveries` and the membership queue store *finished
  ciphertext* (`envelopeJson`) and resend it for up to 30 attempts.
  - Under a ratchet, old ciphertext can fall outside the 40-key window and
    never decrypt.
  - These queues will store the payload plus metadata and encrypt at send
    time. The vault already holds these plaintexts, so this costs nothing.
- **Duplicates:** receivers skip a `messageId` they have already handled
  before decrypting, as today. Re-sending the same ciphertext is harmless.

### Recovery ("unwedging")

- **When (as built):** a v3 envelope fails to decrypt, or a confirmed peer
  sends a static-key envelope of a ratcheted kind.
- **Response:** the receiver sends a `ratchet_bundle` with reason `reset`
  (rate-limited to one per peer per 10 minutes, separately from offers).
- **The peer** opens a new session from it, answers and says hello, as for an
  offer. Unacknowledged chat messages and queued controls are re-encrypted
  on their next retry, so they arrive on the new session.
- Inbound envelopes are deduplicated by message id before decryption, and a
  failed decrypt does not mark the id as seen, so a re-encrypted retry is
  still processed. A per-sender plaintext cache answers identical copies
  arriving over a second route.
- **Not retried:** one-shot kinds (for example a hello or a progress note)
  sent on a broken session are lost; the next real message recovers.

### Downgrade protection

- **As built:** the first time a v3 envelope from a peer decrypts, its
  `confirmedAt` is stored. Static-key envelopes of ratcheted kinds created
  after that are rejected and trigger a reset. Older static-key envelopes
  still in flight are accepted.
- **Sending:** whenever a session exists, ratcheted kinds go out as v3.
- **Explicit downgrade:** if a peer's authenticated capability list no longer
  includes `ratchetV1` (for example it moved from nightly to stable), its
  sessions and confirmation are dropped and traffic returns to v2. This is no
  weaker than bootstrap: anyone holding the static key could already inject a
  bundle. A passive recorder cannot forge either.
- **Identity replacement:** confirming a replaced contact drops its ratchet
  state before held envelopes replay.

### Mixed versions and rollout

- **Peers without `ratchetV1`:** they keep the version-2 static protocol, and
  nothing changes for them.
- **Group fan-out:** per member, ratcheted members get v3 and the others get
  v2. The group code needs no other change, because groups of up to 16
  already fan out pairwise.
- **Rollout:**
  - Advertise `ratchetV1` in **nightly builds only** (a build flag like
    calls) until the headless suite and the physical checklist pass.
  - Then enable it in stable.
  - A later release can require the ratchet for every contact.

### Independent review fixes (2026-10-02)

A separate review pass found 11 issues; all but directory fsync are fixed:

- Ratchet state is keyed by **device id + static public key**
  (`ratchetPeerId`), so a forged group profile reusing a device id cannot
  reach another identity's sessions.
- The duplicate-copy plaintext cache re-checks the bound header on every hit.
- Contact removal notices go out on the session before it is dropped.
- Builds re-advertise capabilities to contacts when their own list changes
  (`advertisedFeatureCapabilities`). On static-key traffic from a confirmed
  peer, the device also asks for the peer's capabilities, because stable
  v0.3.10 never announces a removed capability.
- A capability list created before the peer's confirmation cannot withdraw
  `ratchetV1` (delayed-exchange downgrade).
- Controls accepted by a transport in the last 30 minutes are sent again
  when the peer resets or re-offers.
- Olm plaintext limit raised to 2 MiB − 64 KiB (fits group-history pages);
  encryption failures count as outbox attempts.
- Inbound sessions store the account before the session and refuse a
  replayed session opening; bundles and bulk keys are processed before other
  kinds in a batch; answers reserve no one-time key.
- Known limit: no directory fsync after the atomic rename (Dart cannot sync
  a directory); a power loss right after a write could roll a session back,
  which the reset path recovers.

## Work breakdown

**B1 — groundwork (half-milestone, then a debug workflow run):**
1. Add `vodozemac` to `conest_native` and a stateless `ratchet` API: account
   create/pickle, bundle, outbound/inbound session, encrypt, decrypt. Rust
   unit tests cover:
   - out-of-order delivery within and beyond 40;
   - the 2000 gap;
   - pickle round-trip;
   - simultaneous starts.
2. Dart `RatchetService` over FFI (with a fake for widget/controller tests),
   `RatchetStore` with write-before-send and a lock per peer.
3. ~~Bulk keys~~ — moved to B2 (they need ratcheted delivery).
4. Retry queues store plaintext and encrypt at send time. Done: the control
   outbox (`pendingAckDeliveries`) stores `QueuedEnvelopePayload`; entries
   queued by older builds still replay their stored ciphertext. The
   membership queue already re-encrypted per attempt.

B1 status (2026-10-02): items 1, 2 and 4 done. CI quick build `37021105378`
compiled vodozemac and passed the 7 Rust and 7 native Dart ratchet tests.

B2 status (2026-10-02): items 5–9 done (no "app too old" state: replaced by
the explicit-downgrade rule above). Not yet: scheduled fallback-key rotation.
Group-file frames to an unconfirmed peer, and to builds without the
ratchet, keep the static key.

**B2 — protocol (milestone end, then a nightly):**
5. The `ratchetV1` capability, `ratchet_bundle`, establishment, v3 envelopes
   with the header check.
6. Downgrade protection, `ratchet_reset` recovery, fallback-key rotation.
7. Group fan-out per member; the "app too old" contact state.
8. Bulk keys: `ratchet_bulk_key` epochs for group-file frames; per-call media
   keys in the ratcheted call invite.
9. Held envelopes (`heldUnverifiedEnvelopes`) are decrypted after approval;
   check they stay within the 40-key window or arrive as pre-key messages.

## Headless tests (I run these)

- **Rust:** session establishment, ordering limits, pickles, simultaneous
  starts, reset.
- **Controller tests** with 2–3 in-memory controllers:
  - first contact establishes a ratchet;
  - **mixed versions:** a peer without the capability stays on v2;
  - **downgrade attempt:** a v2 envelope after establishment is rejected;
  - **restart mid-conversation:** the session survives;
  - **crash after encrypt, before send:** there is no key reuse;
  - **simultaneous first messages** from both sides;
  - **lost session:** the peer resets and recovers;
  - **old queued ciphertext:** re-encrypted, never stuck;
  - **group with a non-contact member:** v3 and v2 recipients mixed;
  - **bulk keys:** group-file frames use the epoch key; an expired epoch
    no longer decrypts;
  - **calls:** a per-call media key is used.
- **CI:** the native-backed tests run in the debug workflow's verify job with
  `CONEST_NATIVE_LIBRARY`. No local app builds.

## For the physical checklist (users)

- Two devices upgrading from v0.3.10 to the nightly: existing chats keep
  working, and after the upgrade the contact shows as ratchet-secured.
- One device on the nightly and one on v0.3.10: messages still flow on v2.
- Uninstall and reinstall one device: identity reset is shown and no messages
  are silently lost.
- A group with mixed versions; a large file transfer; a call after the upgrade.

## Open questions

1. ~~Library~~ — decided: vodozemac (2026-10-02).
2. **Web check:** flutter_rust_bridge web support plus vodozemac compiled to
   wasm needs a spike before phase D relies on it. A pure-Dart fallback
   remains possible for the web only.
3. **One-time keys:** do vodozemac's one-time-key limits allow one reserved
   key per peer for 100+ contacts and group members? If not, use the
   fallback key only for the first message and accept slightly weaker
   secrecy for that one message.
