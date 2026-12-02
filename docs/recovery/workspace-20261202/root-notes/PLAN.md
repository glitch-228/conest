# Conest implementation roadmap

Compacted 2026-10-02. Full history up to this point (milestone detail,
evidence, release records): `notes/PLAN-archive-2026-10-02.md`. Design docs:
`notes/FORWARD-SECRECY.md`, `notes/REDESIGN.md`. PLAN.md is local/ignored and
not pushed.

- **Stable:** `v0.4.0` at `aa2b28a` (head of `main`, 2026-10-20).
- **Nightly:** `v0.4.1-nightly.20261021.1` at `3b28849` (clean links,
  link previews LP1–LP3, email server checks, call statistics, relay rate
  limit and LAN-off fixes). Launch check passed on the second phone.
- **Field test campaign:** T1 (2026-10-21) lost runs to an adb drop and
  a reboot; T2 series (build 21fcfa6, from 2026-10-22 11:24 UTC) reruns
  them: calls, background app, bursts, contacts, own devices, two phones,
  energy hour. T3 queued after it on the newest build (calls again, the
  background app by HOME intent, own devices with groups and history).
  Phones: wireless adb, serials in `<private-lab>/phone{1,2}-serial`.
- **M29e (2026-10-22):** P1 content routing table (a132fe6); P2 first
  steps: contacts' messages reach every own device (rx/seen), groups through
  the member device (faa8c2e, user design: own devices relay for each other,
  later the best-placed one wins), founder links at once (2b48798); P3
  history after linking (0622daf). Left: groups as real members and the
  gateway election (M29d), files/voice through own devices (P4), sync
  preferences and budgets, per-contact routing UI.
- **Calls (T2 lab):** stutter root cause found and fixed in the jitter
  buffer (cceabc5); group calls connect nobody (diagnostics in 2a3ca40, T3
  rerun queued); Windows lacked libmpv (d0f4789).
- **Relays:** two review rounds of budgets (5309190, 16f38df: UDP cookie,
  total cap, per-address connections, read deadline).
- **Next:** M29e P2–P4 (with calls), M51 XMPP, M26, M49, M27a, M33, M38,
  M45, then M30 Telegram and M31 Discord. Full order:
  `~/.claude/plans/velvet-seeking-walrus.md`.

**North star:** connect without Conest-run servers while staying as easy as
WhatsApp/Telegram/Discord, using cheap existing networks. **Matrix is the
first new network:** first as a carrier for Conest traffic, then as a
fallback in which Conest works as a Matrix client.

## Status

Built and covered by headless tests; what remains is mostly device testing.

| Milestone | State | Left |
| --- | --- | --- |
| M1 Transport reliability | Iroh/LAN/custom relays, contact requests with approval | Device testing |
| M2 Group sync | Signed history, partition catch-up | 4-device partition testing |
| M3 Group files | Multi-provider verified transfers | Provider/route/size matrix on devices |
| M4 Telegram-style client | Courier UI, search, message actions | Device/GUI review vs Telegram |
| M5 Performance groundwork | Bounded workers, diagnostics | Measure throughput, frames, battery |
| M6 Chat folders | Local encrypted folders | GUI review |
| M7 Scheduled messages | Durable outbox, staged files | Attachment crash hand-off test; Android Doze |
| M8 Group polls | Signed votes, close checkpoints | Mixed-version history test |
| M9 Voice messages | Ogg/Opus record/send/play | Android/Windows playback |
| M10 Voice calls (nightly) | Iroh datagrams, Opus, AEC3, cues | Android/Windows calls, real networks |
| M11 Forward secrecy (nightly) | vodozemac Olm, v3 envelopes, bulk/per-call keys | Device testing; fallback-key rotation; then stable |
| M12 Matrix carrier (nightly) | Sealed to-device carrier route, contact-exchange addresses, settings sign-in; passes against real Synapse in CI; reviewed — **done, not battle-tested** | Device testing; group-only peers; dead-device detection |
| M15 Testing feedback and smooth switching (nightly v0.3.11-nightly.20261004.1) — **done, not battle-tested** | Relay node double-bind fixed; fresh LAN addresses advertised on any change; background LAN probes move chats off Iroh onto a shared LAN; up to 3 LAN hosts advertised, more virtual interfaces ignored; Iroh told about network changes; per-contact flush on reachability signals; per-message retry backoff; parallel group fan-out; calls in stable (experimental); Matrix fixes (member badge, previews, quotes, join/leave lines, SAS conflicts, refused sign-out) | Device testing; audit leftovers below; decide Matrix-without-IDs option |
| M14 App modes, routes, plain fallback (nightly v0.3.11-nightly.20261003.3) — **done, not battle-tested** | App mode Conest/Both/Matrix-only (Matrix-only needs no identity, keeps Conest dormant: every Conest entry point is gated and switching stops/starts the runtime in place; independent review done and fixed); Matrix-only home; All/Conest/Matrix chat filters; per-message route recorded both ways (LAN direct/relay/lobby, internet direct, Iroh direct/relay, Conest relay, Matrix carrier, plain Matrix) with colour marks in every layout and a legend; ask-each-time plain-Matrix send for unreachable contacts with a linked Matrix ID; DM rooms reused | Device testing |
| M13 Full Matrix client (nightly v0.3.11-nightly.20261003.2) | matrix-sdk 0.19 native client; password + browser (OAuth/MAS) sign-in with token refresh; rooms/DMs/invites in the chat list; room screen with replies, edits, reactions, deletes, history paging; media send/view/download; recovery key, cross-signing, emoji verification; carrier rides the client's single sync; client ops pass against real Synapse in CI; independent review done and fixed (2026-10-03) — **done, not battle-tested** | Device testing |

## Needs battle/GUI testing (users)

Tick and date items as testers report; add new ones at every checkpoint.

- [ ] Several devices (nightly 20261014.2+): link a phone to a desktop and
      back (same Wi-Fi, internet); a contact sees one person; messages
      reach both; what one device sends/reads/saves shows on the other;
      removing a device on one reaches the other; a device off for a day
      catches up.
