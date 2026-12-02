# Matrix transport — design (roadmap T1, milestone M12)

Status: T1a in progress (2026-10-02): Q1 (client, carrier, fake homeserver) and half (controller wiring, vault, contact exchange, settings UI) done on `feature/matrix-carrier`. T1b is outlined at the end.

## Goal

Reach a contact through any Matrix homeserver when LAN and Iroh fail (T1a),
and fall back to plain Matrix messaging, including people who do not run
Conest, when every Conest route fails (T1b).

## Facts this design relies on (checked 2026-10-02)

- Spec version is v1.19. `m.login.password` is still part of the spec, and
  matrix.org has used the Matrix Authentication Service (MAS) since
  2025-04-07, with a compatibility layer for password login. New accounts on
  matrix.org are registered in a browser. Next-gen OAuth discovery is
  `GET /_matrix/client/v1/auth_metadata`.
  Sources: <https://matrix.org/blog/2025/04/matrix-auth-service/>,
  <https://matrix.org/blog/2025/01/06/authentication-changes/>.
- Send-to-device (`PUT /_matrix/client/v3/sendToDevice/{type}/{txnId}`):
  - the server stores pending messages until the target device syncs;
  - it deletes them once the client syncs again with the `next_batch` token;
  - delivery is in arrival order, with about 100 messages per `/sync`
    response;
  - clients ignore types they do not understand.
  Source: matrix-spec `modules/send_to_device.md`.
- Events are limited to 64 KiB, so carrier frames are chunked to 40 KiB of
  payload.
- Rate limiting: HTTP 429 `M_LIMIT_EXCEEDED`, with a `Retry-After` header
  (`retry_after_ms` is deprecated).
- Media: upload is `/_matrix/media/v3/upload`; download needs auth at
  `/_matrix/client/v1/media/download`. Not used by T1a.

## T1a — Matrix as a Conest carrier

- **Account:** the user signs in to any homeserver with a username and
  password. OAuth (MAS) login comes later, with matrix-rust-sdk in T1b.
  - Conest asks for its own Matrix device ("Conest"), so its traffic never
    reaches the user's other Matrix clients.
  - The access token, device id and sync token are kept in the encrypted
    vault.
- **Addressing:** each device advertises `{userId, deviceId}` as its Matrix
  address in the authenticated contact exchange. Contacts pin it the way they
  pin an Iroh endpoint. Bootstrap pairing over Matrix alone is out of scope:
  a Conest invite is still needed.
- **Frames:** type `dev.conest.carrier.v1`, content
  `{v:1, id, i, n, d}`, where `d` is a base64 chunk of the sealed envelope.
  - The sealed envelope is ChaCha20-Poly1305 with a key derived from the
    static pairwise key (`conest.matrix.carrier.v1`), so the homeserver sees
    only Matrix accounts, timing and sizes. Content inside is already
    end-to-end encrypted, forward-secret when both sides have the ratchet.
  - Envelopes up to 256 KiB, chunks of 40 KiB; larger envelopes use other
    routes.
  - The receiver reassembles per (sender, id), with bounded buffers and a
    10-minute expiry, then authenticates the sender through the seal.
- **Routing:** new `TransportKind.matrix`, a store-and-forward path in the
  transport registry. It comes after Iroh and before Conest relays, under the
  usual per-contact policies; it is visible and opt-in.
- **Receiving:** a `/sync` long-poll that filters out rooms, presence and
  account data. Sync tokens are persisted lazily: a lost token only redelivers
  unacknowledged messages, which deduplication absorbs. It backs off on
  errors and honours `Retry-After`.
- **Out of scope for T1a:** files beyond the 256 KiB envelope cap (they stay
  on LAN/Iroh), pairing over Matrix alone, group-only peers (their Matrix
  addresses would come through group profiles later), and push
  notifications.

## Independent review fixes (2026-10-03)

A separate review found no confidentiality break. It found eleven
delivery, availability and denial-of-service issues, all fixed:

- Matrix syncs (and so acknowledges) only while Online is on and the
  Matrix policy allows it. The address is advertised only to contacts
  allowed to use Matrix, and re-advertised when a policy changes.
- Registry attempts over Matrix get 60 s, not the 4 s default.
- An address only moves or clears through an exchange newer than the one
  that set it (`matrixAddressAt`).
- A sync batch is committed only if the adapter is still on the same
  generation. Matrix stops before inbound listeners are cancelled.
- File chunks never use Matrix.
- Frames are buffered only from Matrix users a contact pins, with at most
  8 partial envelopes per sender.
- The vault is saved only after batches that had events.
- Settings shows the sign-in state from the vault.
- Credentials go to HTTPS homeservers only (loopback excepted).
- Sign-out takes Matrix out of the registry.
- Ratchet side effects: a bundle is accepted when the sender's capabilities
  are unknown, but not after an explicit withdrawal. Offers are also sent
  when capabilities are unknown, and back off from 10 s to 10 min.

Not done: noticing a dead Matrix device (sends to a deleted device still
succeed until a newer contact exchange arrives).

## Testing

- **Local and CI:** an in-process fake homeserver implements the subset
  (login, whoami, sendToDevice, sync with `next_batch` acknowledgement, 429
  injection).
- **CI only (passing since run 37114051617):** a real Synapse in a container. Two accounts exchange carrier
  frames through the Dart client, which checks compatibility with a real
  server.
- **Opt-in live:** matrix.org with test accounts, to measure rate limits, if
  the user provides accounts.
- **Physical/GUI:** the sign-in screen, sync in the background on Android, two
  devices delivering through Matrix with LAN and Iroh off.

## Milestone plan (M12)

- **Q1:** Dart Client-Server client, carrier framing, fake homeserver and unit
  tests.
- **Half:** the transport adapter, vault account record, Matrix address in
  the contact exchange, controller wiring and tests. Then a debug run.
- **Complete:** settings sign-in UI, a CI Synapse job, and docs. Then a
  nightly.

## T1b — Conest as a Matrix client (outline)

- matrix-rust-sdk behind the native FFI: OAuth/MAS login, Olm/Megolm E2EE,
  sync, rooms. Its Apache-2.0 licence fits, and it shares vodozemac with
  Conest. Avoid the AGPL Dart SDK.
- Matrix rooms become their own conversation kind. A Conest contact with a
  linked Matrix ID falls back to a plain Matrix DM when every Conest route
  fails (confirmed by the user, 2026-10-02).
- Open questions: device verification UX, key backup, and how fallback
  messages show up on the Conest side once Conest routes return.
