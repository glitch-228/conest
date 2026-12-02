# Revised Roadmap: Relays, LAN Lobby, Files, And Future Mesh

## Summary
- Relay is not required for LAN direct chat, LAN free-for-all chat, or direct file transfer when peers are reachable.
- Relay is required for reliable internet discovery, offline message queues, and fallback when NAT/firewall blocks direct P2P.
- Keep `v0.1` focused on text, pairing, route discovery, direct/LAN delivery, relay fallback, and offline queueing.
- Treat mobile hotspot networks as LAN too: a phone or tablet acting as the hotspot host must be able to pair, discover peers, and exchange messages with devices connected to its hotspot, not only as a hotspot client.
- Move images/files before `v0.4` as `v0.3.x` work: direct minimal first, torrent-like group transfer after groups and relay maturity.
- Add a simple LAN free-for-all lobby in `v0.3` so anyone on the same LAN can chat without adding contacts.
- Keep trusted groups owner-governed for now, with persisted `owner`, `admin`, `moderator`, and `member` roles plus permission helpers.
- Defer decentralized ownerless/admin-council groups and multi-device sync until the group permission layer has settled.

## Phase Changes
| Phase | Goal | Decision |
|---|---|---|
| `v0.1` | Reliable 1:1 text base | Text only, contact pairing, LAN/direct routes with TCP/UDP variants, minimal standalone relay package, relay queue, route rediscovery, best-effort direct internet route checks. |
| `v0.1.x` | Hardening gate | Stabilize pairing, reconnect, relay fallback, pending sends, migrations, and debug diagnostics before adding major features. |
| `v0.2` | Trusted groups | Implemented as invite-only groups up to 16 members, pairwise encrypted fanout, owner-governed roles/permissions, no attachments yet. |
| `v0.3` | Relay maturity + LAN lobby | Signed default relay list, relay identity/health scoring, stronger abuse controls, plus simple LAN free-for-all chat. |
| `v0.3.1` | Default-relay refresh + identity guardrails | Multi-protocol default endpoint (TCP+UDP+HTTP), in-app "Update default relays" from GitHub `main`, custom URL imports (signed or unsigned), hard-block identity-reset detection on contacts. |
| `v0.3.2` | Minimal images/files | (was v0.3.1) 1:1 direct attachment transfer only, small files/images, LAN/direct-internet first, relay metadata only unless relay file queue is explicitly enabled. |
| `v0.3.3` | Group file fulfillment | (was v0.3.2) Torrent-like encrypted chunk transfer for groups, where online members can fetch chunks from multiple peers. |
| `v0.4` | Full local network mode | Stronger LAN route preference, LAN reconnect behavior, mobile-hotspot host/client support, local-first UX, and broader local discovery polish. |
| `v0.5` | Multi-device identity | Multiple devices per account, encrypted state sync, per-device sessions, route sync per device. |
| Later | Channels, mesh, big background package | Broadcast/channels, mesh cache/relay nodes, push/background service, media history package, voice/video later. |