- [ ] Contact requests between two devices: accept, decline, retry, cancel;
      queued messages delivered after acceptance; removal mid-request.
- [ ] Message actions: tap menu, long-press select, double-tap reply/edit
      (Android + desktop); compact layouts.
- [ ] Inline voice composer; voice messages Android → Linux/Windows.
- [ ] Calls (nightly) on Android and Windows: LAN and Iroh relay, background
      service, ring in silent mode, call screen/return bar, output switching.
- [ ] Forward secrecy: two nightly devices after updating; nightly + stable
      pair still works; call and group file between nightlies; reinstall
      recovers.
- [ ] Group history: four devices across two partitions converge.
- [ ] Files: multiple/partial providers, restarts, route changes, 15/100 MiB
      and large LAN transfers.
- [ ] Scheduled messages after Android Doze/restart.
- [ ] Nostr carrier (nightly): turn on Settings → Connectivity → Nostr
      relays on two devices; with LAN, Iroh and Conest relays off for the
      contact, messages arrive marked "Nostr"; relay status dots; edit
      relays; turn off and confirm the contact stops using it; restart keeps
      the same address. Try the default public relays from a restricted
      network (Iran/Russia/China) and an AUTH-only inbox relay.
- [ ] Email carrier (nightly): Settings → Connectivity → Email on two
      devices with the default chatmail server (nine.testrun.org); messages
      marked "Email" with Conest relays off for the contact; also an own
      Gmail/Outlook account (app password) — other mail untouched, only
      carrier mail removed; IDLE delivery within seconds; restart; Android
      in the background.
- [ ] Reticulum carrier (nightly): the user's node running rnsd with a TCP
      server interface (port 4242) and an RNode; two devices with
      Settings → Connectivity → Reticulum pointed at it (or at two nodes on
      the same LoRa channel); messages marked "Reticulum" with other routes
      off; restart; changing the node keeps the address.
- [ ] Meshtastic carrier (nightly): two devices each with a Meshtastic
      radio (USB, or Wi-Fi radio on port 4403) in the same mesh; messages
      marked "Meshtastic"; the official app shows nothing on port 300; radio
      reboot and unplug/replug recover; 15+ minutes idle still receives.
- [ ] MeshCore carrier (nightly): two companion radios (USB, and Android
      Bluetooth with PIN pairing); each radio's contact list gains the
      other under a neutral name; messages marked "MeshCore"; messages sent
      while the app was closed arrive on reconnect.
- [ ] Android radio links: USB permission prompt for RNode/Meshtastic/
      MeshCore; RNode over Bluetooth; replugging keeps working.
- [ ] Bluetooth mesh (M19, Android): two phones with Online off reach
      each other directly and through a third phone (Conest or the
      bitchat-android app) in between; bitchat users see no extra peer;
      Bluetooth off/on and walking out of range and back recover; a phone
      with many neighbours stays responsive; battery drain over an hour.
- [ ] Nostr private messages (M23, NIP-17): turn on in Settings →
      Connectivity; copy the address into 0xchat, Amethyst and Damus; one
      to one both ways, and a group of three with a subject; a stranger's
      chat stays a request until answered; Matrix-only mode hides it.
- [ ] Delta Chat (M24): with an email account set up (chatmail, e.g.
      nine.testrun.org), turn on Delta Chat; scan Conest's invite QR with
      Delta Chat (Android/iOS/desktop) and, the other way, paste a Delta
      Chat invite link into Conest; both show the chat verified; messages
      both ways with read marks; a group created in Conest and one created
      in Delta Chat (joined by its QR), members added and removed, leaving;
      files sent from Delta Chat show as a note; ordinary mail in the inbox
      is left alone.
- [ ] Q4 fixes: Windows PC and Android phone on the phone's hotspot —
      messages and files both ways (a route that never confirms gives way
      to another within ~10 s); Settings → Connectivity → "Let devices on
      this network reach this PC" on Windows (UAC prompt, then LAN works
      both ways); Android share menu (photo, several files, text) into a
      chat and a group; pasting an image (Paste media) and a keyboard GIF
      on Android; the gallery hides WhatsApp .Statuses and other .nomedia
      folders; the chat scrollbar thumb keeps its size (desktop); Linux:
      messages read while the window was in the background are marked read
      once you look; a LAN-only invite says so.
- [ ] M36 group calls (nightly 2026-10-15): calls with 3, 6 and 10
      people across Android, Linux and Windows; the forwarding member
      leaving mid-call; noise suppression on/off with a fan or keyboard;
      hold-to-talk (pointer and Space); moving between a group and a 1:1
      call; removing a linked phone during a call.
- [ ] Q4b file privacy: Samsung and Pixel photos/videos and GoPro/DJI
      tracks before/after with exiftool; Word/Excel/PowerPoint comments and
      tracked changes; Office/ODF/PDF files still open normally; Android
      file picker shows dot-folders where the provider allows.
- [ ] Q5: a group of three on one Wi-Fi where two members cannot reach
      each other (one Windows on a Public network) — messages still arrive
      through the third; a device with its clock an hour off — its messages
      sit in the right place; Test Routes on a same-version contact.
- [ ] M41 (when built): a phone with no internet installs Conest from
      another phone's hotspot page; a laptop hands an APK to a phone; a
      Linux zip shared to another PC over LAN; an old install updated
      through a contact over LAN or mesh; a split-APK install explains why
      it cannot share.
- [ ] M25 several routes: two phones on mains power and Wi-Fi with this
      nightly — a message's details list two or more routes on both sides;
      on battery a message goes on one route and another only when no
      receipt comes within ~3 s; battery saver uses one route; a group
      message's details list each member with routes and read time; a file
      shows bytes per route; Contact → Test Routes lists each route with a
      time, and a route with Wi-Fi isolation shows "no answer"; route dots
      on bubbles (filled/hollow); battery drain over an hour idle and while
      chatting, compared with the previous nightly.
