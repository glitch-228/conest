# M38: stealth for heavily censored networks

Read `/home/glitch/Documents/conest/PLAN_AGENTS.md` in full first. It holds the shared rules: Lanes, Design note first, Known pitfalls 1–20, Strict fakes, and "Transports and networks follow one design".

- **Worktree:** `/home/glitch/Documents/conest/.worktrees/agent-m38`
- **Branch:** `agent/m38-stealth`
- **Base:** `integration/g7-g8` (04d70fb).
- **Lanes:**
  - **Careful:** everything on the wire (handshakes, framing, the relay's outer layer, TLS behaviour, probing and fallbacks) and the security of the relay.
  - **Fast:** the settings UI and texts.
- **Start with the design note** in this file. It covers the approach, the invariants checked against Known pitfalls 1–20, the failure cases, and the tests with their strict fakes. Then stop and report. Implement only after the design review passes.

## Background (read only)

The maintainer's plan is `/home/glitch/.claude/plans/velvet-seeking-walrus.md`. The relevant sections:
- **"M38. Stealth transports"**, under "Update 2026-10-13". It lists the five options:
  - TLS 443 with a decoy;
  - a Reality-like handshake;
  - Hysteria2-like QUIC;
  - SSH;
  - Conest's own variant.
- **"Group 2 (agent A): M26, then M38"**, under "Order from v0.4.1". It covers the relay outer layer, client-side anti-DPI (DoH, ClientHello fragmentation, ECH, a browser-like fingerprint), and less obvious signatures (the beacon, the relay's UDP JSON and odd headers).
- **The 2026-10-30 order, Group B item 3:** "M38: stealth … as far as it goes without a significant performance cost … Anything heavy moves to M57 (regional)."
- **The censored-network gate** (memory and plan "Update 2026-10-19"): most transports must work on the lab phone's censored Wi-Fi.

## Today (inventory first, with file:line evidence)

Part of M38 already exists from M26 and G2. Find out exactly what does:
- **Relay v2:** Noise_NK, `native/conest_relay/src/outer.rs` (TLS on 443, a WebSocket on a secret path, a decoy page), and `lib/src/relay_v2/`.
- **Circumvention:** the censorship-circumvention connector (DoH, split greeting) used by email, XMPP and others.
- **The LAN beacon:** encrypted or not, and whether it is "quiet LAN".
- **Relay UDP and v1 JSON on 7667:** what is still in the clear.
- **ECH and fingerprints:** whether any exist.

Then list what is missing against the plan's list.

## Must follow

- **Performance:** no significant cost on the normal path. Stealth switches on automatically only when probes show blocking ("blocked here" in network history), or by the user's choice. Measure the handshake and throughput cost.
- **Rust:** builds and tests run in CI only (`rust-tests.yml`). The relay is security-relevant, so active probes must get the decoy, and nothing must make an open proxy.
- **Licences:** check them before using any crate or idea (for example a uTLS-like fingerprint library). `conest_native` is MPL-2.0.
- **Compatibility:** old relays and old apps keep working. New relay features need operator opt-in, and new behaviour needs a capability.
- **Heavy work goes to M57:** anything with a significant cost or of regional value only. List those items.

## Design note

Revision 2 (2026-11-08), design note only, no code. Base 04d70fb; first written 2026-11-07. It folds in the
maintainer's answers and the Opus review (checked against the code in section 10). Evidence is `file:line` on the
base. Everything is hop-local (app to relay, or app to its own network): no peer behaviour changes, so no
contact-level `ApplicationCapability` is needed (pitfall 14). Relay features are announced by the relay in signed
health (`stats.v2`) and are operator opt-in; an app that finds nothing announced behaves as today.

### 1. Inventory: what M26/G2 already built (M38 A-D)

The stealth core exists; the plan's "Reality-like" mode is a ShadowTLS-v2-style borrowed handshake. What is
missing is reach (first contact), probe fidelity, hiding the old port, and choosing automatically without
always paying; not a new transport.

Relay (`native/conest_relay/src`)
- `OuterLayer` takes a `TcpStream` (outer.rs:42); layers `PlainLayer` (:51, unused), `TlsLayer` (:72).
  `serve_outer` (:661): relay cap 1024 (config.rs:49), per-address slot by TCP peer (:683, 16 per peer,
  config.rs:27), silent close over the cap (:679), `trust_forwarded_for=false` (:690).
- TLS on 443: rustls, ALPN `http/1.1` only (:146); WebSocket upgrade on a secret path (:241-283); everything else
  gets the decoy: built-in nginx page, `decoy-dir`, or `decoy-proxy` (:559, `Server: nginx` :625). A self-signed
  cert is trusted only if the relay identity signed its hash (`tls_cert_info` :731).
- Borrowed handshake (borrowed.rs; main.rs:176-200): forwards record by record to `--borrow-site`; the client does
  the real handshake (SNI = site), then one 0x17 record with an ephemeral X25519 key and an HMAC tag over the
  site's ServerHello random, keyed from DH with the X25519 form of the relay identity (`recognise` :386); then
  ChaCha20-Poly1305 records (<=8 KiB + 0-32 B pad) shaped as 0x17 (`tunnel` :412). Replay fails (tag bound to
  that connection's random); probes and wrong markers reach the site untouched (tests :650-690). Limits:
  relay IP != site IP, ClientHello is the client library's (:43-47, RELAY.md); idle 120 s, total 600 s (:68-71).
- v2: Noise_NK, `CNS2` + version + u16 length in the clear on the plain port (session.rs:1-17, server.rs:31). `PAD`
  frames are accepted by both ends (session.rs:78, 368-461; session.dart:405) but never sent. Sealed UDP
  (udp_sealed.rs); cleartext UDP stays, on the same socket as TCP (main.rs:113-114; legacy.rs:180).
- Port 7667 is always bound and public: v1 JSON, HTTP API with `Access-Control-Allow-Origin: *` (http.rs:278-282),
  cleartext UDP, `CNS2`; no flag moves it (config.rs:434-492). `install_relay.sh` sets up wss + decoy only
  (:34-36, :322-435), never borrowed.

App (`lib/src`)
- `PeerRouteProtocol.wss/.borrowed` (models.dart:89, persisted, append-only). `WebSocketRelayChannel` (secret path
  only after WebPKI or signed-hash cert); `BorrowedTlsChannel` (real handshake by Dart `SecureSocket` through a
  loopback tap, borrowed_tls.dart:172); picked in `_channelTo` (relay_client.dart:1239).
- A relay tells its wss and borrowed addresses inside a trusted session (on a fresh install, a plain 7667 one); the
  app adds them pinned to the same key, wss first, borrowed before the first plain entry
  (messenger_controller.dart:33487, 33528-33564): tried first everywhere, not only when blocked. Relay links carry
  `&wss=` only (relay_link.dart:26, 74); signed default manifests can carry wss (relay_defaults.dart:46); nothing
  carries borrowed.
- `Circumvention` (circumvention.dart): automatic/always/never for private DNS, split greeting, quiet LAN (:7-14).
  `automatic` is a global bool `blockedHere` (:102) from `NetworkHistory.blockedHere` (network_history.dart:388:
  dns/reset/tls/timeout failures (:230) and some other route working (:392)): any blocked route, even Tor alone,
  turns DoH and splitting on for every connector. One choke point (`secureConnect` :149) serves relay, wss,
  borrowed, sessions, email, XMPP, Nostr, the Dart Matrix client.
- DoH: 1.1.1.1, 8.8.8.8, 9.9.9.9 by IP, A+AAAA in parallel, a fresh `HttpClient` per query (doh_resolver.dart:14-18,
  133-138: up to 6 TLS handshakes per name). Split greeting: a loopback proxy (fragmenting_proxy.dart:90) cuts the
  first ClientHello mid-SNI into two TLS records and two TCP segments 10 ms apart (:54, :94). LAN beacon: sealed,
  fixed-label key (lan_beacon_codec.dart:37); cleartext still sent unless quiet LAN is active
  (messenger_controller.dart:20774).
- Tests to reuse: a fake DPI dropping a hello with the SNI in one segment, with a built-in sabotage
  (circumvention_test.dart:135); decoy byte-for-byte (outer.rs:981); prober gets the site (borrowed.rs:650).
- Absent: ECH; any measured or browser-like ClientHello; QUIC and SSH (the trait is TCP-only); circumvention for
  the native Matrix SDK, Iroh (api.rs:110), Discord/Telegram clients, link previews, update and geo fetches.

### 2. Gaps against the plan

- G1 "JSON on 7667 optional, off by default in new installs": no listener switch. G2 First contact: stealth
  addresses are learned in a plain session; borrowed is in no link, default list or installer, so a network that
  blocks 7667 and the relay's name leaves a fresh install with no route. G3 "Only when blocked": hidden/borrowed
  are always first; DoH and splitting go global on any blocked route; no cost has ever been measured.
- G4 Probe fidelity: a rustls server (no h2, own cipher order, so a JARM-style probe differs from nginx); 443 is
  exclusive. G5 Browser-like fingerprint unmeasured. G6 ECH none. G7 QUIC/SSH none. G8 `PAD` never sent, fixed
  heartbeat. G9 Resolver: fixed endpoints, no last-known-good, no keep-alive. G10 Cleartext beacon still sent.
- G11 State debt: the relay maps and `Circumvention.instance` are static, cleared only by a test helper
  (relay_client.dart:463-472), not on vault reset (pitfalls 6, 12), and keyed by `host:port` alone (S0).

### 3. What censors do on the lab phone's kind of network, and what helps

The lab Wi-Fi (memory, 2026-10: DNS sinkholing, TLS stalls, Hetzner-like hosts flaky, Tor filtered) looks like
Russian TSPU behaviour. Sources are numbered at the end.
- SNI blocking over TLS and QUIC v1 (QUIC v2 unblocked as of 2026-04) [1]. Helps: borrowed handshake (a popular
  SNI, not the relay's own name, which also sits in CT logs), DoH, splitting. Russia's ECH block survived
  segmentation or record splitting alone but fell to both [2]; we do both. Iran reportedly stopped falling for
  splitting in 2026-07 [3]: a cheap per-network bet.
- IP/ASN throttling (16 KB per connection to Cloudflare, Hetzner, DigitalOcean, OVH since 2025-06) [4]: host
  elsewhere (docs); rotation is regional (M57). TLS fingerprint blocking [5,6]: chatmail was blocked in Russia by
  its client's fingerprint (notes/TRANSPORTS-CENSORSHIP.md); Dart's hello is shared by every Flutter app, so
  blocking costs collateral (unverified until P0 captures it).
- Active probing [7]: a prober learns something only if our stack differs from the real one: borrowed forwards to
  the real site (strong), the TLS decoy is a rustls stack (weaker, G4). Whitelists (~63k allowed IPs, Yandex.Cloud
  ~20%) [8]: only borrowed with a relay in the site's network can pass; otherwise only allowlisted services
  (email), which is what the multi-route design is for.
- Flow classifiers (TLS-in-TLS, burst shape) [3,5,6]: padding does not beat them; borrowed has no inner TLS. We do
  not chase this. QUIC/UDP: SNI-filtered in Russia and China, dropped under whitelists: a QUIC layer fails where
  TCP/443 stealth fails too.

### 4. Plan: items, phases, cost and benefit

P0 measure; Phase 1 reach and state ownership (careful: relay, links, installer, relay-client state); Phase 2
choice and cost (careful: client); Phase 3 SOCKS and the beacon. Settings UI and texts are fast lane, after each
phase. New code in `lib/src/stealth/` and `native/conest_relay/src/ws_front.rs`. P0 and Phase 1 are implemented
later without a second design review; code reviews check the code against this note.

**P0. Measure first (no behaviour change; the lab is unavailable, so phone numbers wait).**
- ClientHello capture: a test listener parses Dart's hello on Linux, Android, Windows, computes JA3/JA4 and pins
  it in a fixture; an SDK bump that changes it fails a test and a human decides. This is all M38 does about the
  fingerprint (decision 4).
- Layer benchmark (Dart test that prints, over a delaying fake link): time-to-ready, MB/s and CPU per MB for
  plain, wss, borrowed. Borrowed seals every <=8 KiB record in pure-Dart ChaCha20-Poly1305 (pubspec.yaml:12-15)
  on the main isolate, on top of Noise's own pass. Bars (review M6): during a 10 MB blob on the lab phone no frame
  over 16 ms, and borrowed at least 2 MB/s (desktop CI: 10 MB/s). If the phone misses either, sealing (and the
  Noise cipher pass) moves to a worker isolate before S4 ships. Until phone numbers exist, borrowed is last in
  every order and last for blob actions.
- wss-everywhere gate (decision 3): wss is preferred on every network only if P0 shows <=2 RTT extra per pooled
  session and no jank; otherwise only when blocked. Prober corpus: section 7. Baselines go in the progress log; a
  later regression blocks the release.

**S0. State ownership (Phase 1, before links can carry borrowed; review M3).**
- Move `_v2Known`, `_v2Learning`, `_mailboxSecrets`, `_authKeys`, `_tokens`, `_udpCookies`, `_tlsCerts`, `_wssPaths`,
  `_borrowedSites` and `v2Pool` (relay_client.dart:131-144, 375, 1196-1222, 1835) into a `RelayRegistry` owned by the
  controller (a field plus reset and dispose hooks; the static API stays as a thin test default). Key every map
  `identity|host:port`. A re-announced SNI or path for the same identity replaces the entry and the stale route in
  `configuredRelays`. Today the register functions overwrite by `host:port`, so a shared link pinned to another key
  could redirect a real relay's route or make the app send an attacker-chosen SNI toward it. The add-relay
  confirmation shows a link's SNI.

**S1. Reach: bootstrap without 7667 (Phase 1; benefit high, cost low).**
- Relay link gains `&borrowed=borrowed://IP[:port]/sni` (existing route syntax, models.dart:268) and `&plain=none`
  for a relay with no public plain port (today `RelayLink` needs a plain host and adds that route,
  relay_link.dart:39; review L3). Its 512-character cap (:32) rises to 1024, tested with a 253-character SNI and an
  IPv6 literal. Signed default manifests may carry `borrowed` entries (SNI in `path`). `install_relay.sh --borrow
  SITE` writes `borrow-*` and prints the link. The app adopts link addresses pinned to the link key before adding
  them (G2 review M1) and confirms with signed health in the new session.
- IP literal (review M8): `borrowed_info` tells `public_host` (outer.rs:751), a name, so the client would look up
  the relay's own name before the disguised handshake. New `borrow-address` (IPv4 or IPv6 literal) is what the
  relay tells and the link carries; the installer detects and prints it. wss still needs a name.
- RELAY.md gains "host where the censor lets you through and borrow a site from the same network". Compat: unknown
  link parameters are ignored by older apps; old relays: nothing to adopt; no capability. An unpinned borrowed
  route is refused (`_channelTo`). Cost: none at runtime.

**S2. Reach: a relay that can hide its plain ports (Phase 1; benefit high, cost low; closes G1).**
- `plain = public|loopback|off` for TCP 7667 (default `public`). UDP shares the socket (main.rs:113-114), so
  `loopback` alone would drop sealed UDP too (review M2). New `udp-bind` (default: same as `bind`) and
  `udp-cleartext = on|off` (default on). A hidden relay keeps: with `plain=loopback` alone, no public UDP (only a
  fallback route is lost); with `udp-bind=0.0.0.0:7667 udp-cleartext=off`, public UDP answers sealed datagrams
  only and is silent otherwise. Health announces `udp_sealed` only when UDP is public. An open UDP port that
  never answers junk is a weaker tell, not zero.
- The installer's health check (`http://127.0.0.1:7667/health`, install_relay.sh:521) works with `loopback`; outer
  layers call `handle_connection` directly. `off` is manual only. Installer default (decision 2): `public` until
  the next stable ships; then `loopback` when the 443 or borrowed self-test passes; operators may close earlier.
  Apps from before G2 (stable v0.4.2) cannot use a hidden relay (docs say so). New app on an old relay: unchanged.

**S3. Fidelity: the relay behind the operator's web server (Phase 1; benefit high, cost low).**
- `ws-bind = 127.0.0.1:PORT`: a plain-WebSocket layer on the secret path reusing `websocket_bridge` (outer.rs:359).
  nginx or Caddy owns 443, the real cert and ACME, HTTP/2 and the real site, and proxies only `location =
  /<secret>` with `Upgrade`. Config refuses a non-loopback `ws-bind` unless `ws-bind-public` is set.
- Limits (review M1): behind a front every client shares one TCP peer and its 16 slots. `OuterLayer::open` returns
  the stream plus an optional peer key; for this layer `serve_outer` takes only the global permit at accept and the
  per-address slot after the upgrade head names the client. The snippet sets `proxy_set_header X-Forwarded-For
  $remote_addr` (overwrite). The layer accepts the last entry only if it parses as an IP (not `forwarded_peer`'s
  raw-string fallback, limits.rs:~101-112), else one shared "front" key with a tight cap. The global
  `trust_forwarded_for` stays false.
- Errors (review L1): the relay answers anything invalid on the secret path with an empty `404`; the snippet adds
  `proxy_intercept_errors on; error_page 400 404 500 502 504 = @site404;` so the front shows the site's own 404,
  never a 502. The app sees an ordinary `wss://domain/path`. No open proxy; loopback by default.

**S4. Choice: automatic, scoped, remembered, cheap on the normal path (Phase 2).**
- `StealthPlanner` (pure Dart, injected clock, no statics): one relay's endpoints (same pinned key) + the network's
  `RouteOutcome`s + preferences give an ordered plan of {endpoint, delay, split?, DoH?}. (a) What worked here
  recently goes first; (b) else wss first when a pinned hidden address exists and the P0 gate passed, plain next,
  borrowed last (and last for blob actions until the phone bar is met); (c) a second attempt starts 300 ms later,
  at most 2 in parallel, losers closed, only when this network is judged blocking or the last 3 attempts here
  failed; otherwise sequential as today.
- Failures (review H1): a pin or identity mismatch, or garbage in a handshake, fails that endpoint and layer only,
  is recorded as `tampered` for this network (backoff for that layer), and the other layers are still tried: a
  national CA, corporate inspection or a captive portal fails the wss pin while plain still works, and a censor can
  inject garbage on 7667. Only a completed session whose signed health shows a different key stops all layers and
  raises the existing key-change banner.
- Memory (review M5): the network id stays sha(kind|vpn|subnets) for Wi-Fi and Ethernet
  (network_history.dart:256-260); two Wi-Fis on one /24 share memory, which hysteresis bounds. Mobile data uses one
  `mobile|vpn` record whatever the addresses (cellular subnets change on every attach; unmeasured, designed as if
  true). A network with no record starts from a prior: the latest blocked network of the same kind, a hint for the
  first order, never a verdict, dropped after 24 h without a confirming failure. A success in the last 10 min beats
  backoff; backoff only reorders (a backed-off layer is still tried last, once an hour) and a success clears it;
  "blocking" needs the existing 3 blocking failures from >=2 separate attempts in 24 h, and 2 successes clear it.
- Scoped activation: DoH and splitting apply per host (its route is blocked here, or its last connect failed with
  dns/reset/tls/timeout), not globally; a first connect to an unseen host that fails that way retries once with
  DoH + split. A "helped" mark needs two confirmations and expires after 24 h (review L4: a relay-cap close looks
  like a reset, outer.rs:679). Optional additive field on `RouteOutcome` JSON. More split strategies only if the
  lab shows the current one failing; no fake or out-of-order packets (root).
- Compat: none. Cost: the normal path adds no work (tested: one dial, no loopback proxy started); blocked path <=1
  extra attempt per layer per backoff window.

**S5. Resolver resilience (Phase 2; benefit medium, cost low).**
- Endpoints (decision 8): Cloudflare, Google, Quad9, Mullvad, AdGuard, plus a user-set URL. Checked with openssl on
  2026-11-08 (review L2): the certificates of 1.1.1.1, 8.8.8.8, 9.9.9.9 and 94.140.14.14 name their IP; Mullvad's
  194.242.2.2 does not, so it needs SNI `dns.mullvad.net` with an explicit connect address. So S5 adds a small
  HTTP/1.1 DoH client on `SecureSocket` (endpoint = address + optional SNI name), which also gives keep-alive
  control. Quad9 9.9.9.9 and AdGuard 94.140.14.14 filter domains: prefer their unfiltered addresses (9.9.9.10,
  94.140.14.140; verify their certificates at implementation). Endpoints never come from network input or a relay.
- Order: staggered, one endpoint at a time 300 ms apart, A and AAAA on one keep-alive connection. Last-known-good
  (review M4): one global list, <=64 hosts x <=4 addresses, 14 days, <=8 KB in the app store (pitfall 13), so a
  first visit to a censored network has it; used only when DoH and the system lookup both fail, and only for
  connections whose TLS identity is verified or pinned, never for plain TCP to an unpinned host. Sinkhole filter
  stays; no system fallback under "always".

**S6. Shape on stealth routes only (Phase 2; benefit low, cost low; last).** Send `PAD` frames to round small
records up to buckets (256 B steps to 1 KiB) and jitter the heartbeat +-25% with one-shot timers cancelled on
close (pitfall 3). No wire change: every v2 peer already ignores `PAD`. It removes exact-size and fixed-period
tells, not flow classifiers. Cost: small messages grow <=250 B, blobs unchanged; idle wakeups must not rise.

**S7. Phase 3.** S7b Bring your own tunnel (decision 1): outbound SOCKS5 (hostnames sent to the proxy, never
resolved locally) and HTTP CONNECT in `Circumvention`, for users who already run Xray, Hysteria2, `ssh -D` or
Psiphon; this answers "SSH" and "Hysteria2" without embedding them. Native Matrix, Iroh and Tor need their own
proxy settings (Iroh's relay client: unverified). Credentials in the vault, never logged. S7c Beacon sunset
(decision 7): `quietLan` default goes sealed-only in the stable after the first stable that ships the sealed
beacon; cleartext is accepted one more stable. A release-policy step, no new wire.

**To M57 (heavy or regional).**
- Native BoringSSL fingerprint client (decision 4): a Chrome-like hello via `boring` as the loopback tap; revisit
  if P0 shows Dart's hello is rare or unlike browsers. Needs CI builds on Android, Linux, Windows, <=1.5 MB per
  ABI, no symbol clash with aws-lc-sys or the Dart VM's BoringSSL, and a profile-update routine.
- SNI router on 443 (was S7d; review M7): a security-sensitive parser of mostly regional value, tying the borrowed
  IP to the relay's domain through DNS and CT logs.
- Hysteria2-like QUIC (whitelists drop UDP first, QUIC v1 SNI is filtered in Russia and China, Dart has no QUIC,
  so `quinn` in native, a stream FFI and a UDP-capable layer trait; Iroh covers open UDP). SSH layer
  (identifiable, often throttled; S7b covers it). ECH (dart:io has none, rustls only client ECH, Cloudflare's
  static outer SNI is blocked in Russia [2]). Fake/out-of-order packets (root), 16 KB throttle rotation, cover
  traffic against flow classifiers, whitelisted-ASN deployments as code.

Security, all items. No open proxy: borrowed forwards only to the operator's `borrow-site`, `decoy-proxy` only to
the operator's upstream, `ws-bind` carries only the relay's protocols, the SOCKS client is outbound to a proxy the
user typed. Probes get the decoy or the real site. The secret path is a bearer token inside TLS, not rotated
(decision 5; M52). Replay: borrowed tags bind to the site's per-connection random; v2 has Noise; sealed UDP keeps
cookies and budgets. Everything is bounded; no secret path, key or token is logged.
Licences: P0, S0-S6 and S7b add no crate (the SOCKS client is our own ~200 lines). The M57 items would use
`boring`/BoringSSL (Apache-2.0 plus OpenSSL/ISC terms), `quinn` (MIT/Apache-2.0), `russh` (Apache-2.0), from
memory; rustls (Apache-2.0/MIT/ISC) and wreq (Apache-2.0) were read from public pages. Go uTLS is unusable;
impit's patched rustls is unchecked. `conest_native` is MPL-2.0, which takes all of these.

### 5. Invariants against Known pitfalls 1-20

- 1 Connect attempts (plan, race, DoH) run in the transport's connect step, never in inbound processing; the
  planner is pure. 2, 16 Races finish before sealing: the envelope is encrypted after a winner exists and the
  transport's turn is taken; a loser never holds a sealed envelope. 3 Stagger and jitter timers are one-shot,
  cancelled on session close, dispose, vault reset, cold mode. 4 Sessions are leases: a cut mid-fetch leaves
  leases unacknowledged. 5 A relay-cap or limiter refusal is not a layer failure.
- 6, 12 S0 removes the statics and clears the registry on reset and dispose; every map has a cap and expiry (LKG
  <=64 hosts, plan memory <=32 routes per network, DoH cache 256). 7 No hold conditions. 8, 15 Layers are ranked
  by verified signed health and receipts, not connect or TLS success: a decoy answer is a failure. 9 Linked and
  learned addresses are pinned and key-checked first and cannot overwrite another identity's entry (S0).
- 10 Failure counters run on every connect path (poll, long poll, subscribe, UDP, blob, LAN), one test each.
  11 Backoff uses timers, not recursion. 13 Vault growth: the global LKG list (<=8 KB) and an optional strategy
  field per route. 14 Hop-local; relay features announced in signed health. 17 Attempt caps and per-network
  backoff; a dead layer is skipped, never waited on at the head of the send queue; a mismatch fails its own layer
  only (H1). 18 Additive JSON only; `plain` and `udp-cleartext` default to today's behaviour. 19 Parsing at
  connect time; borrowed sealing leaves the main isolate if P0 misses its bar. 20 Planner tests use the injected clock.

### 6. Failure cases

- Stealth-only relay, app has only `host:7667`: `refused` is not a blocking kind (network_history.dart:230); the
  app says the relay needs its link. Wrong or rotated secret path (decoy answered): "path rejected", no retry on it.
- TLS interception (national CA, corporate box, captive portal): a failed wss pin fails that layer only; with a CA
  the device trusts, WebPKI passes and the secret path reaches the interceptor (a bearer token; Noise then fails the
  identity check, the layer is marked `tampered`). Borrowed fails under interception (its tag binds to the site's
  own ServerHello random); plain is Noise-protected. The relay stays reachable (H1).
- Relay or per-address cap: the silent close looks like `reset` (outer.rs:679); scoped activation and the two-
  confirmation rule limit the harm. Borrowed site down: the relay closes silently (borrowed.rs:236), other layers
  carry on, the operator log warns. Site on TLS 1.2, HelloRetryRequest or resumption: untested today, so Phase 1
  adds tests; until then docs say pick a TLS 1.3 site.
- DPI reassembles records, or whitelists IP+SNI: the split fails or borrowed resets after the hello; backoff grows,
  attempts are capped, the screen says what this network lets through and points at email/Nostr. DoH endpoints
  blocked: LKG (pinned or verified TLS only), then system (never under "always"), then a dns error.
- 16 KB throttle: the session dies mid-fetch; leases replay after reconnect. `ws-bind` public by mistake: config
  refuses; non-IP XFF: shared front key; a prober on the secret path behind the front sees the site's own 404.
  Vault reset with channels open: channels close, the registry clears.

### 7. Tests (strict fakes; * marks a sabotage check)

Dart (`flutter test`):
- Fake DPI family extending circumvention_test.dart:135: (a) SNI in one segment (exists); (b) reassembles TCP but
  not TLS records, so only the record split passes *; (c) reassembles records too: the planner moves on, attempts
  capped *; (d) IP+SNI allowlist: borrowed passes only for an allowed pair; (e) cuts after 16 KB per connection:
  clean end, leases replay; (f) fake MITM on wss (wrong cert, and a trusted-CA one) while plain works: relay stays
  reachable, layer marked `tampered`, only a different key in signed health stops all layers *.
- Planner (injected clock, fake channel factory): a healthy network gives one dial and starts no proxy * (sabotage:
  always start); stagger only when blocking is judged, losers closed *; success beats backoff, 2 successes clear,
  a backed-off layer is retried last; two Wi-Fis on one subnet; the `mobile|vpn` key survives an address change; a
  prior expires after 24 h; failure counters per connect path; scoped activation (Tor blocked, Matrix stays plain)
  *; a relay-cap close cannot set "helped" alone *.
- State: maps keyed `identity|host:port`; a link pinned to another key cannot overwrite a real relay's SNI or path
  *; a re-announced SNI replaces the old route; the registry clears on vault reset *.
- Resolver: a fake DoH server counts TLS accepts (1 per N queries) *; an endpoint whose certificate lacks its IP
  needs its SNI; staggered order; LKG global, only for pinned or verified TLS, never plain TCP *. Fake
  SOCKS5/CONNECT server (strict): auth when set, hostname sent as a name and never resolved locally *, truncated,
  slow, wrong-version and over-long replies.
- Links: `&borrowed=` and `&plain=none` parsed, bad forms rejected, pinned before adding *, a 253-character SNI and
  an IPv6 literal fit the cap, an old reader ignores them. Shape: sizes fall into buckets, an old-client fake that
  ignores `PAD` works, idle wakeups do not rise.
Rust (CI only; sabotage runs on `sabotage/m38-<item>` branches as PLAN_AGENTS describes):
- Active prober (new, strict): the existing fake site and decoy as reference versus each listener, for a corpus:
  `GET /`, secret path without upgrade, wrong path, bad upgrade key or version, HTTP/2 preface, hello without SNI,
  wrong SNI, TLS 1.2 only, a truncated hello that stalls, random bytes, `CNS2\x01`, a recorded valid borrowed
  marker replayed on a new connection * (sabotage: bind the tag to nothing; the replay must then succeed and the
  test fail), a recorded valid upgrade replayed. Bytes equal the reference's (Date masked). Review L1: idle-close
  and lifetime versus the site; the relay's re-framing versus the site's TCP segmentation (it writes each record
  separately with TCP_NODELAY, so the site's coalesced first flight leaves as small segments: forward the records
  of one upstream read in one write and assert the write sizes match) *; behind a fake front a non-upgrade or
  bad-key request on the secret path looks like a wrong path, no 502 *.
- `plain=loopback/off`: the public interface refuses TCP; sealed UDP still answers on a public `udp-bind` with
  `udp-cleartext=off` and cleartext datagrams get silence *; the health-check address answers *. `ws-bind` behind a
  fake front: 16 clients through one front are not capped as one peer *, a non-IP XFF uses the shared key,
  non-loopback bind refused *. Borrowed with a TLS 1.2 site and a HelloRetryRequest site; caps unchanged, slots
  released on every exit path.

### 8. Lab checks (the maintainer; lab phone Wi-Fi and Windows, no VPN; the lab is unavailable for now)

- L1 Per layer to the lab relay (plain 7667, wss 443, borrowed 443), each with DoH and split on and off: reached
  or not, and how it failed. L2 Dart's ClientHello from phone and Windows, captured on a laptop hotspot; JA3/JA4
  against Chrome. L3 From an outside network, the prober corpus against the lab relay plus a JARM or
  `ssl-enum-ciphers` run, versus the real site and versus nginx. L4 On the phone: time-to-ready and MB/s per layer,
  the P0 bars, idle wakeups over an hour (`dumpsys batterystats`).
- L5 Old app on a `plain=loopback` relay (expected: cannot connect; the new app works from the link); new app on
  an old relay. L6 If a Hetzner-class host is at hand: bytes until stall (the 16 KB check). L7 The chosen borrowed
  site from the lab phone's network and from the relay host (`openssl s_client -tls1_3`).

### 9. Decisions (maintainer, 2026-11-08) and what is still open

Decided, and folded in above: S7b SOCKS5/CONNECT in Phase 3 (1); plain port open on new installs until the next
stable ships, then `loopback` after the self-test (2); wss everywhere only if P0 shows <=2 RTT and no jank (3);
native fingerprint client to M57 (4); secret-path enumeration accepted, M52 covers rotation (5); beacon
sealed-only one stable after it first ships in a stable (7); DoH adds Quad9, Mullvad, AdGuard (8).
Still open: (a) the user's confirmation of the borrowed site below (6); (b) the date of the next stable, which
flips the installer default; (c) whether one `mobile|vpn` record misleads in practice (then Android MCC/MNC
through a Kotlin channel).

**Borrowed site for the lab relay (proposal; nothing is set until the user confirms).** The lab relay is
177.1.187.103: Frankfurt, AS213520 (Senko Digital). The site should be large and ordinary, speak TLS 1.3 (the
borrowed flow assumes it) and be reachable from China, Russia and Iran. Evidence: OONI web_connectivity,
2026-10-08 to 2026-11-07, share of OK measurements (volunteer samples: a rough guide, silent on how a long idle
connection is treated; I could not probe from those countries myself).
- www.bing.com: RU 92% (n=1699), IR 92% (166), CN 100% (46). www.microsoft.com: RU 96%, IR 86%, CN 96%.
  www.apple.com: RU 97%, IR 95%, CN 89%. github.com: RU 97%, IR 93%, CN 56% (118; 41% anomalies).
- Primary `www.bing.com`: reachable in all three, and blocking it would hurt domestic users (one of the few Western
  search engines usable in mainland China). Akamai (AS20940) serves it from many addresses, so an IP-to-SNI table
  for it is large; from this machine it resolved to Akamai Frankfurt addresses and negotiated TLS 1.3 and h2
  (openssl, 2026-11-08). Alternate `www.microsoft.com` (same family; Outlook and Meet were on Iran's January 2026
  allowlist, notes/TRANSPORTS-CENSORSHIP.md: Microsoft services, not Bing itself). Not `github.com` as primary:
  weak from China in the data, though on Iran's shutdown allowlist. Avoid Cloudflare-fronted sites (throttled in
  Russia [4]), Wikipedia and Google (blocked in China).
- Nearest hosting: the relay is in Frankfurt and Bing resolves there to Akamai Frankfurt edges (same city). No site
  is in the relay's own AS, so the IP-versus-SNI mismatch stays; only a relay inside the site's network (Azure for
  Bing and Microsoft) removes it, an operator choice (docs; M57 for whitelist cases).
- Config: `borrow-bind = 0.0.0.0:443`, `borrow-site = www.bing.com:443`, `borrow-address = <the relay's public
  IPv4>` (S1). The relay resolves the site per connection, so the address it plays can change. Verify the site on
  the relay host with `openssl s_client -tls1_3` first; switching is a config change and a restart, and apps
  replace the old SNI when the relay re-announces it (S0).

### 10. Review round 2026-11-08: findings checked against the code

All findings hold; none was wrong. H1 holds against my own rule (S4 "permanent errors never retry on other
layers"): in today's code a garbled handshake is an ordinary route failure and layers are tried independently, so
only my rule would have darkened the relay (S4, section 6, test (f); added: a trusted national CA leaks the secret
path). M1: slot at accept by TCP peer (outer.rs:683), 16 per peer (config.rs:27), `forwarded_peer` falls back to
the raw string (limits.rs:~101-112): S3. M2: `UdpSocket::bind(&config.bind)` (main.rs:113-114): S2. M3: every
listed map is static and the register functions overwrite by `host:port`: S0, moved to Phase 1. M4: my S5 kept LKG
per network; now global. M5: the id is sha(kind|vpn|subnets) (network_history.dart:256-260); that cellular subnets
change on every attach is plausible but unmeasured: S4. M6: P0 bars. M7: SNI router to M57. M8: `borrowed_info`
tells `public_host` (outer.rs:751): `borrow-address`. L1: the downstream task writes each record separately with
TCP_NODELAY, and a bad request closed behind a front gives a 502. L2: Mullvad's certificate lacks its IP (checked
with openssl); Quad9 and AdGuard default addresses filter. L3: relay_link.dart:32 (cap), :39 (host required). L4:
outer.rs:679. Claims that rest on something I could not run (cellular behaviour, reachability from the three
countries) say so.

Sources (search-result summaries, not read in full; dates and rates as those pages state them; OONI data via
api.ooni.io aggregation):
[1] Heitmann et al., Russia's QUIC SNI censorship, FOCI 2026: https://ntc.party/t/on-russias-early-introduction-of-quic-sni-censorship-foci-2026/25670
[2] Niere et al., TSPU blocks ECH by `cloudflare-ech.com`, FOCI 2025: https://corpus.lantern.io/findings/2025-niere-encrypted__russia-tspu-ech-direct-block/
[3] Lantern corpus, REALITY (Iran 2026-06/07): https://corpus.lantern.io/defenses/reality/
[4] Zona Media, the 16 KB curtain: https://en.zona.media/article/2025/06/19/cloudflare
[5] Xue et al., encapsulated TLS handshakes, USENIX Security 2024: https://www.usenix.org/conference/usenixsecurity24/presentation/xue
[6] GFW Technical Review 11: https://kaiyanfan.github.io/blog/2026/gfw11
[7] ShadowTLS analysis, FOCI 2023: https://petsymposium.org/foci/2023/foci-2023-0002.php
[8] Russian whitelist scan: https://dev.to/gerus_team/russia-built-a-national-firewall-and-we-mapped-every-hole-in-it-93j
Crates: https://docs.rs/crate/wreq/latest, https://docs.rs/crate/rustls/0.23.41/source/src/client/ech.rs

## Handoff

**Status (2026-11-08):** P0 and Phase 1 (S0, S1, S2, S3) are implemented on `agent/m38-stealth`, on top of
`integration/g7-g8` at ca744f4 (merged; head 40edba1 plus this file). Phase 2 (S4-S6) and Phase 3 (S7) are not started. The lab was
unavailable: nothing touched a device or the lab relay (the borrowed site there is the maintainer's to set).

**Commits** (after the design notes): f042397 relay (S2, S3, borrowed fixes); 279e4c0 relay-client state and
links (S0, S1); 953b38d P0 capture and benchmark, installer, RELAY.md; 563619e, dbf437b (default relay lists
carry borrowed), 6914352 (front test compares literal bytes), ba02b2b (a closed session no longer raises an
uncaught error for a request nobody awaits), 40edba1 (installer shellcheck).

**What it does**
- Relay (all defaults unchanged): `plain = public|loopback|off`, `udp-bind`, `udp-cleartext on|off`; `ws-bind`
  (a plain WebSocket on the secret path for a relay behind nginx or Caddy; each client is counted apart after
  the upgrade names it by `X-Forwarded-For`, believed only from a loopback peer and only as an IP; anything
  invalid on the secret path gets an empty 404); `borrow-address` (an IP literal told to clients); health offers
  sealed UDP only where UDP is served; the borrowed layer forwards what the site sends in one write per read,
  and warns the operator (at start, and at most every 5 minutes) when the site is unreachable or in another
  network.
- App: `RelayRegistry` (owned by the controller, emptied on a vault reset and on dispose) holds what the relay
  client learned; hidden routes are kept by `identity|host:port`, so a link pinned to another key cannot rename
  or redirect a real relay's route; a rotated path or changed borrowed site is followed. Relay links carry
  `&borrowed=borrowed://IP[:port]/site` and `&plain=none` (no plain route is added), up to 1024 characters.
  Default relay lists can carry borrowed entries.
- Installer: `--borrow SITE`, `--borrow-address IP`, `--plain loopback` (closed only after 443 is seen to answer
  on the server); the link it prints carries `borrowed` and `plain=none`. RELAY.md: choosing the site and
  address, closing the plain port, behind your web server (nginx snippet).

**Tests and qualification results**
- Dart: relay_link (7), relay_registry (8), stealth_hidden_routes (4), relay_defaults_borrowed, three
  controller tests (borrowed link and no plain route, vault reset forgets, dispose releases), the ClientHello
  parser and capture test, the layer benchmark. Full `flutter test` under the shared lock, run 1
  (`m38-full-suite-run1.log`, 2381 passed, 24 skipped, 4 failed): the known local-only Iroh test; a regression of
  mine that the suite caught (emptying the registry at dispose closed sessions, and a request nobody awaited
  failed uncaught: fails 3 of 3 alone before the fix in session.dart `_fail`, passes after); and two timing
  tests that pass alone and one of which (a tampered blob is refused) fails the same way in other agents'
  full runs on other branches (m29, g9 logs): "a relay blobs ... tampered blob" and "a lab burst sends twenty".
  Run 2 after the fix: 2,385 passed, 24 skipped, and one known local-only native-Iroh failure. `flutter analyze`:
  28 issues (the baseline).
- Rust (CI only, rust-tests.yml green on the branch): config (5), borrowed (6 new: one-write forwarding, replayed
  marker, IP-literal address, same-network, site note), outer prober corpus (3: bad upgrades and odd clients,
  TLS 1.2, stalled hello and a relay line), main (2: cleartext UDP off, health offers UDP only where served),
  ws_front (5).
- Sabotage checks, Dart (local, each fails its test, then restored): hiddenKey ignores identity (3 tests fail);
  vault-reset hook removed; dispose hook removed; `plain=none` ignored (controller and link); link cap back to
  512; replaced-route path compare removed; DPI-pin changed; GREASE kept in fingerprints; manifest parser keeps
  no borrowed path.
- Sabotage checks, Rust (CI, branches `sabotage/m38-*`, deleted afterwards): `plain` (loopback binds public, UDP
  always announced, cleartext check off): 4 tests failed; `borrowed` (marker tag unbound from the site's random,
  per-record forwarding, address ignored): 4 failed, incl. the replay test; `front` (slot by TCP peer, no
  loopback check): 3 failed. The 404 sabotage passed at first: the test compared the constant, not the bytes;
  fixed in 6914352 and re-run: it then fails `anything_else_on_the_secret_path_is_an_empty_404`. Rust CI for
  that last Rust-changing commit passed (run 42490226857). Debug qualification run 42491114197 failed Linux
  Qualify native group transports: the loopback borrowed-handshake fixture terminated during handshake at
  `test/relay_v2_live_test.dart:195`. Android, Windows and installer jobs passed.

**Pitfalls 1-20 checked**
1-5 and 11, 16, 17: nothing here sits on the inbound path, a send queue or a timer (no planner yet); a relay
cap or limiter refusal is not touched; the stagger and failure-ordering work is Phase 2. 6, 12: the static
relay maps are gone (S0): owned, cleared on reset and dispose, every map capped (64). 7 no hold. 8, 15 not
touched. 9 link addresses are pinned to the link key before they are added; registrations are keyed by identity;
an adoption never overwrites another identity's route. 10 no counters added. 13 vault growth: none (the pin and
route lists only). 14 hop-local; relay features announced in signed health (UDP only where served); old apps
keep working with every default relay setting. 18 additive JSON/config only, `plain` and `udp-cleartext` default
to today's behaviour. 19 no parsing in hot paths (the ClientHello parser is test-only). 20 no clocks in the new
tests (the Rust fixtures' certificate is valid to 2126). None unsatisfied.

**P0 numbers** (this Linux desktop, 16 cores; `test/stealth_layer_benchmark_test.dart`, 8 MiB round trip through an
echo, three runs; borrowed's echo stub runs in the same isolate, so the figure includes its Dart crypto):
- plain: ready 0.7 ms, 237-253 MB/s, worst loop stall 10-11 ms (the test's own).
- wss (TLS + WebSocket): ready 5.3-5.9 ms, 15.7-16.6 MB/s, worst loop stall 3-4 ms.
- borrowed: ready 11.8-12.8 ms, 2.0-2.2 MB/s, worst loop stall 0.9-2.0 s.
- Noise cipher alone (encrypt + decrypt, one isolate): 9.3-9.9 MB/s.
- Reading: wss costs about 4.6 ms more than plain to be ready and carries 16 MB/s (<= 2 RTT extra on a real
  link, no stall: desktop evidence meets the latency and throughput portion of the "wss everywhere" gate; phone
  frame and throughput evidence is still required). Borrowed misses both bars here (10 MB/s on a desktop, no
  stall over 16 ms) by a wide margin: its own pass of
  pure-Dart ChaCha20-Poly1305 on top of Noise's, and a stall of seconds that looks like record splitting by
  repeated `sublist` copies and unbounded chunk chaining (`take` and `remoteChain` in borrowed_tls.dart) or
  the stub's own copies (not separated). So Phase 2 (S4) must first move borrowed's sealing to a worker isolate
  and fix the splitting, and keep borrowed last for blob actions, as the note says.
- Dart's ClientHello (Linux, Dart 3.12.1, Flutter 3.44.1; pinned in `test/fixtures/stealth/dart_client_hello.json`):
  17 ciphers, 12 extensions, no GREASE; JA3 `c38fd2ef2e433bf382d6510bf8c311a6` (the wss and borrowed hellos share it);
  JA4 `t13d1712h1_5b57614c22b0_ef7df7f74e48` (wss; `h2` in place of `h1` for the borrowed tap); DoH through
  `HttpClient` to an address: JA3 `203503b7023848ab87b9836c336b8e81`, and it puts the address in the SNI (RFC 6066
  forbids it): a tell of its own. I did not look the hashes up in a public list (no network source here).

**Release-note lines (plain text)**
- Relay operators can now close a relay's old port 7667 to the world once it answers on 443 (`plain = loopback`),
  run it behind nginx or Caddy, and give out one link that lets Conest reach it through a disguised 443 alone.
- Relay links can carry a hidden address that looks like a visit to a large website; Conest forgets what it
  learned about relays when you reset the app, and keeps it apart per relay key.

**Lab checks needed (lab check needed)**
L1 per layer to the lab relay (plain 7667, wss 443, borrowed 443 once the maintainer sets `www.bing.com`), with
DoH and split on and off; L2 Dart's ClientHello from the phone and Windows (the capture test pins Linux only:
add pins for android and windows, `markTestSkipped` says so); L3 the prober corpus from outside against the lab
relay plus a JARM or `ssl-enum-ciphers` run, versus the real site and versus nginx; L4 the P0 benchmark on the
phone (frames under 16 ms, borrowed at least 2 MB/s) and an hour of idle wakeups; L5 an old app on a
`plain = loopback` relay (cannot connect) and a new app on an old relay (unchanged); L7 the chosen site with
`openssl s_client -tls1_3` from the phone's network and from the relay host. Also: the installer's `--borrow`
and `--plain loopback` have only been syntax-checked (`sh -n`) and read; run them once on a real host.

**Not done**
- Phase 2 (S4 planner, S5 resolver, S6 shape) and Phase 3 (S7b SOCKS5/CONNECT, S7c beacon sunset).
- The add-relay confirmation that shows a link's SNI (S0): no dialog was added; the SNI is in the route and
  the maintainer's UI lane can show it. The registry already stops a link from renaming a real relay's route.
- Android and Windows ClientHello pins; the phone half of P0; the borrowed channel's fix (see P0 numbers).
- A controller-level test of the adoption of a changed site/path (the helper `replacedHiddenRoute` and the
  registry are tested; the glue is not driven end to end).
- The nginx snippet was tried against a local nginx over plain HTTP (not TLS): status and page for the secret
  path without an upgrade, with a relay that refuses, and with the relay down all gave the site's own 404.
- A fixed point in the design note: a route key does not name the path or site, so a changed name was never
  followed before; now it is (replace in place).

**Handoff: reproduction, acceptance, and performance**
- Reproduction is confined to the Linux GitHub debug qualification job and its loopback borrowed-handshake
  fixture at `test/relay_v2_live_test.dart:195`; run 42491114197 reports `Connection terminated during handshake`.
  This confirms a CI failure at the fixture, not failure of the lab relay or of the borrowed route on a device.
- Acceptance for closing Phase 1: retain a session-data assertion in that fixture and obtain a green debug
  qualification run; Android, Windows and installer already passed in 42491114197. The Rust test baseline is
  42490226857, green at last Rust-changing commit 6914352. The local suite result above remains distinct from
  this platform qualification.
- P0 performance is a separate Phase 2 decision: desktop borrowed throughput and event-loop stalls miss the
  stated bar, and the current echo benchmark includes the stub in the same isolate. Separate client cost from
  fixture cost before optimizing, then repeat desktop measurements; phone throughput, frame timings and idle
  wakeups remain required before automatic selection. Keep borrowed last for blob actions until the gate passes.

## Progress log

- 2026-11-07: Read PLAN_M38.md, PLAN_AGENTS.md and the plan's M38, Group 2 and Group B sections. Inventoried
  relay (outer.rs, borrowed.rs, session.rs, udp_sealed.rs, config.rs, install_relay.sh) and app (relay_client,
  relay_v2/*, circumvention/*, network_history, messenger_controller hooks, tests). Searched current censorship
  reports (Russia TSPU, GFW, Iran) for the threat model. Wrote the design note.
- Decisions: the stealth core (TLS decoy, borrowed handshake, sealed UDP and beacon, DoH, split greeting) already
  exists, so M38 is scoped to reach, fidelity, hiding 7667, automatic scoped choice, and measurement; QUIC, SSH,
  ECH and fake-packet splitting go to M57; the fingerprint item is gated on a measurement and a build spike.
- No code, no CI runs this round.
- 2026-11-08: Revision 2 after the maintainer's answers and the Opus review. Checked each finding against the code
  (all hold; H1 holds against my own rule, not against today's code). Added S0 (state ownership, Phase 1),
  hysteresis and a mobile network key, ws-bind slots and error mapping, udp-bind and udp-cleartext, `borrow-address`,
  link `plain=none`, a global last-known-good list, the DoH endpoint list (certificate checks), and the P0 bars.
  Moved S7a and S7d to M57. Wrote the borrowed-site proposal (bing.com first) from OONI data, openssl checks and the
  relay's location (Frankfurt, AS213520); the user confirms before it is set.
- 2026-11-08 (implementation, after the design review): merged integration/g7-g8 (ca744f4). Built P0 and
  Phase 1 (S0-S3), tests first where a fake could be strict, a sabotage check for each new behaviour (Handoff).
  Decisions and finds: (1) `PeerEndpoint.routeKey` does not include the path or site, so a relay that rotated its
  secret path or changed its borrowed site was never followed (the adoption saw "known" and returned): S0 now
  replaces the route in place. (2) The relay-client maps moved into a `RelayRegistry` in a `part` file of
  relay_client.dart; the static API stays as views of the registry in use; `_v2Known` keeps `host:port` keys (its
  entries name the identity that signed them and are used only for it); a route typed without a pin serves a
  pinned caller at its address, a pinned entry for another identity never does. (3) ws-bind needed no change to the
  `OuterLayer` trait: it has its own accept loop (`ws_front.rs`), which takes the per-address slot after the
  upgrade names the client. (4) Dart's HttpClient puts an IP literal in the SNI (measured). (5) Borrowed misses
  the P0 bars on a desktop by a wide margin (numbers in the Handoff): Phase 2 begins with worker-isolate sealing
  and the record-splitting fix. (6) A sabotage check found a test that compared a constant, not bytes: fixed.
  (7) The manifest parser threw away a borrowed entry's site: fixed. (8) nginx snippet tried against a local nginx:
  `error_page 400 404 500 502 504 =404 /404.html;` gives the site's own page; a `@site404` location with
  `return 404` did not. (9) The full suite found the dispose regression above.
- CI: rust-tests.yml green on f042397/279e4c0 (runs 42487629289 cancelled by a push, 42488685698 green);
  sabotage runs 42489587111 (plain), 42489584631 (borrowed), 42489581913 (front), 42490229270 (front 404): each
  failed its target tests; the branches are deleted. debug.yml: 42491114197.

## Maintainer's answers and user decisions (2026-11-08)

1. **S7b (SOCKS5/CONNECT bring-your-own-tunnel):** yes, in Phase 3. It is cheap and covers users who already have a proxy or VPN.
2. **Plain port 7667 on new relay installs** (user): it stays open by default until the next stable release ships. After that, the installer default switches to hidden (`loopback`) once 443/borrowed passes its self-test. Operators can close the port earlier.
3. **wss everywhere:** yes, if P0 measures at most 2 RTT extra per pooled session and no jank. Otherwise wss is used only when blocked.
4. **Native BoringSSL fingerprint client:** goes to M57. M38 keeps only the P0 capture of Dart's ClientHello, so the gap is known.
5. **Secret-path enumeration from shared links:** accepted for now. Path rotation and distribution are covered by M52.
6. **Borrowed site** (user):
   - Pick a large, ordinary HTTPS site that is reachable from China, Russia and Iran, such as bing.com or github.com.
   - It should preferably be hosted near the relay's network.
   - The agent proposes the site for the lab relay with a short reachability argument, and the maintainer confirms it before it is set. Keep it a relay config option, not a code constant.
7. **LAN beacon becomes sealed-only:** one stable release after the sealed beacon first ships in a stable.
8. **DoH endpoints:** add Quad9, Mullvad and AdGuard next to Cloudflare and Google, plus the user-set URL (S5).

The lab is unavailable for now. Lab checks L1–L6 wait.

## Design review (Opus, 2026-11-08): revise first

The inventory checks out. There is no open-proxy path in the existing code, and replay of the borrowed marker fails as designed. Fold all of the following into the Design note.

### HIGH

**H1. S4(d) "permanent errors never retry on other layers" makes the relay go dark on networks that intercept TLS.**
- **What goes wrong:** a national CA, corporate inspection or a captive portal fails the wss pin, while plain or borrowed would still work. A censor can also inject garbage on 7667 to produce "bad identity" and kill every layer.
- **Change:**
  - A pin or identity mismatch is permanent for that endpoint and layer only.
  - Record it as tampering seen on this network, and keep trying the other layers.
  - Stop all layers only when signed health inside a completed session shows a different key.
- **Test:** a fake MITM on wss, while plain still works.

### MEDIUM

- **M1. S3 ws-bind.**
  - `serve_outer` takes `connection_slot` by TCP peer at accept (outer.rs ~681–684). Behind nginx every peer is 127.0.0.1, so all clients share 16 slots. For ws-bind, take the slot after parsing the upgrade head.
  - `forwarded_peer` (limits.rs ~101–112) falls back to the raw string. Accept the last XFF entry only if it is an IP; otherwise use one shared "front" key or refuse.
  - The nginx snippet sets `proxy_set_header X-Forwarded-For $remote_addr`, and the inner `trust_forwarded_for` stays false.
- **M2. S2 `plain=loopback` would drop sealed UDP**, because it shares the 7667 socket (main.rs ~113–114). Add a separate `udp-bind`, or a sealed-only public mode with cleartext UDP off. State which UDP features a hidden relay keeps.
- **M3. Static relay maps** in relay_client.dart (~135–144, 375, 1209–1235, 1835):
  - Besides the listed ones, `_v2Known`, `_mailboxSecrets`, `_authKeys`, `_tokens`, `_udpCookies` and `v2Pool` are static too.
  - `_borrowedSites` and `_wssPaths` are keyed by host:port. A shared link pinned to an attacker's key can overwrite a real relay's SNI.
  - Key every map by `identity|host:port`.
  - Move all the statics into a controller-owned instance that is cleared on vault reset.
  - Do this in Phase 1, before links can carry borrowed.
- **M4. S5 last-known-good (LKG) addresses are kept per network,** so the list is empty on a first visit to a censored network. Keep LKG global, with caps, and use it only for TLS-verified or pinned connections.
- **M5. S4 per-network memory:** the network id is sha(kind|vpn|subnets) (network_history.dart ~256–260).
  - Cellular subnets change on every attach, and Wi-Fis that share 192.168.1.0/24 share memory.
  - Backoff beats recency, and a success clears backoff.
  - Use hysteresis: N failures in the window to judge "blocking", M successes to clear it.
  - Define the cellular key, or a prior carried over from the last blocked network.
- **M6. Borrowed mode encrypts in pure Dart on the main isolate** (borrowed_tls.dart ~25, plus the Noise cipher). Set the bar now:
  - no frame over 16 ms during a 10 MB blob on the lab phone;
  - a stated MB/s floor.
  
  If borrowed mode misses the bar, sealing moves to an isolate before S4 ships.
- **M7. S7d moves to M57.** It is a security-sensitive parser on 443, of mostly regional value, and it ties the borrowed IP to the relay's domain through DNS and CT logs.
- **M8. S1:** `borrowed://hostname` costs a DNS lookup of the relay's name before the disguised handshake. The installer prints IP literals (v4 and v6) for borrowed, and the docs say why.

### LOW

- **L1. Prober corpus:**
  - connection lifetime and idle limits versus the real site (borrowed.rs ~68–71: IDLE_LIMIT 120 s, FORWARD_LIMIT 600 s);
  - the relay's re-framing versus the site's own TCP segmentation;
  - a non-upgrade or bad-key request on the secret path behind the S3 front must look like a wrong path (no 502).
- **L2. DoH:**
  - check that Mullvad's and AdGuard's certificates cover their IPs;
  - stagger the endpoints in order, rather than all of them with A+AAAA at once.
- **L3. Links:**
  - `RelayLink` requires a plain host (relay_link.dart ~39), so define how a `plain=loopback` relay's link marks plain as absent;
  - check the 512-character cap with a long SNI.
- **L4. Scoped activation:** a relay-cap close looks like a reset (outer.rs ~679). Require two confirmations before marking that DoH or splitting helped, or let the mark expire.

The lane allows one design review round. After the revision, implement P0 and Phase 1 without another design review.

## User decision (2026-11-08): borrowed site

The lab relay borrows `www.bing.com:443`, with `www.microsoft.com:443` as the alternate.

Setting it on the relay waits for the lab to be available. Before it is set, check from the relay host that `openssl s_client -tls1_3` to `www.bing.com:443` works. The relay config is:
- `borrow-bind = 0.0.0.0:443`
- `borrow-site = www.bing.com:443`
- `borrow-address = <the relay's public IPv4>`

The main session does this, not the agent.

### 2026-11-30 qualification follow-up

- Linux debug run 42491114197 failed only the borrowed live fixture (five live tests passed). The unchanged fixture has no SecureServerSocket accept-stream error handler. Phase 1 added site_note's TCP-only reachability check, which connects then drops before TLS. Dart's secure_server_socket.dart routes this failed handshake through the accept stream; handling errors on an accepted socket is too late.
- Added a narrowly matched accept handler for HandshakeException with message `Connection terminated during handshake`; every other error is rethrown with its stack. The authenticated identity, store and fetched-envelope assertions in relay_v2_live_test remain intact. No transport code changed.
- No matching relay executable was found locally and no native build was run. The real loopback regression sends the same TCP-only probe, waits for its failed TLS handshake, then completes trusted TLS and verifies data both ways. Two focused tests pass. Sabotaging the match reproduces the CI HandshakeException at SecureServerSocket.listen (one failed test); restoring it passes. The other test proves certificate, socket and fixture errors still propagate.
- Remote debug qualification of this revision remains required before Phase 1 closes; lab check needed. Prior full-suite and Rust results remain as recorded above. Phase 2 automatic selection remains gated. Controller-level changed-route adoption coverage remains outstanding for the implementation review.
- Pitfalls 1–20 checked for this fixture-only correction: no app state, queues, wire behavior, persisted data or delivery semantics changed; fixture waits are bounded and test TLS uses the long-lived existing CA. No independent reviewer was started because this assignment explicitly allows one implementer and no child agents; maintainer review remains required.

- Qualification fix committed as e7a386a. Final focused run: two loopback tests passed; native live suite compiled and reported its existing missing-binary skip. Targeted Dart analysis of all three changed test files: no issues. No push or workflow dispatch by the implementer.

### 2026-11-30 Phase 1 test follow-up

- Added controller coverage through installer links and public checkRelayAvailability, using the existing relay fake with fixed origin identities and its health allow-list. It verifies initial adoption, changed WSS path and borrowed SNI, unchanged pins/order, idempotence, refusal to let another pinned relay rename the same endpoints, and refusal of a cached announcement for a different identity. No production behavior changed. Sabotage: restoring the old `if (known) return` behavior fails on the expected new path versus retained old path; restored code passes.
- Moved the benchmark TCP/WSS servers and borrowed TLS site/echo stub into a separate isolate. The client's socket/channel and timer remain in the measured isolate. Peer TLS, marker verification, decrypt/encrypt and existing reversed-record echo still run; throughput remains end-to-end and includes peer work/network scheduling, whereas client loop stalls exclude peer Dart execution. Added byte validation for every returned benchmark byte and cleanup on failure. Small transfer checks for all three isolated peers (including warmup-close) pass.
- Focused combined correctness run: four passed (controller plus three isolated peer tests). Targeted analysis before final formatting reports only the pre-existing unnecessary feature_models import in messenger_controller_test.dart; no new issue in changed files. No instrumented benchmark run or new performance claim: M33 owns/queues the shared lock, and the coordinator must schedule measurements after suites and device gates.
- The formatter treated messenger_controller_test.dart as a new file and attempted broad formatting; those unrelated changes were removed by restoring HEAD content and inserting only the formatted new fake/test/import. Production controller is unchanged after sabotage restoration. No builds, pushes or CI dispatches. Automatic selection remains behind Phase 2 gates; lab check needed.

### 2026-12-01 qualification and isolated-peer P0 results

- Debug run [46472012982](https://github.com/glitch-228/conest/actions/runs/46472012982), head `61d282017599dce7309d2af5cacdf4066a9223b7`, failed only the Linux debug battle-test bundle at `Qualify native group transports`. The failure is `Iroh group history crosses partitions through a group-only carrier`: `TimeoutException after 0:00:30.000000: Future not completed`; that filtered group test set reported 7 passed and 1 failed. Android, Windows, installer, other carrier jobs and the remaining debug jobs passed.
- The borrowed live session test was not reached in this run. The same shell step runs the filtered `messenger_controller_test.dart` group first and then `relay_v2_live_test.dart`; `set -e` stopped at the Iroh group timeout before the relay test command. The new accept-stream fixture fix therefore still needs CI qualification; the focused loopback regression tests passing does not establish a real session pass.
- The prior benchmark service exited zero but produced only `m38-isolated-benchmark-.log`: systemd expanded the unset `sample` variable in its command, so that invocation yielded no usable three-sample record. Re-ran the benchmark correctly on Dec 1 under the shared Flutter test lock, three sequential times, with the TCP/WSS servers and borrowed peer isolated from the measured client loop. Logs: `/home/glitch/conest-lab/m38-isolated-peer-sample1-20261201.log`, `...sample2...`, `...sample3...`; each run reports all five benchmark tests passing.

| Layer | Ready (ms), samples 1/2/3 | Throughput (MB/s), samples 1/2/3 | Worst measured client-loop stall (ms), samples 1/2/3 |
|---|---:|---:|---:|
| Plain | 0.5 / 0.5 / 0.5 | 122.7 / 113.5 / 101.1 | 6 / 6 / 8 |
| WSS | 6.1 / 5.4 / 6.3 | 17.6 / 20.6 / 19.7 | 9 / 4 / 6 |
| Borrowed | 14.8 / 13.7 / 11.9 | 2.5 / 3.7 / 3.8 | 847 / 769 / 725 |
| Noise cipher | 0 / 0 / 0 | 9.4 / 9.6 / 10.0 | 0 / 0 / 0 |

- P0 decision: borrowed remains last for all routes and blob actions, and automatic selection stays gated. Isolating the peer improves the first borrowed reading but its median 3.7 MB/s remains below the 10 MB/s desktop bar, while 725–847 ms client-loop stalls still greatly exceed 16 ms. Since peer Dart work is outside the measured isolate, same-isolate echo work was not the sole cause; this does not isolate a particular client operation. Investigate borrowed sealing/record splitting before S4, then repeat; phone throughput, frames and idle wakeups are still required. WSS local results are 17.6–20.6 MB/s with 4–9 ms stalls, but do not establish the pooled-session RTT gate or phone performance.
- Run `46472012982` also included successful `Test forward-secrecy sessions against the native library`; that is distinct from the borrowed live-session fixture. No device or relay lab operation was performed.


### 2026-12-01 independent Phase 1 review — opening

Reviewing `ca744f4...6ae300e` with differential-review practices: defensive static correctness, authorization/pin isolation, compatibility, bounded state and cleanup, and test coverage. No builds, suites, CI actions, network probes or production edits. CI 46597149796 is reported green after an installer-only retry; existing benchmark and lab gates remain unchanged.


### 2026-12-01 independent Phase 1 implementation review — report

**Range and method:** `ca744f4...6ae300e` (31 changed files; +4075/-114). Differential static review against the accepted Phase 1 design, including history, production diffs, direct callers and targeted test inspection. Focused on controller/link pinning, relay registry ownership and async cleanup, front-listener limits and forwarded-address authorization, plain/UDP defaults, borrowed downstream changes, installer fallback, and fixture/benchmark-worker cleanup. Test-only ClientHello parsing does not add a production ingress parser. No tests, builds, CI dispatches, network requests, exploit reproduction, scanning or feature work were performed. CI 46597149796 is taken as coordinator-provided green evidence after its installer-only retry, not independently rerun.

**Verdict: REQUEST CHANGES for one confirmed HIGH/P1 pin-isolation blocker; two MEDIUM/P2 follow-ups.** Existing benchmark/device/lab gates remain exactly as recorded; this review does not qualify automatic selection or expand Phase 1 into Phase 2.

1. **HIGH / P1 — A new borrowed link can silently replace a different relay's existing endpoint pin.** `lib/src/messenger_controller.dart:12233-12244` checks only `pinnedRelayIdentityKeys[link.relayId]`. The new borrowed branch then unconditionally assigns `pinnedRelayIdentityKeys[route.routeKey] = link.identityKeyBase64` at `:12254-12266`. Concrete source-level scenario: endpoint `borrowed://203.0.113.7:443/site.test` is already configured and pinned to K1; importing a second link with a fresh relay id, K2, and the same endpoint passes the id-only guard and overwrites that existing endpoint's pin with K2. `addRelay` deduplicates configured endpoints (`:12197-12208`), so the operation mutates the trust anchor of the existing route instead of adding an isolated relay. `_pinnedIdentityKeyForRoute` subsequently prefers that direct route pin (`:33474-33479`). This breaks S0's explicit promise that a link pinned to another key cannot redirect/re-pin a real relay's route and removes the existing mismatch warning for that endpoint. Noise/signature verification against K2 does not restore the original K1 trust decision. The old WSS import branch has the same pre-existing pattern; the finding is the newly added borrowed-bootstrap variant, not a claim that WSS was first broken here. `test/messenger_controller_test.dart:14902` covers initial borrowed pinning; `:15010` covers collision through signed-health adoption, which correctly refuses it, but neither imports a conflicting link. **Required fix:** reject a conflicting existing route pin before any snapshot mutation or network activity; test a fresh relay id against an existing differently pinned borrowed endpoint and ensure both the old pin and route survive unchanged. Apply the same guard to the existing WSS variant while touching this boundary.

2. **MEDIUM / P2 — Reset/dispose can be undone by late async writes into the cleared or replacement registry.** The new ownership shim resolves every static map through the current mutable `RelayClient.registry` (`lib/src/relay_client.dart:135-165`); `releaseRegistry` replaces that pointer and clears the old maps (`:144-146`), while vault reset clears the existing instance (`messenger_controller.dart:12637-12638`). An in-flight `mailboxAuthKey` has already captured an old mailbox secret at `relay_client.dart:218`, awaits HMAC and key derivation at `:223-227`, and then writes the old account's derived private auth key through the current `_authKeys` getter at `:228-229`. A reset during those awaits repopulates the cleared map; a dispose/new owner during them writes the old key into the replacement registry. Similarly `_recordSessionInfo` awaits verification then writes through `_v2Known` (`:1515-1547`). These functions predate Phase 1, but the new clear/owner boundary does not fence their completions. No cross-account signature forgery is claimed: the confirmed impact is failure to clear old account runtime key/relay state and lack of actual owner isolation across async work. Existing registry tests check immediate map clearing and releasing an inactive registry, not pending key derivation or health learning. Capture an owning registry plus a reset generation/cancellation check for asynchronous work, and refuse commits after that owner/generation ends; test a delayed completion across reset and owner replacement.

3. **MEDIUM / P2 — Failed 443 self-test leaves the promised public plain fallback closed by the installer firewall rules.** For requested `--plain loopback`, firewall setup skips opening `$PORT/tcp` and `$PORT/udp` before the self-test (`tool/install_relay.sh:520-535`). If 443 fails or cannot be checked, the later branches deliberately leave the relay's plain listener public and tell the operator it stays public (`:649-652`). On a fresh host with active default-deny ufw/firewalld, that fallback still has no allow rule, and failed 443 plus blocked plain leaves the relay unreachable. This is introduced by the new requested-mode condition, not the existing firewall-detection behavior. Derive firewall state from the final effective plain mode, or restore the plain allow rules when the safe-close check fails. Cover the failed/unavailable self-test branch with mocked installer commands; successful installation/default-public CI does not establish this branch.

**Checks that did not become findings:** Hidden-route registry keys separate pinned identities; `_adoptHiddenRelayAddress`/`_adoptBorrowedRelayAddress` verify cached announcement identity and refuse conflicting existing route pins, as the new controller test demonstrates. Front forwarded identity is accepted only from loopback, must parse as an IP, and otherwise shares a fixed front key (`ws_front.rs:46-57`); connection permits are bounded and held through request handling (`:114-141`), head reads have deadlines, and inner forwarded-header trust is disabled (`:132`). The reused WebSocket bridge aborts its incoming worker when its writer ends (`outer.rs:437-439`). Plain/UDP defaults preserve old public behavior; optional config fields do not change old peers' wire behavior. The benchmark worker has bounded readiness/shutdown waits and closes/kills its isolate/ports; it is test infrastructure, not a new app worker. The fixture accepts only the narrowly identified aborted-handshake error, retaining session-data assertions. No unsupported open-proxy, replay, cryptographic-forgery or data-loss claim is made.

**Coverage and limits:** Inspected all changed production files at diff level, with deeper caller review of the paths above and targeted positive/negative tests. Existing coverage is strong for immediate registry clearing, identity-separated maps, health-driven route rotation, front peer parsing, defaults, and fixture data flow. Missing interaction tests correspond to the three findings. Did not exhaustively model all controller interleavings or external web-server configurations. No local execution or new performance measurement claimed. Confidence: high in the three stated source paths; P1 must be resolved before approval under the careful-lane rule.

### 2026-12-01 independent Phase 1 review — closure

Review complete. Recorded one HIGH/P1 blocker and two MEDIUM/P2 follow-ups with source/caller evidence and test gaps. Only this plan was appended; production files, CI, running suites, benchmark gates, releases and lab configuration were left untouched. Handoff returned to the coordinator for disposition and implementation.

### 2026-12-01 defensive review fix design and implementation

The coordinator authorized fixing the independent review's three concrete defensive findings. No additional transport or evasion mechanism is in scope.

- P1: normalize all link endpoints and validate both relay alias and every occupied endpoint pin before snapshot/cache changes or network calls. Include plain routes and the existing WSS path, not only borrowed. Same-owner alias/path/site changes remain allowed and replace the old hidden route in place. Regression imports a fresh alias with a conflicting key and checks unchanged pins, routes, metadata and zero health requests, then checks same-owner rotation.
- P2 lifecycle: capture registry owner and reset generation for pending derivation/health learning, background failure-cache writes, certificate learning, cookie caching, registration and session setup. A reset invalidates generations synchronously; late writes fail closed or return no key. Mailbox derivation also checks the secret was not replaced mid-derivation. Session pool clear fences late connect/failure completions so old backoff cannot return. Tests start pending derivation or a gated signed health response, clear/replace the owner, and prove no old key or relay state reaches either registry; fresh owner work remains functional.
- P2 installer: choose firewall rules from the effective listener mode after the 443 check. Failed/unavailable checks leave the public listener and its consented TCP/UDP rules available; success leaves plain loopback with only the 443 rule. No-init installs still apply public fallback rules. Mocked production block tests cover ufw/firewalld, successful/failed/unavailable checks, default public mode and declined firewall consent (three tests pass, shell syntax passes).
- New exact relay verification step added to debug CI because existing controller filters would omit these regressions. Local Flutter execution deferred to CI while M33/G9 own the host; no full suite or local builds. Known pitfalls 6/9/12 are directly covered by the new tests; other 1–20 invariants retain existing wire/queue/storage behavior. Independent review report above preserved verbatim.

- Pre-CI checks: targeted Dart analysis of relay client/registry/pool and their tests reports no issues. Mocked installer tests pass; sabotage deriving firewall mode from requested loopback fails four failed/unavailable ufw/firewalld branches, then restored. Formatting was limited to HEAD changes; any formatter non-whitespace alterations were restored (including the controller), preserving manual source. Flutter tests will execute in the new explicit debug CI step, not concurrently with G9. No Rust source/dependency change, so the existing green Rust baseline remains applicable.

- Branch publication was stopped by automatic approval review before any push: it requested explicit trusted-user authorization for the remote destination. Read-only verification confirms origin is `https://github.com/glitch-228/conest.git`, existing tracked feature tip is exactly `6ae300ef336cf40f23c65d3bee56f7660df386c8`, and the outgoing paths contain only the intended defensive source/test/workflow/handoff changes. Coordinator is handling authorization; no retry or indirect push. Follow-up owner-switch test additionally ensures switching away and back cannot revive an earlier derivation. Controller analysis retains only its five pre-existing null-aware-element infos and the test's existing unnecessary-import info.