## Implementation Changes
- Add `ConversationKind.lanLobby` for LAN free-for-all chat, separate from trusted `direct` and `group` conversations.
- LAN lobby messages are signed by an ephemeral LAN session key, marked untrusted, visible only on the local network, and do not require contact creation.
- LAN lobby uses UDP discovery plus local relay-style TCP/UDP delivery; it has no internet relay fallback in `v0.3`.
- Reserve `AttachmentDescriptor`, `AttachmentChunk`, `TransferSession`, `ChunkHash`, and `TransferState` before implementing files.
- `v0.3.1` direct attachments send a metadata envelope first, then transfer encrypted chunks over the best direct route.
- `v0.3.1` supports images/files in 1:1 chats only, with conservative limits and resumable transfer state.
- `v0.3.2` group attachments use content-addressed encrypted chunks, a manifest, per-recipient access keys, and multi-peer chunk fetching.
- Trusted groups use role precedence `owner > admin > moderator > member`; the single `ownerDeviceId` remains the current authority.
- Group permissions are derived from role helpers instead of stored permission maps: members can read/send/leave, moderators reserve future moderation capabilities, admins can manage ordinary membership, and owners can manage roles/admins.
- Group creation can mark selected initial members as admins or moderators; later role assignment stays owner-only.
- Future group governance can add `GroupGovernanceMode.owner` and a later `adminCouncil` mode, but ownerless/decentralized groups need signed proposals, votes, quorum rules, conflict handling, and owner restoration by vote.
- Relays in `v0.3.2` relay only manifests and small control messages by default; large relay-backed file storage belongs to the later background package.
- Future mesh support reuses the same chunk model, allowing trusted peers or desktop nodes to cache encrypted chunks without reading content.
- Route ranking stays: LAN first, direct internet second, relay third, then pending retry.
- Route identity includes protocol from `v0.1`; TCP and UDP variants are checked independently so UDP-only hosts can still be used.
- LAN identity from `v0.1` includes ordinary Wi-Fi/LAN interfaces and mobile-hotspot host interfaces; the hotspot host must advertise and use its own hotspot-side address just like any other LAN address.
- Discovery must not rely only on passive broadcast/multicast because mobile hotspots may suppress client-to-client broadcasts or isolate stations; pairing and path refresh should also use directed subnet probes and existing contact route hints.
- LAN messaging must work when the device is the hotspot host, when it is a hotspot client, and when one side later leaves the hotspot and continues over internet or relay routes without re-pairing.
- Bare relay entries are protocol auto-detected in `v0.1`; clients probe TCP and UDP and save the protocol(s) that answer, while explicit `tcp://` and `udp://` remain available as overrides.
- Existing relay hosts are re-probed for TCP/UDP sibling protocols during relay checks, so a protocol that starts working later can be added and a stopped protocol is only marked unavailable for that route.
- `v0.1` latency work treats LAN/direct relay stores as push events inside the receiving local relay and keeps a fast local inbox poll as backup; slow internet relay checks must not block app startup.
- Android `v0.1` background behavior includes a toggleable foreground runtime and notifications, with explicit warning that OS battery/background restrictions can still delay or block delivery notices.
- Relay health includes a relay instance id from `v0.1`; clients can recognize that a LAN IP and public domain are aliases for the same relay while still ranking each endpoint independently.
- Debug relay checks use configured relays plus trusted contact relay endpoints and cached same-relay aliases, so a public endpoint outage does not hide a reachable LAN alias of the same relay.
- Future route-provider growth should prefer explicit overlay/tunnel routes such as WireGuard/Tailscale/ZeroTier-style connectivity as another direct route source; proprietary remote-desktop/game-stream relays are not a base transport dependency.
- Multi-device identity remains later unless permissions expose a hard blocker: live sync should use encrypted per-account/per-device relay mailboxes or encrypted snapshots for Telegram-like continuity.
- Encrypted backups are complementary, WhatsApp-like vault recovery for restore, device loss, and history portability; they are not a replacement for live sync.
- Relay sync and backups can coexist: relay sync serves active devices, while backup vaults serve recovery and migration.
- Multi-device/sync concerns include quotas, media storage cost, replay/conflict handling, per-device keys, device revocation, background delivery, and encrypted history migration.

## Minimal Relay Package
- Required in `v0.1`: standalone TCP/UDP relay app/package with `health`, relay instance id, encrypted envelope `store`/`fetch`, reusable pairing announcements for codephrase discovery, queue TTL, basic quotas, per-IP rate limits, and debug loopback.
- Required in `v0.3`: signed default relay list, custom relay list UX polish, relay identity keys, relay health scoring, and stronger abuse controls.
- Default relay list is the `v0.1`/`v0.3` answer for “different relays can still find each other”; federation is deferred.
- Relay federation comes later and should gossip only bounded rendezvous metadata, not plaintext or unrestricted queues.