- [ ] File privacy (Q3): with "Remove metadata from files" on (default),
      send a phone photo with location to another device (1:1 and in a
      group) and check its details show no location or camera data, the
      photo is not rotated, and quality is unchanged; a phone video, a PDF
      and a .docx lose their location/author; with the switch off they
      keep them; "Send files under random names" sends e.g.
      k3j2…​.jpg.
- [ ] Meshtastic/MeshCore app messages (M23): with the official apps on
      another phone and radio, direct messages both ways (delivered marks;
      "not delivered" when the other radio lacks our key), the primary or
      public channel both ways; turning the setting off stops them.
- [ ] Matrix verification with Element X (M23): from a direct chat, the
      shield button verifies the other person; Element X asks to verify
      us and the request appears once; the verified badge stays after a
      restart.
- [ ] Chat list filters (M23): with Matrix signed in, Nostr on and the
      Bluetooth mesh on, each network has a chip; hiding one in settings
      removes its chats and chip.
- [ ] bitchat chats (M22): with "Reachable by bitchat users" off, the
      bitchat iOS and Android apps list no Conest peer, but Conest shows
      their mesh chat; turned on, they list the chosen name within ~30 s;
      private messages both ways with delivered/read marks; the mesh chat
      both ways; "New identity" shows up as a new person; Conest group
      members who are not contacts reach each other over Bluetooth.
- [ ] Tor (M20, nightly): turn Tor on (Settings → Connectivity), it
      connects within a few minutes; with LAN, Iroh and relays off for the
      contact, messages arrive marked "Tor"; plain bridges from
      bridges.torproject.org connect where Tor is blocked; address stays
      the same across restarts and changes after off/on.
- [ ] Tor bridges with their type: paste obfs4 (and webtunnel) lines
      exactly as bridges.torproject.org gives them ("obfs4 IP:port
      FINGERPRINT cert=… iat-mode=0"); a line without a type or with a
      typo is refused with the line number.
- [ ] Nostr relay status (2026-10-06 fixes): a relay that asks to sign in
      turns green once it serves messages; relay.damus.io shows amber with
      "refused to sign in" (its server misconfiguration); a setup that had
      relay.0xchat.com shows relay.primal.net after updating; airplane
      mode / Wi-Fi switch shows plain-language errors and recovers.
- [ ] Media picker (Q1, Android): a library of thousands of photos scrolls
      to the oldest without stalls; album switcher; Android 14 "Select
      photos" shows the banner, "Select more" adds photos; Android 10 (API
      29) phone stays smooth; sending 20 photos shows "n/20" and the album
      arrives; the gallery button in a group chat shares photos.
- [ ] Album at 100% (Q1): send an album over Iroh relay, kill the receiving
      app right after the photos appear; the sender's bubbles finish within
      a few minutes (no pause button or route chip left on delivered
      photos).
- [ ] Contact recovery (Q2): remove a contact while the other phone is
      offline, then have it write → it shows "removed you"; add each other
      again → history kept. Add each other at the same time → both
      accepted. Approve while the requester is offline → it becomes
      accepted when back.
- [ ] Extended invites (Q2): with Nostr/email/Tor on, My invite shows a
      ci7 QR (or Beam when long); a 0.3.11 phone scans the Legacy invite;
      the codephrase still works; two phones with only Nostr (relays off,
      different networks) add each other and chat.
- [ ] Saved messages (Q2): pinned in all three shells; text, photos,
      voice, forwards from chats and groups; survives restart.
- [ ] Email on a flaky network: turning Email on while switching networks
      succeeds or shows a plain-language error instead of
      "SocketException … errno = 103".
- [ ] Matrix carrier (nightly): sign in on two devices (Settings →
      Connectivity), turn LAN and Online-Iroh off for the contact, messages
      still arrive; sign out on one side and the route disappears; Android
      keeps syncing in the background.
- [ ] Matrix client (M13, nightly): password sign-in and **Sign in with
      browser** (matrix.org, a Google/GitHub SSO account) on Linux, Windows
      and Android — the browser returns to Conest, and the app survives the
      switch on Android; Matrix rooms appear in the chat list with the
      badge; open a room, send/reply/edit/react/delete, scroll back through
      history; send an image and a file, view the image, download the file;
      accept and decline an invite; New Matrix chat; Set up recovery (key
      shown once), Enter recovery key on a second device and read old
      encrypted messages; Verify with another session against Element (both
      directions); sign out in Element → Conest notices; restart keeps the
      session (also after an hour with a MAS account: token refresh).
- [ ] App modes (M14): first launch → "Use as a Matrix client instead" →
      Matrix home, sign in, rooms; switch to Both in Settings → onboarding
      for a Conest identity; with an identity, switch to Matrix only → the
      Matrix home appears at once and Conest contacts cannot reach this
      device (no LAN/relay/Iroh activity, also after minimising, a Wi-Fi
      change or an app restart); switch back → chats return and pending
      messages from contacts arrive. Switching is refused during a call.
- [ ] Chat filters and route marks (M14): All/Conest/Matrix chips in Both
      mode (narrow and wide layouts); colour marks on sent and received
      messages in classic and Telegram layouts for LAN, Iroh direct/relay,
      relay and Matrix; legend under Settings → Connectivity; old messages
      show their recorded route.
