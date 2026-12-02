# Full Matrix client (roadmap T1b, milestones M13–M14)

Status: planned 2026-10-03 with the user's decisions below. Builds on the T1a
carrier (`notes/MATRIX.md`).

## User decisions (2026-10-03)

- **App mode is switchable:**
  - **Conest only:** today's app.
  - **Both:** Conest and Matrix side by side.
  - **Matrix only:** a standalone Matrix client. All Conest features are
    hidden, even if a Conest identity exists, and no Conest identity is
    needed.
- **Chat list:**
  - Both mode shows one list with a Matrix badge, plus filter toggles: All,
    Conest only, Matrix only.
  - Single modes show only their own chats.
- **First milestone scope:** core messaging and media together.
- **Plain-Matrix fallback for Conest contacts:** ask each time before sending
  a message as a plain Matrix DM.
- **Route marking:** mark and colour every message by the route it actually
  took, in both directions and in every layout, including existing messages
  where the route is known:
  - LAN direct, LAN relay node, relay through another device;
  - Iroh direct, Iroh relay, Conest relay;
  - Matrix carrier, plain Matrix.

## Architecture

- **Engine:** matrix-sdk 0.19 (Apache-2.0; e2e-encryption, sqlite and OAuth
  login) plus matrix-sdk-ui (Timeline) in `conest_native`. Its store holds
  the sync state and crypto keys, in SQLite under the app support
  directory. The store passphrase is derived from the vault key. The web
  client can later use the SDK's IndexedDB store.
- **Bridge:** the same narrow C ABI style as the ratchet and Iroh:
  - `conest_matrix_call(json)` starts a command on the native Tokio runtime
    and returns a request id;
  - `conest_matrix_next_event()` delivers results and live updates (room list
    changes, timeline diffs, verification prompts, sync state) to a Dart
    reader isolate.
- **One Matrix login per device:** the SDK owns the session and the only
  `/sync`. The T1a carrier sends and receives its to-device frames through
  the SDK. Its own Dart sync loop is retired, and an existing carrier session
  migrates by restoring its access token and device id into the SDK.
- **Sign-in:** password first, then OAuth (MAS) through the system browser,
  with a loopback redirect on desktop and an app link on Android.
  matrix.org accounts without a password need OAuth.
- **E2EE:**
  - cross-signing bootstrap;
  - a recovery key (secret storage and key backup) to read history on a new
    device;
  - interactive emoji verification with another session;
  - visible warnings for unverified devices and messages that cannot be
    decrypted.

## Features in M13 (core + media)

- **Rooms and DMs:** a list with names, avatars, last message, unread
  counts and highlights.
- **Invites:** accept or decline; start a DM by Matrix ID.
- **Timeline:** text, notices, emotes, replies, edits, reactions,
  redactions, images, files, audio, video, and placeholders for messages
  that could not be decrypted. Paginate back.
- **Sending:** text, replies, edits, reactions, deletes and attachments
  (encrypted upload in E2EE rooms). Sent read receipts.
- **Media:** thumbnails and downloads through authenticated media.
- **UI:** the existing bubbles and composer, reused through an adapter
  model, with Matrix-specific details (room members, encryption state).

## M14 — app modes, routes and fallback

- **App mode setting and first-launch choice:**
  - Matrix only (no Conest identity), Conest only, or Both.
  - The mode can be switched later in Settings.
- **Chat-list filters:** All / Conest / Matrix in Both mode.
- **Route recording:**
  - record the route for inbound messages too (from the ingress path);
  - split LAN into direct, the recipient's relay node, and another device's
    node;
  - Matrix carrier and plain Matrix get their own marks;
  - colour chips in every layout, with a legend in Settings.
- **Ask-each-time fallback:** when a Conest contact with a linked Matrix ID
  is unreachable on every Conest route, the pending message offers "Send
  via Matrix as a plain message?" Sent messages appear in the Conest
  conversation, marked "plain Matrix".

### M14 implementation plan (2026-10-03)

Three slices, each with its own tests and checkpoint.

**M14a: app mode.**
- `VaultSnapshot.appMode` {conest, both, matrixOnly}.
  - Default: `both` for an existing identity, asked at first launch otherwise.
  - The vault exists without an identity, so Matrix-only mode stores only
    the Matrix session there.
- Onboarding offers "Create a Conest identity" or "Use as a Matrix client".
- Matrix-only mode:
  - shows a Matrix home: sign-in, room list, room screen, account panel,
    and the mode switch;
  - starts none of the Conest networking (local relay node, LAN, Iroh,
    polling); an existing identity stays dormant.
- The account panel (sign-in, recovery, verification) moves out of
  Settings into `ui/matrix_account_panel.dart`, shared by Settings and the
  Matrix home.
- Both mode: chat-list filter chips All / Conest / Matrix, remembered per
  device. A single mode shows only its own chats.