## Relay Tiers
- **Tier 1 — Text envelopes (`v0.1`/`v0.3`, current).** Store-and-forward mailbox for small encrypted text envelopes, short TTL, per-IP rate limits, no media storage. This is what the relay implements today.
- **Tier 2 — Small attachments (`v0.3.1`).** Short-lived encrypted object store for images and small files up to a low single-digit MB cap, TTL on the order of a day. Direct/LAN routes are still preferred; relay holds the blob only when both peers are offline or NAT-blocked.
- **Tier 3 — Larger files / longer caching (`v0.3.2`).** Chunked content-addressed encrypted store for bigger files, multi-day caching, per-chunk fetch from multiple online peers (torrent-like). Relay caches metadata + chunks for offline recipients up to a quota; group attachments fan out manifests via Tier 1.
- **Tier 4 — Audio calls (post-`v0.3.2`).** P2P/LAN preferred; relay only handles initial signaling (codephrase rendezvous + ICE-style candidate exchange) and TURN-style fallback when both peers are NAT/firewall-blocked. Relay never decodes media. Roaming between networks during a call must not drop the call; see roaming/recovery below.
- **Tier 5 — Video calls (later).** Same model as Tier 4 with higher bandwidth ceilings and stricter LAN-first preference. P2P-only by default for groups; relay TURN is opt-in and rate-limited.

### Roaming and recovery
- Switching networks (Wi-Fi ↔ cellular ↔ LAN ↔ hotspot) must not be fatal for Tier 2/3 transfers or Tier 4/5 calls.
- File transfers (Tier 2/3) use resumable chunk state so a network change pauses transfer and resumes from the last verified chunk hash on the new route.
- Calls (Tier 4/5) re-negotiate ICE candidates on interface change; the relay continues to forward signaling so the new candidate pair can be promoted without re-dialing.
- Recovery is opportunistic: best-available route wins, LAN/direct beat relay, but a brief relay leg during the swap is acceptable.
- The relay never persists Tier 4/5 media beyond the duration needed for active TURN traffic; recovery state lives on the clients.

## Relay Mesh Routing
A future federation gossip layer between relays, inspired by OSPF link-state routing. The goal is to let multiple relays cooperate so two recipients on different relays can be reached over the cheapest/fastest path — sometimes via a direct relay, sometimes via a multi-hop relay chain, sometimes by splitting traffic across several paths. This sits underneath the Relay Tiers above; tier semantics (envelope size, TTL, media handling) are unchanged when traffic transits multiple relays.