- [ ] Plain Matrix fallback (M14): with a contact who linked Matrix and is
      unreachable (both devices' Conest routes off), the pending message's
      @ button / "Send via Matrix…" asks, sends to the Matrix DM (visible in
      Element), shows "Plain Matrix", and is not delivered again over Conest
      when the contact comes back.
- [ ] Network switching (M15): add a contact while on different networks,
      then join the same Wi-Fi; within ~10 s messages show "LAN direct"
      without pressing Check Paths; Check Paths no longer shows the
      "shared flag to bind()" error; switch Wi-Fi ↔ mobile data mid-chat.
- [ ] Matrix fixes (M15): room badges show member counts; previews show
      the latest message; a message starting with "> quote" shows in full;
      "Show joins, leaves…" toggle; verify with Element several times
      (including clicking "Verify by emoji" quickly in Element); sign out
      on a server that refuses it shows "Server refused sign-out".
- [ ] Calls in a stable build (M15): call button tooltip says experimental.
- [ ] Performance/battery: manual vs automatic transfers, frame times, idle
      cost on Android/Linux/Windows.

## Delivery rules

- I test only what runs headless (unit, widget, controller, native loopback,
  GitHub workflows); physical/GUI testing goes to the list above.
- Debug workflow at every half-milestone; nightly at every finished milestone.
  No local builds (Rust tests run in CI).
- Reviewable commits, pushed from a clean worktree; an independent review
  pass before shipping security-relevant work.

## Roadmap (priority order, set 2026-10-02)

### T1. Matrix — first new transport

Two layers, built in order. Matrix routes are opt-in and visible like Iroh
relay: the homeserver sees which accounts talk and when, never content.

**T1a. Matrix as a Conest carrier.**

- The user signs in to any Matrix homeserver account (their own or a public
  one). Conest envelopes, already end-to-end encrypted by Conest (v3 Olm or
  v2 static key), travel as custom events (for example
  `dev.conest.envelope`) in a private room between the two accounts, or as
  to-device messages.
- New `TransportKind.matrix` (appended; persisted names never change).
  Default order: LAN → direct Iroh → Iroh relay → Matrix → custom relays,
  under the existing per-contact transport policies.
- Matrix IDs travel as signed route hints in invites and contact exchanges.
  A Matrix-only peer still needs a Conest invite to be trusted.
- Files: small ones as encrypted blobs in the homeserver media repository,
  within its limits; large files stay on LAN/Iroh.
- Implementation: a small Dart Client-Server API client (login, room
  create/invite/join, send, `/sync` long-poll, media upload). Conest already
  encrypts the content, so the carrier needs no Matrix E2EE. Being plain
  HTTPS, it also suits the web guest client.
- Spike first: registration on public homeservers (captcha/email/SSO), rate
  limits, event size limits, `/sync` cost on Android, and whether to use
  rooms or to-device messages.

**T1b. Full Matrix client** — design and decisions in
`notes/MATRIX-CLIENT.md` (2026-10-03).

- **M13 (done 2026-10-03):**
  - matrix-sdk/matrix-sdk-ui in `conest_native`, behind the JSON C ABI;
  - password and OAuth sign-in (done 2026-10-03);
  - rooms, DMs and invites; a timeline with replies, edits, reactions and
    deletes;
  - media sending and viewing;
  - E2EE with cross-signing, a recovery key and emoji verification;
  - the carrier moves onto the SDK's single sync.
- **M14 (done 2026-10-03):**
  - a switchable app mode (Conest only / Both / Matrix only, where Matrix
    only needs no Conest identity);
  - All/Conest/Matrix filters in the chat list;
  - route marks in every layout for inbound and outbound messages, with
    LAN direct, LAN relay node and other-device relay told apart;
  - an ask-each-time plain-Matrix fallback for unreachable Conest contacts
    who have a linked Matrix ID.
- **Later:** spaces and the room directory, Matrix calls, push, and several
  accounts.
- **R1/R2:** relaying through non-contacts (LAN open relays with blinded
  mailboxes, then online over Iroh). Status and plan are in the same note.

### T2. Censorship-resistant transports (order set 2026-10-04)

Plan: `~/.claude/plans/velvet-seeking-walrus.md`; research in
`notes/TRANSPORTS-CENSORSHIP.md`. Each one is a sealed carrier route that
reuses the Matrix carrier design, with its address sent in the contact
exchange.

| Milestone | Scope | State |
| --- | --- | --- |
| M16a Shared carrier layer | `carrier.dart` (sealer, framing presets, reassembler, adapter base), kind traits, `carrierAddresses` in contacts and the exchange, route rank and per-kind timeouts | Done (c471e84); debug run 37205695353 green except a pre-existing timing race in a ratchet test, fixed |
| M16b Nostr carrier | Pure Dart (secp256k1/BIP-340, NIP-44, relay pool with NIP-42 AUTH; reusable by the web client); kind-1059 events from throwaway keys, NIP-44 content carrying the sender carrier key + frame; settings panel; CI job against nostr-rs-relay and strfry | Done (5196aa2), reviewed and fixed; passes against nostr-rs-relay and strfry (run 37208323987); nightly v0.3.11-nightly.20261004.2 |
| M17 Email carrier | Pure Dart IMAP IDLE/SMTP + PGP/MIME with an OpenPGP password message (gpg-interoperable) under the recipient's mailbox key; chatmail auto-accounts or own IMAP/SMTP; GreenMail CI | Done (c8bb277), reviewed and fixed; passes against GreenMail (run 37211005814); nightly v0.3.11-nightly.20261004.3 |
| M18 LoRa mesh | Radio links (USB serial on desktop/Android, BLE Nordic UART, TCP); 18a Reticulum (pure Dart, interop with Python RNS; rnsd/RNode USB/Wi-Fi/BLE), 18b Meshtastic (client API, DMs on private port 300), 18c MeshCore (companion protocol, peer-aware contact sync) | Done (18a 62505fb, 18b/18c d2a9ea8), reviewed and fixed; CI against Python RNS and meshtasticd; nightly pending. Left: tiny/compact envelopes for slow LoRa, Meshtastic over BLE, removing departed peers from MeshCore radios, airtime budget across radios |
| M19 bitchat Bluetooth mesh | Dart bitchat packets + relaying mesh; Android GATT server+client; Conest frames as bitchat private packets with per-pair hourly ids + MAC, no announces (privacy redesign after review). Linux bluer and Noise DMs with bitchat users deferred | Done (debug run, review fixes) |
| M20 Tor with bridges | Arti 0.47 onion service per device in conest_native; plain and PT bridges (lyrebird 0.8.1 built in CI, bundled on all platforms); live CI over real Tor (own onion loopback + obfs4 via Moat bridges); three independent reviews | Done; ships in stable v0.3.11 |

- Nostr review leftovers (2026-10-04): the sender hint inside a gift wrap is
  not authenticated until the seal opens, so a stranger knowing a contact's
  carrier key can fill that contact's 8 reassembly slots (limited by the
  per-relay budget); dart:io WebSocket buffers a whole message before the
  512 KiB check; Nostr crypto runs on the UI isolate (~6 ms/event).