**M14b: route marks.**
- A new persisted `ChatMessage.route` (`MessageRoute` enum; names never
  change once persisted):
  - lanDirect (LanDirectChannel);
  - lanOwnNode (stored on the recipient's own relay node over LAN);
  - lanDeviceRelay (another device's node);
  - lanLobby;
  - irohDirect, irohRelay;
  - conestRelay;
  - matrixCarrier, plainMatrix.
- Outbound: set from the delivery route. `_DeliveryRoute` gains the route
  and the endpoint's owner.
- Inbound: `_processEnvelopes` takes a route instead of the bare
  `ingressKind`:
  - `_handleLanDirectEnvelope` → lanDirect;
  - the poll of 127.0.0.1 → lanOwnNode;
  - other LAN poll routes → lanDeviceRelay;
  - relay routes → conestRelay;
  - `_handleTransportInbound` → irohDirect or irohRelay from its path;
  - `_handleMatrixInbound` → matrixCarrier;
  - the lobby mailbox → lanLobby.
- Existing messages are derived from transportKind and transportPath:
  - iroh direct/relayed and conest relay map exactly;
  - an old LAN mark shows as plain "LAN".
- A coloured chip in every layout (Telegram layout included) for both
  directions, a legend in Settings, and the route in Message details.

**M14c: ask-each-time plain Matrix.**
- A Conest contact with a linked Matrix ID, whose pending message has failed
  on every Conest route (including the carrier), shows "Send via Matrix as a
  plain message?" on the pending bubble.
- On confirm:
  - send `m.text` to the DM with that Matrix ID (created if missing);
  - mark the Conest message plainMatrix and delivered-to-server.
- Replies from that DM are not merged into the Conest chat; they stay in the
  Matrix room, linked from the contact.

## Matrix as a transport without users' Matrix IDs (question, 2026-10-03)

Today the carrier needs a Matrix account on both sides. The user asked
whether Matrix servers can carry Conest traffic when neither side has a
Matrix ID. They can't anonymously: every Matrix API call that sends
anything needs an account (a full one, or a guest). The workable options:

1. **Carrier accounts created by Conest (recommended).**
   - Conest offers "Create a Matrix carrier account", picks a homeserver
     and registers through the server's own sign-up page in the browser
     (OAuth `prompt=create`, or the registration fallback page). That page
     handles the captcha, e-mail or terms.
   - The user never types or sees a Matrix ID.
   - The account is used only by the carrier and its address travels in
     the existing signed contact exchange.
   - Cost: the server's sign-up rules apply. Most public servers require a
     captcha or e-mail; servers with open registration are rare (abuse).
2. **Guest access when only one side has an account.**
   - The account holder's device creates a private room with guest access.
     The other side registers as a Matrix guest (`register?kind=guest`) on
     a server that allows guests, joins with the room id from the contact
     exchange, and both exchange sealed envelopes as room events instead of
     to-device messages.
   - Cost: guest access is off by default in Synapse and disabled on many
     servers. Guests can't create rooms, and their messages persist in room
     history until it expires.
3. **Community or self-hosted Conest homeservers.**
   - A homeserver (Synapse or Conduit) that allows open registration for
     Conest devices behind a simple proof of work.
   - Fully automatic, but it is the "own relay network" deferred until the
     app is popular.

Not considered: one shared account baked into the app (its credentials
would be public and the account banned quickly).

## Later

- Spaces, room directory and joining by alias.
- Matrix calls (MatrixRTC).
- Push notifications (UnifiedPush/FCM).
- Multiple Matrix accounts.

## Relaying through non-contacts — current state and plan

- **Today:**
  - every device runs a local relay node that stores sealed envelopes for
    any recipient mailbox;
  - senders only use relay-capable contacts' nodes, and recipients only
    poll their contacts' nodes;
  - so A reaches C through B only when B is a contact of both (or a
    configured relay);
  - group history can be carried by any authorized group member, which is a
    group-only exception;
  - courier queue primitives exist, but forwarding is off;
  - nothing relays through a non-contact online, and Iroh does not forward
    between peers.
- **Plan (R1, LAN first):**
  - relay-mode devices advertise "open relay" in LAN beacons;
  - senders deposit sealed envelopes for an unreachable recipient on open
    relays seen on the same LAN;
  - recipients poll open relays on their LAN;
  - mailboxes use a blinded id (an HMAC of the recipient id with a rotating
    epoch salt), so relays learn neither identities nor social graph;
  - limits: quotas per sender and per mailbox, a TTL, opt-out, and no relay
    learns plaintext.
- **Plan (R2, online):**
  - relay-mode devices could accept store/fetch over Iroh from non-contacts
    who learn their endpoint (group members, or a published open-relay
    list);
  - needs abuse controls (proof of work or quota tokens) before it is
    enabled.