- **Link-state advertisements (LSAs).** Each federated relay periodically advertises its neighbor relays and per-neighbor cost vector (latency, observed bandwidth, residual quota, operator-tagged cost-per-byte). LSAs flood the federation; each relay keeps a topology view and recomputes shortest paths on change.
- **Cost metric.** Composite of measured RTT, observed throughput, queue depth, and an operator-set policy weight. Operators can pin "prefer cheap" or "prefer fast" defaults; clients can hint per-message (e.g. prefer-fast for interactive text, prefer-cheap for large attachments).
- **Per-message routing.** For an envelope addressed to `relay_id=X`, the originating relay picks the cheapest weighted path to X from its current view; mid-path relays only carry encrypted, length-bounded payloads and never see plaintext.
- **Integration with "devices can be relays".** Trusted-peer/desktop mesh nodes (per PLAN.md's later mesh work) participate as low-priority relay peers in the same LSA gossip, so a friend's always-on desktop can serve as a one-hop bridge between two NAT-blocked phones without going through a public relay. Their LSAs are weighted down by default (residential bandwidth, low quota) so they aren't picked over real relays unless they're materially cheaper.
- **Multi-path fan-out for Tier 3 chunks.** For torrent-like file delivery, the chunk fetcher may request different chunks down different paths in parallel, so two-relay or three-relay mesh paths add throughput rather than just redundancy. The receiver's chunk-assembly logic is identical regardless of how many paths were used.
- **Per-operator torrent toggle.** Operators on networks that forbid torrent-style multi-path behavior (some hosting providers, some institutional networks) can flip a `torrent_fanout = false` flag on their relay's LSA. That relay then advertises itself as single-path-only; multi-path fetchers will route around it. This is policy-level, not capability-level — the relay still serves Tier 3 traffic, just one stream at a time.
- **Federation membership.** Federation is opt-in per operator and signed: only relays whose identity keys (introduced in v0.3.0-nightly.3) appear in a signed federation roster participate in LSA flooding. Rogue relays cannot poison the topology view of opted-in peers.
- **Privacy boundaries.** LSAs carry routing metadata (neighbor lists, cost vectors, capacity, torrent toggle), never user-level information. Federation does not gossip mailbox contents, recipient identities, or codephrase tables — those remain per-relay private state.
- **Failure handling.** Stale LSAs (no refresh within N minutes) are aged out and the topology is recomputed; a relay that disappears mid-route causes the originating relay to re-pick a path and retry on the next attempt. The client's existing relay-health scoring still applies on top — a federation path that consistently fails is downweighted just like a single relay would be.
- **Phasing.** Federation gossip is later than v0.3.0 stable; the v0.3.0-nightly.3 relay identity keys are the prerequisite. Initial federation deployment can be a small static roster (signed by the same key as the default relay list) before any dynamic peering UX exists.

## Test Plan
- `v0.1` relay tests: standalone relay unit tests for pairing announcement reuse, consumed message queues, queue caps, fetch caps, mailbox validation, UDP request handling, and app debug self-test checks for route protocol coverage, relay alias grouping, relay store/fetch, plus reusable pairing announcements.
- `v0.1.x` hotspot/LAN tests: pair and message between an Android hotspot host and a hotspot client, verify the hotspot host itself can chat through its own hotspot, verify route refresh when hotspot internet backhaul exists or disappears, and verify fallback from hotspot LAN to relay/internet after the hotspot connection ends.
- `v0.1.x` discovery hardening tests: mobile-hotspot scenarios where broadcast discovery is weak or blocked must still pair and refresh routes using directed probes and remembered route hints.
- `v0.2` group permission tests: role field round-trip and legacy load, role-list precedence normalization, owner role assignment, admin add/remove scope, moderator/member denial, membership update propagation to non-contact group members, and immediate permission loss after removal/demotion.
- `v0.3` LAN lobby tests: discover LAN participants, send/receive lobby messages without contacts, leave/rejoin LAN, duplicate suppression, warning that lobby users are untrusted.
- `v0.3` relay tests: signed default relay list validation, expired/tampered list rejection, codephrase discovery across default relays, queue TTL, quota/rate-limit behavior.
- `v0.3.1` attachment tests: direct 1:1 image/file send, cancel, resume, failed route fallback, hash verification, encrypted local storage, receiver offline behavior.
- `v0.3.2` group transfer tests: manifest fanout, chunk fetch from multiple online members, missing chunk retry, removed-member exclusion from future files, corrupted chunk rejection.
- Future mesh tests: encrypted chunk cache, peer availability changes, cache eviction, no plaintext exposure, route ranking between direct peer and mesh cache.

## Assumptions
- “Free-for-all” LAN chat means simple local-network lobby, not trusted identity, not internet-visible, and not part of encrypted contact history by default.
- Mobile hotspot links count as LAN/local-network routes even if the hotspot host is a phone and even if the WAN side is metered, NATed, or temporarily absent.
- “Direct as minimal” for files means one sender to one receiver over an available direct route, with relay fallback only for metadata/control unless explicitly enabled later.
- “Torrent-like for groups” means encrypted chunk swarm among authorized group members, not public BitTorrent compatibility.
- Group roles are permissions only in the current implementation; decentralized voting, ownerless groups, admin councils, tier-2 relay sync, and encrypted backup restore are documented future work.
- Moderators are persisted and displayed now, but message moderation, attachment moderation, and file controls are future capabilities.
- Reusing Sunshine/Moonlight, AnyDesk, RustDesk, or similar remote-desktop/game-stream control servers as generic Conest relays is out of scope; the supported integration path is separate Conest relay deployment or a future explicit overlay-network route provider.
- The bigger Matrix/Telegram-style package is later than `v0.5` because it needs mature relay, media storage, quotas, push/background behavior, and multi-device identity.

## WebSocket push for sub-100ms delivery (future, post-`v0.3.2`)

The `v0.3.2` long-poll path (relay `wait_ms` + per-mailbox `Condvar`) drops
median delivery to ~50–300 ms when both peers are online. The next ceiling
is true push — a persistent bidirectional channel that doesn't pay even a
single HTTP request's worth of latency on each delivery.

- **Land WebSocket on the current Tier-1 relays only if it doesn't add more
  resource pressure than the existing TCP/HTTP listeners.** The relay is
  fully synchronous (`std::thread`); a per-client WebSocket would hold one
  thread per connected mailbox indefinitely, where today a long-poll holds
  one thread for at most ~25 s. If active-connection counts exceed what
  blocking threads can serve cleanly, hold WebSocket back until the Tier 2
  / Tier 3 build-out (chunked file storage) — that work already justifies
  upgrading the relay to an async runtime, so WebSocket can land alongside
  it without a separate threading rewrite.
- **Always run TCP/HTTP alongside WebSocket on the same relay**, not as an
  either/or. Clients try WebSocket first; on failure (handshake refused,
  link drops, network forbids it) they fall back to TCP/HTTP with the
  existing long-poll path. Operators that can't enable a WebSocket
  listener simply don't; clients still work via the older transports with
  near-Telegram latency thanks to long-poll.
- Client connection lifecycle, reconnect with exponential backoff, and
  ping/pong liveness all need to be designed before this lands — the
  long-poll path doesn't need any of that because the HTTP request itself
  is the liveness signal and the underlying TCP socket lifecycle is the
  same as any other request.

## Censorship-resistant relay-reaching transports (experimental, target `v0.5`)

For users on networks that block plaintext TCP/UDP/HTTP to a Conest relay, support wrapping the relay protocol inside obfuscation layers inspired by VLESS / Xray / REALITY / Trojan. Goal: a working route to a public relay survives DPI-based protocol fingerprinting and TLS-based filtering.

- Treat each obfuscated path as an additional listener on the relay (its own port) and as an alternate `PeerRouteProtocol` value on the client (`vless`, `reality`, `trojan` are likely names, preserved through `routeKey` so health scoring is per-transport).
- Configuration is per-relay. An operator opts in by enabling the obfuscated listener and publishing the relevant key/SNI parameters in a signed addendum to the default-relay manifest (schema v4); the bundled default list can ship those parameters once the format is stable.
- Client picks the obfuscated transport when (a) the user explicitly enables censorship-resistant mode or (b) plain TCP/UDP/HTTP routes fail enough probes to trigger fallback. Health scoring already supports per-transport ranking.
- Plain transports remain the default. Obfuscated transport is opt-in to avoid pulling in heavy TLS/uTLS stacks for the majority of users; mobile builds especially need this to be a strict opt-in.
- Threat model: defeats DPI-based protocol fingerprinting; does not defeat targeted analysis, blanket TLS MITM, or compromised CA / endpoint blocking. Document the limits where the feature ships in-app.
- Phasing depends on: stable relay identity + multi-protocol routing (already shipped in `v0.3.0`–`v0.3.1`), and a settled per-protocol abuse-control story so an obfuscated listener can be rate-limited like the plain listeners.

## LAN / group light store-and-forward (target `v0.4`)

When no relay is reachable AND no group member is running as a Tier-1 relay, allow online group members on the same LAN to opportunistically buffer encrypted envelopes destined for currently-offline group peers. Same idea for 1:1 chats when both contacts are on the same LAN but a relay has just gone dark.

- LAN-first only. Buffer-and-forward happens between members on the same LAN segment, discovered via the existing mDNS / directed-subnet probes. Internet-side peer store-and-forward stays out of scope here — that's what Tier 1 / Tier 3 relays exist for.
- Bounded per-member quota (target 4 MB) and TTL (target 24 h). FIFO eviction. Members can opt out per group.
- Forwarded envelopes are **never decrypted** by the carrier — the same content-addressed encryption used for relay store-and-forward today applies, and the LAN carrier never needs a payload key.
- Acknowledgement path: when the recipient comes online and pulls the buffered envelope, it sends back a `lan_handoff_ack` so every carrier can drop its copy. Without the ack, carriers eventually evict on TTL.
- Threat model: a hostile group member could selectively withhold envelopes. Mitigated by recipients pulling from *all* available carriers and reconciling by message-id. Plaintext stays inaccessible.
- Phasing dependencies: robust LAN discovery (`v0.4` polish), the existing group key model (`v0.2`), no new envelope schema. Mostly state + handoff control messages on top of what's already there.

## Self-updating relays + web app + ghost mode + logged-in devices

Feasibility writeup; design only, no code committed in v0.3.3.

### Self-updating relay (target `v0.4`)
- **Design**: the relay binary fetches a versioned manifest from a configured update URL (default: the project's signed update endpoint, same pattern as the existing signed-default-relays manifest). The manifest carries `{ version, channel, urls[], sha256, signature }`. The relay verifies the signature against a pinned Ed25519 root key, downloads the new binary, verifies the binary's own signature, and atomically renames it into place over the running executable (or stages it for the next restart on Windows-style systems where in-place replace isn't allowed).
- **Operator opt-in**: a `[update]` block in the relay config — `enabled = false` by default. Operators who want auto-update set `enabled = true` plus optionally pin a channel (`stable` / `nightly`). Without opt-in the relay never reaches out for updates.
- **Safety caveats**: pinned root key rotation requires a multi-version overlap (new manifest signed by both old + new keys for at least 90 days before retiring the old key); emergency revocation channel needed (a `revoke:` field that names compromised versions); manifest must be replay-protected via monotonic version + signed-time.
- **Failure modes covered**: signature mismatch → no update; binary download truncated → SHA mismatch → no update; new binary fails to start → roll back via the staged-rename pattern (keep the previous binary at `conest_relay.prev` for one boot cycle).
- **Feasibility verdict**: **green**. Pattern is mature (Tailscale, sshuttle, half the Go ecosystem). The signed-manifest infrastructure already exists for default-relay distribution; this is a parallel pipeline for binary updates. Estimated 1–2 nightlies.

### Web app on relays (target `v0.5`)
- **Design**: a static SPA bundle served via HTTP from the relay's existing TCP/HTTP transport at `/app`. The SPA implements the same X25519 pairing + ChaCha20 envelope encryption as the native client, with its key material kept in IndexedDB (regular session) or in-memory only (ghost mode).
- **Login flow — Telegram Web's QR pattern, inverted for trust**:
  1. On first load, the web app generates an ephemeral X25519 keypair + session id and renders both as a QR code in the browser.
  2. The user's *already-trusted mobile app* scans that QR via the existing `mobile_scanner` integration.
  3. The mobile derives a shared secret via X25519, signs an authorization scoped to a fresh per-device mailbox subkey (NOT the root identity key), and posts the signed authorization through the relay's pairing rendezvous mailbox.
  4. The web app polls the rendezvous mailbox, decrypts the authorization with the shared secret, stores its session keys, and is now logged in.
  5. The mobile shows a confirmation prompt naming the relay + browser/UA snippet from the QR payload, so the user can decline a stale QR.
- **Key isolation**: the web app NEVER sees the root identity key. It only ever has a session-scoped subkey that the mobile can revoke independently. Compromise of the browser doesn't compromise other devices.
- **Safety caveats**: web crypto is harder to harden than native — WebCrypto is fine for the primitives, but IndexedDB key storage is vulnerable to XSS; the SPA must serve under a strict CSP (no inline scripts, no eval, no `unsafe-inline`); pairing UX needs a persistent "Web session — last activity X" banner with a one-tap revoke; the relay must serve the SPA over HTTPS only (operator MUST configure TLS; HTTP serves a redirect-only).
- **Threat model**: a malicious relay that serves a tampered SPA can phish the user, so the QR payload SHOULD include the expected SHA-256 of the SPA bundle and the mobile app SHOULD verify the served bundle matches before authorizing. Optional but recommended hardening.
- **Suitability**: guest sessions, quick-access on someone else's laptop, no-install onboarding. **Not a replacement for the native client for daily use** — the native client gets proper key storage + push delivery + background sync.
- **Feasibility verdict**: **yellow** — straightforward to wire up, but the security model needs careful design + a hostile-input round of review before any roll-out. Estimated 3–5 nightlies.

### Ghost mode (target `v0.5`, alongside web app)
- **Design**: a session-only identity with no vault persistence. All keys clear after N hours of inactivity (configurable, default 4 h) OR on tab close. Same QR-scan login flow as the web app, but the mobile signs a ghost-scoped authorization with a TTL embedded in the signed payload — the relay tracks the TTL and refuses to surface mailbox content past it without re-authorization.
- **Key material**: ephemeral X25519 keypair generated per session; never persisted to disk. The session subkey signed by the mobile is also short-lived.
- **UI affordances**: a persistent banner with a countdown timer ("Ghost session — 3h 12m remaining"); a prominent "End session" button that wipes IndexedDB + redirects to the QR screen.
- **Safety caveats**: ghost-mode contacts can be impersonated if the session key leaks during the active TTL; ghost sessions must show a persistent banner identifying themselves as ghost (so a contact paired in ghost mode knows the session won't survive); compatible with single-device only — multi-device ghost sessions invite session-stealing.
- **Feasibility verdict**: **yellow** — same caveats as the web app. The TTL machinery is the only extra cost; rest is config on top of the web-app login flow.

### Logged-in devices tab (target `v0.5`, alongside web app)
- **Design**: a new Settings tab listing every active session — native devices paired the existing way, plus each web/ghost session, with last-activity timestamp, IP-prefix hash (`/24` so it's identifiable but not pinpointable), the channel + UA snippet, and a one-tap **Revoke** button.
- **Revocation**: publishes a signed revocation envelope through the relay; every other client (and the relay itself, since it tracks active session subkeys per account) drops the named subkey from its allow-list. The revoked session is bounced on its next poll.
- **Why ship this with the web app, not multi-device**: the user needs to be able to audit + cut access the moment they pair a web/ghost session. Waiting for full multi-device login (`v0.6+`) leaves a gap where a stale web session could outlive its welcome.
- **Feasibility verdict**: **green** with the underlying subkey machinery in place. ~1 nightly of UI + signed-envelope plumbing.

### Multi-device login (target `v0.6+`)
- Per-account encrypted relay mailboxes with per-device subkeys, mirrored history via signed snapshots. The web-app/QR machinery in v0.5 lays the groundwork — multi-device adds full history sync, per-device key rotation, and conflict handling. Cross-reference rather than re-design here; see the multi-device section earlier in this PLAN.
- **Feasibility verdict**: **green-with-caveats** — the work is well-scoped but large (history sync, conflict handling, per-device push). Estimated 5–10 nightlies after the v0.5 foundations land.

### Resumable attachments across app restart (target `v0.4`)
- Each `_InboundAttachmentState` snapshots to the vault on every chunk write: `{ attachmentId, parentMessageId, peerDeviceId, descriptor, received_bitmask }` plus a per-attachment `chunks-<id>.bin` partial file containing only the received chunk bytes in offset order with a small header naming which chunk indices are filled.
- On boot, the controller scans `attachmentRoot/inbound-pending/` and re-hydrates the in-memory `_inboundAttachments` map; for each entry, immediately schedules an `attachment_resume` envelope to the original sender that names the highest contiguous index received.
- Outbound side persists `{ attachmentId, parentMessageId, peerDeviceId, descriptor, chunks_offsets_in_source }`. The actual source bytes live in the existing `assembledAttachments` cache (sender keeps a copy already). On boot, the queue worker rebuilds the per-contact queue from these snapshots.
- New envelope `attachment_resume` payload: `{ attachmentId, lastContiguousIndex }`. Sender responds with the next chunk from `lastContiguousIndex + 1`.
- Vault schema gets a new key `inboundAttachmentSnapshots: List<...>` and `outboundAttachmentSnapshots: List<...>`. Migration: old vaults with no snapshots resume cleanly (the maps just start empty).
- Open questions: garbage-collection of stale snapshots when the parent ChatMessage is deleted across restart; quota on the partial-chunk directory; security review of cross-restart key material handling for `attachmentKey`.
- **Feasibility verdict**: **green-with-caveats**. The chunk math + vault format work is ~3 nightlies; the security review for persisting chunk keys is the bigger ask.

### Per-relay max-envelope-bytes downgrade pause (target `v0.4` alongside the above)
- The relay's `health` response (introduced in v0.3.0 nightlies) exposes `max_envelope_bytes`. Today, in-flight transfers don't react when the selected relay changes; if the new relay can't fit the chunk size, the transfer silently stalls.
- Wire `MessengerController._onRouteHealthChanged` (or a similar hook on relay-selection change) to check every in-flight outbound's `descriptor.chunkSize` against the new effective relay cap. If oversize, call `pauseAttachment(id)` and surface a status "Paused: current relay can't handle this file size. Waiting for a larger relay or LAN."
- Auto-resume when LAN re-appears (LAN cap is unlimited) OR when a relay with sufficient `max_envelope_bytes` is selected.
- **Feasibility verdict**: **green** once the resumable-attachments work is in.