- Nostr DMs and Delta Chat chats are later, separate features.
- One firmware for all three LoRa networks is not practical (one PHY
  setting at a time); Conest drives each radio's stock firmware instead.
- Still open after these: Yggdrasil, I2P.

### Next (approved 2026-10-06; full plan in ~/.claude/plans/velvet-seeking-walrus.md)

- **Roadmap order (user, 2026-10-13: easiest first, dependencies kept):**
  Q4 quick fixes → M24b Delta Chat rest → M25 path manager / multi-route →
  M34 user modes → M35 translations → M36 group calls + noise suppression →
  M37 desktop Bluetooth mesh → M29a/b multi-device → M26 relay v2 (pluggable
  outer layer, TLS on 443) → M27 transfers → M28 call paths (relays as
  group-call forwarders) → M29c/d → M32 personal relay → M33 device sync →
  M38 stealth transports (Reality-/Hysteria2-like, SSH, own) → M30 Telegram
  → M31 Discord → M39 Conest public channels → M40 bots/AI/smart home.
  M41 (Conest shares itself) goes right after M35 translations.
- **Progress 2026-10-15:** nightly 20261015.1 (M36, Q4b, Q5). Then:
  own devices out of touch pause until confirmed both sides (nothing
  lost), contacts' devices their siblings stopped counting are flagged;
  Q6 error history (debug/nightly), full transport tests and automatic
  runs (`--debug-run=routes`, adb extra `conestDebugRun`,
  tool/device_lab/run_tests.sh); M42: background upkeep by power, own
  devices forward for each other, quiet route re-checks after network
  changes, connection map (Advanced). Left in M42: censorship detection,
  per-network memory (expire unused networks after 30 days — confirm
  with the user). Real-device runs wait for adb/ssh access.
- **Update 2026-10-15 (user reports and requests; details in the plan
  file):** after merging M36 and Q4b: Q5 bug fixes (capabilities that were
  lost, order whatever the clock, group messages through other members,
  clock warning) → devices out of touch with their account (both own and
  contacts' devices; configurable days; sync stops until confirmed) → Q6
  debug harness (persistent error history in debug/nightly, full
  transport exchange tests, CLI/adb triggers; then tests on the user's
  Android/Linux/Windows devices and a VPS relay) → M42 passive mesh and
  network awareness (energy-gated upkeep, connection map, own-device
  mesh, VPN/network switch handling, LAN hints that age out). Appended at
  the end: M43 several accounts per device, M44 guest mode and tiered
  public chats, M45 own devices share settings/transports (incl. using a
  transport configured on one device through it; several transports of a
  kind; one radio node for several devices; group-only members via a
  mutual contact's email/Matrix), M46 profile pictures and profile
  overhaul, M47 mods and plugins (visual mods shown on profiles,
  modpacks, functional plugins; transports via plugins after M40), M48
  per-network app modes (Telegram, Discord). Desktop settings as pages
  join the M34 audit; user documentation at the next stable release.
- **Q4 (next):** fixed-size scrollbar thumb; ack-timeout escalation to
  other routes then store-and-forward (one-way LAN, Windows firewall rule);
  Linux read marks; invites always carry an internet route, other routes
  exchanged after pairing; Android share menu and image paste; gallery
  hides .nomedia/hidden folders, file picker shows hidden; Q3 review
  follow-ups (MP4 uuid/GPS tracks, Office authors, PDF scope, isolate).
- **Q4 status (2026-10-13):** committed 3929653 (debug run 38422124132
  green); its independent review failed on a usage limit and must be re-run
  before the next nightly. October 13 nightly tagged on 540c88c.
- **Delegated to agents (2026-10-13, user request):** prompts in
  `PLAN_<id>.md` in the main checkout, shared rules in `PLAN_AGENTS.md`,
  helper `.agent-tools/fmt_mine.py` (all git-excluded). Each agent works in
  `.worktrees/agent-<id>` on `agent/...` from 3929653 and fills a Handoff
  section; the main session then reviews, debugs and merges.
  - Q4b file privacy follow-ups (`agent/q4b-file-privacy`)
  - M24b Delta Chat second half (`agent/m24b-delta-chat`) — **merged
    2026-10-15** (b6a23c2; debug run 38708563750 green)
  - M26 relay v2, registration, TLS 443 + decoy (`agent/m26-relay-v2`)
  - M36 group calls + noise suppression (`agent/m36-group-calls`) —
    **merged 2026-10-15** (127a11e)
  - Q4b — **merged 2026-10-15** after compiling it for the first time
    (two compile errors; scheduled Saved messages bug found by its tests;
    all 29 sabotage cases proven)
  - M37 desktop Bluetooth mesh (`agent/m37-desktop-bluetooth`)
  - M35b translate the rest, RTL, store texts (`agent/m35b-translations`,
    from 9c55fa0; prompt PLAN_M35b.md, added 2026-10-14)
  The main session keeps M25 (path manager, multi-route; includes storing
  on two relays), then M34, M35 and M29.
- **M25 done (2026-10-13), nightly v0.3.12-nightly.20261013.2 on d552a42.**
  Second half: combined receipts, relay-node LAN label only from the local
  network (else internetDirect), escalation paced by RTT, Meshtastic
  delivery confirmations (destination-only; fixed empty-payload acks being
  dropped), radio sends stopped by receipts, second relay long-polled when
  unconstrained. Moved to M27: merging TransportRouteStats and
  RouteHealthTracker (first needed for file striping). Still open: MeshCore
  and Reticulum confirmations.
- **M29a/b progress (2026-10-14):** account key + upgrade, signed device
  list, QR linking with a compared code (nightly 20261014.2); contacts
  reach every device of an account and see one chat. Own-device sync:
  hidden own-device records from the signed list; account_sync events
  (sent texts incl. Saved, delivered/read state, read position) through
  the persistent queue (folded, capped 500/device, 14-day expiry); own
  lists adopted/merged with guards (own and original device kept, keys and
  linkedAt fixed, 24h by local first-seen, 4 additions/day/sender,
  revocations of listed devices always, unknown ones ≤16/list and outside
  a 64-place reserve). Reviewed six rounds. Left: files/voice/polls/groups
  (M29d)/edits/reactions sync, history window, Matrix linking; additions
  counter is in memory; account-key rotation.
- **M35 first part (2026-10-14):** flutter_localizations + ARB (en source
  with descriptions; ar, fa, id, ru, zh AI-translated and marked), language
  picker with AI note, RTL via locale, l10nOf fallback, TRANSLATING.md +
  README; ~110 strings (setup, modes, onboarding, tabs, calls, message
  details/menu, composer, search, Settings sections, group/contact
  dialogs). The rest is delegated as M35b. Nightly 20261014.1 = modes.
- **M34 progress (2026-10-14):** UserMode (Simple/Standard/Advanced);
  new identities choose after onboarding (+ "how Conest reaches people"),
  old vaults stay Advanced; mode picker in Settings → Personal; outside
  Advanced no route dots, details show times only, path checks/route tests
  hidden; Simple: larger text, personal settings only (+ Show all), no
  chat filters; Standard on phones: Chats/Calls/Settings tabs with a call
  list. Left: per-screen audit (network chats, status texts), onboarding
  previews per mode.
- **M25 progress (2026-10-13):** EnergyPolicy (Linux/Windows/Android power,
  metered) → fanout single/escalate/all; extra copies on other routes (one
  per kind; one storing carrier; radios only when nothing else worked
  lately, ≤600 B), capability multiRouteMessagesV1; receipts name arrival
  routes (route families), so copies don't hide one-way routes; route
  traces on messages (incoming arrivals, outgoing per member, read times,
  file bytes per route); message details view (1:1 + groups); route dots;
  Test Routes (route_probe, routeProbeV1) feeding ranking. Left for the
  second half: PathManager merge (TransportRouteStats + RouteHealthTracker,
  EWMA throughput), interval from route RTT, radio receipts →
  reachedDevice, cancelling carrier sends on receipt, watching two relays,
  one receipt for copies arriving within ~1 s (review L2: today each new
  route gets its own receipt, ignoring the receiver's battery saver), and
  relay-node ingress labelled lanDirect can falsely confirm LAN (review L1b).
- **M41 Conest shares itself (user, 2026-10-13; after M35):** every
  instance hands out its own build (Android APK, desktop bundle zip) and,
  opt-in on unmetered networks, signed copies of the other platforms'
  builds from the release feed; via a local web page + QR (LAN or an
  Android local-only hotspot, token URL, auto-stop), the Android share
  sheet, save to file/USB, and to contacts/groups as a verified installer
  (signed release manifest) with Install/Update. Details in the plan file.
- **M36 group calls (user decision):** mesh up to ~5, then an elected
  forwarder; Matrix (MatrixRTC) and other networks' calls; switch mesh ↔
  Matrix mid-call automatically or by vote; both at once on unmetered/mains
  devices; later high-tier Conest relays as forwarders; noise suppression on
  by default.

- **Release:** new cat icon on all platforms, then **stable v0.3.11**
  (Matrix and forward secrecy on in stable). Nightlies continue as 0.3.12.
- **M21:** done except device-only items:
  - forwarding through a contact (96aafac, reviewed);
  - fast polling only for relayed transfers (3912ca5);
  - 1 MiB Iroh blocks behind a capability (7e20ad3);
  - stable/nightly update switch (cc20682).
  - Background notifications and background runtime on by default wait
    for the device checklist.
- **M22 progress:**
  - fragments (2e4fdaf);
  - links of any size (72896d3);
  - Noise XX against vectors (a02ef1c);
  - direct messages, announces and receipts (b40afc8).
  - review fixes (6795bfb).
  - 0.3.12 nightly (M22 half + Q1/Q2) published 2026-10-08:
    v0.3.12-nightly.20261008.1 on c582faa (debug run 37745644035).
  - bitchat chats (c9bcf9b, two reviews): "Reachable by bitchat users"
    (separate identity, renewed weekly, hidden by default), signed mesh
    chat read/write (compression-compatible, long text as up to 5 parts),
    private chats with receipts, `networkChats['bitchat']`, chats screen;
    group members who are not contacts get Bluetooth mesh routes.
  - Gateway (9171804, two reviews): "Share internet with bitchat users"
    (capability bit 2, NOSTR_CARRIER 0x28 uplink to the cell's 5 geo
    relays from bitchat's list, downlink for cells nearby phones used,
    caps on deposits, cells, sockets and airtime).
  - **M22 complete:** v0.3.12-nightly.20261008.2 on 5e69807 (debug run
    37782029415).
- **M23 progress:**
  - First half (26fde3e, two reviews): network chats in the chat list
    (Matrix, Nostr, bitchat sources, per-network chips, "show in chat
    list"), Nostr NIP-17 private messages one to one and in groups.
    Nightly v0.3.12-nightly.20261008.3 on 137ddec (debug 37789436039).
  - Second half (3eb971e, reviewed): Meshtastic and MeshCore app messages
    (DMs with delivered/refused, channels as group chats), Matrix user
    verification (Rust verify_user/user_verified, in-room requests from
    DM partners only). Debug run 37824209993 for the M23-complete nightly
    (October 8, fourth build).
- **M24 progress:**
  - First half done: OpenPGP public-key layer, gpg-interop tested
    (c330102); Delta Chat mail format (8da8720); Securejoin (classic and
    v3 with AES-OCB/SEIPDv2, RFC vectors), one-to-one and group chats
    (a8ee85c, df03d9a); six independent review passes, all findings fixed
    (bd55c71, e7bcd07, 99a083d, dc904b0, 252e5db). Nightly
    v0.3.12-nightly.20261013.1 on 252e5db once its debug run is green.
  - Second half: files both ways (incl. Delta's pre/post messages),
    reactions, edits and deletions, avatars, Chat-Group-Member-Timestamps
    (per-member add/remove times from senders' dates; review item D),
    a sender-local display name for random file names.
- **Q3 (done early, c4767bf + 3f2528e):** metadata removal on by default,
  random names off by default, 1:1 and groups. Goes into the next nightly.
- **M22:** bitchat interop for iPhone:
  - link layer: fragments, any MTU, the iOS notification stream;
  - an opt-in "Reachable by bitchat users" signed announce;
  - Noise XX DMs and receipts;
  - an optional gateway for geohash chat.
- **M23:** network modes framework (generalise the Matrix app mode: chat
  lists, filters and "only" modes for each network), Nostr NIP-17 DMs,
  Matrix DMs for Element X, and Meshtastic/MeshCore native-app DMs.
- **M24:** Delta Chat chats (Autocrypt, Securejoin, Delta headers).
- **M25:** path manager and energy policy (battery saver, metered, mains
  power), plus **route testing with a contact** (user request, 2026-10-06):
  - "Test routes" on a contact (and automatic, when energy allows and the
    contact is idle): a small echo envelope over every available path (LAN,
    Iroh direct/relay, Conest relays, Tor, Nostr, email, mesh carriers),
    timing the round trip and noting failures;
  - optional stability tests: for files, a 1–4 MiB block exchange giving
    bytes/s and stalls; for calls, ~10 s of call-sized datagrams giving
    loss, jitter and RTT;
  - results feed PathStats, so routes are ordered by them for messages,
    files and calls; the contact's connectivity dialog shows the ranking
    and when it was measured;
  - the echo is answered only for contacts and is rate-limited; a new
    capability `routeProbeV1`.
- **M26:** relay protocol v2:
  - refactor, then tokio;
  - framed and Noise_NK on port 7667;
  - mailbox ownership and blinded mailboxes;
  - Matrix-like registration (open, invite codes or a password) and tokens
    for tiers 2–4;
  - each message stored on two relays, and two relays watched.
- **M27:** tier 2 blobs (each CAT2 block uploaded once) and tier 3
  multi-source transfers (striping by measured speed, hedging, failover).
- **M28:** tier 4 calls:
  - a relay UDP media path (TURN-like, re-latches when a device roams);
  - a call path manager: warm standby plus burst duplication on
    battery-limited devices, always duplicate on mains power and unmetered
    networks.
- **M29: multi-device accounts** (planned with the user 2026-10-06; full
  design in the plan file): own keys per device under an account master
  key, contacts accept certified devices ("new device of X"), optional
  sync (Matrix sync room + direct), recent history + on demand, full
  history on an own high-tier relay. Order: a+b right after M25, c+d
  after M27.
- **Groups everywhere (user, 2026-10-07):** every feature, done or
  planned, also covers group chats, group files and group-only members;
  per-milestone group items are in the plan file. Q1/Q2 group follow-up
  comes before the 0.3.12 nightly.
- **Nightly at every half-milestone** (user, 2026-10-07), after a green
  debug run. Next: 0.3.12 nightly (M22 half + Q1/Q2).
- **Q2 progress:** contact recovery (132c285, review fixes 01ad18a), Saved
  messages + README/onboarding (4dc2560), extended ci7 invites and pairing
  over carriers (cf99922), second-review fixes (ce91494). Debug run
  37628630258 green; 37635376399 running on ce91494. Q2 done apart from
  device checks.
- **Not yet device-verified:** carrier pairing on real Nostr/email/Tor;
  email and Tor senders are self-claimed, so carrier pairing there is only
  as strong as any first-contact request (the invite still decides).
- **Q2 (2026-10-07, now):** contacts that recover from anything (known
  contacts can request again; accepts/declines/removals retried; implicit
  acceptance; re-add after a lost or remote removal; pairing over carriers
  via ci7 invite carrier hints; carrier-set digest so later routes reach
  every contact), README + onboarding refresh, local Saved messages.
- **M30 Telegram** (TDLib client compliant with Telegram's developer terms,
  bot/user-account carrier, own-device bridge incl. mesh, Conest plugin
  API) and **M31 Discord** (bot carrier via OAuth install, opt-in client
  with a ToS warning), after M29c/d. Saved-messages sync in M29b.
- **New requests (2026-10-08; details in the plan file), all with group
  parity:**
  - **Q3 (after M24):** strip EXIF and other metadata from sent files (on
    by default; JPEG/PNG/WebP/GIF/MP4/MOV/HEIC/Office/PDF, without
    re-encoding) and random names for sent files (off by default), both
    toggles in Settings → Privacy.
  - **M25 additions:** every transport a deduplicated incoming message
    came over, in message info; outgoing group messages keep dots in the
    bubble and get Info with each member's status, transports and times.
  - **M32 personal relay:** blind by default (no keys; stores encrypted
    messages, sync data and files for the account as storage allows), or
    an opt-in trusted headless own device; Docker, systemd, one-line
    installer, "Add my server" QR.
  - **M33 device-to-device sync:** a swarm between online own devices
    (pieces from every device that has them), steady by default (capped,
    pauses on low battery), fast only on unmetered networks after the user
    confirms.
  - **M34 user modes:** minimal / normal (Telegram/WhatsApp-like) /
    advanced, chosen at onboarding after a shared setup that offers
    transports; minimal and normal show only delivered/read.
  - **M35 translations:** fa, ru, zh-Hans, id, ar (AI-translated, marked
    in README and Settings), RTL, ARB files ready for Weblate.
  - Order: … → M30 → M31 → M32 → M33 → M34 → M35.
- **Revised order (2026-10-06 evening):** Q1 fixes (album stuck at 100%,
  media picker paging/lag/partial access, encrypt-once + duplicate-ack
  ratchet fix) → M22 rest → M23 → M24 → M25 (+ multi-route messages and
  route marks) → M29a/b → M26 → M27 (M27a: one peer over several routes)
  → M28 → M29c/d.

### M21. Testing feedback (2026-10-05)

- **Fixed (f135e77):** file sending over Iroh stalled, jumped and stuck
  on "reconnecting" (retry/stall timers shorter than a window of 4 MiB
  blocks on a slow path); now sized from the measured rate. Smaller Iroh
  blocks still need a capability (receivers accept 128 KiB or 4 MiB only).
- **Fixed (f135e77):** a file over the 100 MB Iroh limit started whenever
  LAN was merely enabled; now refused unless a LAN path worked recently.
- **Done (registry):** routes are ordered by policy, then routes that did
  not just fail (cooldown 15 s doubling to 10 min), then path kind, then the
  measured send time for that contact (moving average of small envelopes;
  per-kind estimates until measured), then the fixed rank. Next: throughput
  for files (bytes/s per route) feeding the transfer window and the Iroh
  limit decision.
- **Relay through a contact** (A LAN only, B LAN + internet, C internet +
  another LAN; A must reach C via B). Design:
  - B opts in ("Carry messages for my contacts", per contact); its
    capability list advertises it.
  - When A has no working route to C, A seals the envelope for C as usual
    and wraps it in a *forward* envelope sealed to B (B learns only "for
    device C", size and timing), with C's route hints from A's contact
    record (Iroh endpoint, relay mailboxes, carrier addresses).
  - B accepts forwards only from approved contacts, within quotas (count,
    bytes, 7-day TTL), and delivers through its own registry and relays
    with C's hints; C cannot tell A's message came via B except by route
    mark ("via contact").
  - Receipts travel back the same way or directly; duplicates are dropped
    by message id. Files stay out of scope at first (messages, receipts,
    small envelopes).
  - Tests: three controllers with A LAN-only to B, B and C on a fake
    internet relay; B refusing non-contacts and over-quota forwards.
- **Background work like Telegram:** messages, calls and file progress
  notifications while backgrounded; battery and smoothness optimisations,
  especially on phones.

### After the transports

- **C. Encrypted backup/restore:** passphrase export of the vault and files;
  a restore re-keys as a new device.
- **D. Web guest client:** opened from a site/IP that hosts a relay; data in
  the browser only. Can reuse the T1a Matrix client over HTTPS alongside Iroh
  WASM.
- **F. Channels/broadcast** (Megolm-style sender keys beyond 16 members).
- **G. Multi-device identity**, then **H. video calls**.
- **In parallel:** M11 and calls to stable after device testing; the
  Signature reskin when `main.dart` churn is low.
- **Deferred until popular:** Conest's own relay federation, push and
  obfuscated relay transports.

## Tor follow-ups (review 2026-10-05)

- Restricted discovery (client authorization per contact) so only contacts
  can reach the onion service at all; today any holder of the address can
  open streams (bounded: 32 streams, 4 per circuit, intro rate limit, 32 MiB
  queued frames, read timeouts).
- The onion address lasts until Tor is turned off, and every contact has it,
  so contacts can see when the device is online. Rotate it (new address
  sent in the contact exchange) on a schedule.
- Arti keeps the onion key in plaintext in `<vault>.tor/state/keystore`;
  encrypt it with the vault key or rebuild the service key from the vault.
- iOS bitchat centrals with an MTU below 515 get no notifications from
  Conest phones (Conest needs whole 512-byte packets per write).

## Known flaky tests

- `forward-secret sessions ratchet peers switch to forward-secret envelopes`
  failed once on CI (run 37505331047, a v2 envelope among the directs) and
  passed on rerun and 5/5 locally: `settle` uses fixed 10 ms rounds while
  the ratchet bundle exchange runs in the background. Make it wait for the
  session instead.

- `email_carrier_test: a frame arrives as encrypted mail and the mail is
  deleted` timed out once in a `-j 4` full local run (2026-10-06); passes
  alone. Watch for repeats.

- `Iroh group-only members exchange messages and receipts relayed=false
  native=true` failed again (run 37313268472, 20 s wait); each wait now
  names its step, so the next failure shows where it stalls.

- Local only: `native Iroh direct contact adding works without LAN or any
  relay` needs the native library (no skip), so it fails wherever none is
  built (FfiNativeIrohBridge.tryCreate() is null). Not run in CI. Add a skip
  or run it in the Linux native job.

- `forward-secret sessions group file frames between ratchet peers use bulk
  epoch keys`: timed out at the 5 s `_waitForIroh` once (2026-10-05) during a
  full local run while another test process loaded the machine; passes
  alone. Watch for repeats.

- Fixed 2026-10-04: `a delayed old capability list cannot withdraw the
  ratchet` took its "before confirmation" time after pairing; on a slow CI
  runner the session was confirmed during pairing (run 37205695353).

- `Iroh group-only members exchange messages and receipts relayed=false
  native=true` (Linux native qualification): a 5 s native Iroh delivery wait
  timed out once in run `37115610474` and passed on rerun. Watch for repeats.

## Delivery audit leftovers (2026-10-04)

- `pollNow` still awaits the retry and heartbeat passes, so a slow pass
  delays inbound fetches (make them single-flight and unawaited, with test
  updates).
- The long poll is not restarted on a network change, and the Matrix sync
  backoff (up to 60 s) is not reset either (generation-tag long polls;
  restart the native sync).
- Iroh UDP direct hints are also tried as legacy `directInternet` routes.
- Passive LAN discovery of known contacts: send one pairing ping on each
  network change.
- The LAN-direct cache falls back to an off-subnet host for files.

## Known limitations

- relay.damus.io and relay.nostr.net (as of 2026-10-06) require NIP-42
  sign-in to read gift wraps but refuse every sign-in ("relay needs
  serviceUrl to be configured"), so they cannot deliver Conest frames to
  readers. They are no longer defaults; setups that list them show why.

- Matrix carrier frames are acknowledged to the homeserver by the native
  sync before Dart handles them; a crash in between loses those frames.
  Conest's own acks and resends recover messages; unacknowledged controls
  may need a later retry pass. A native journal is possible if this shows
  up in testing.

## Housekeeping

- Unmerged branches kept: `feature/first-launch-storage-ghost`,
  `design-rework`, `design-rework-ui`.
- Old checkout changes are in stash `conest-pre-sync-20261002` (`f3616923`).
