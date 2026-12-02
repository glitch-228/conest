# No-account transports for censored regions (research, 2026-10-04)

The user asked about networks like Matrix or Iroh that need no account, or
only a minimal one, can carry Conest envelopes, and have relays reachable
from China, Iran, Russia and similar places. The user decided against
Matrix carrier accounts or guest access "for now".

## How censorship works now

- **"Filtered but online"** (most of the time): DPI, SNI and TLS
  fingerprinting, IP lists.
  - Russia throttles Cloudflare, Hetzner, DigitalOcean and OVH to about
    16 KB per connection (since June 2025).
  - Russia blocked WhatsApp in February 2026 and is throttling Telegram.
  - Matrix is blocked in Russia (matrix.org registration is blocked for
    Russian IPs), and so is SimpleX (its default servers).
  - Session is blocked in China, Russia and Iran.
- **Whitelist mode** (shutdowns): only allowlisted services work.
  - Iran, January 2026: Google, Gmail, Outlook, Meet, GitHub, the app
    stores and ChatGPT were reachable.
  - Russia's mobile shutdowns keep a "socially significant" list: VK, Max,
    government sites, marketplaces.
  - In this mode no peer-to-peer or relay network works. Only these keep
    working:
    - traffic riding an allowlisted service (for example email through
      Gmail or Outlook);
    - offline mesh (Bluetooth or Wi-Fi Direct: Bitchat and Noghteha had
      72k downloads in 3 days);
    - satellite (Starlink, jammed in Iran).

## Candidates

| Network | Account | Censored regions | Fit for Conest |
| --- | --- | --- | --- |
| Tor onion services (Arti) + bridges | none | Iran: Snowflake is the most used tool, Conjure is new. Russia: WebTunnel, most listed in June 2025, now handed out through Telegram. China: hard (Snowflake proxies detected; private obfs4 or meek-azure, slow) | Best; already T2. Pluggable transports are external binaries (`tor-ptmgr`); Snowflake is in Go |
| Nostr relays | none (keypair) | No blocking data found. Thousands of relays on wss/443, but many sit behind Cloudflare (throttled in Russia) | Cheapest to add: sealed ephemeral or gift-wrapped events, the same design as the Matrix carrier. Works over Tor too |
| Email / chatmail (Delta Chat slot) | chatmail: instant random address, no personal data; or the user's own Gmail/Outlook | chatmail blocked in Russia in June 2026 by client TLS fingerprint (fixed in Delta Chat 2.56); port 443 ALPN multiplexing. Gmail/Outlook were allowlisted in Iran's shutdown | Strong for whitelist mode; reserved `TransportKind.deltaChat` |
| Psiphon (tunnel-core, Go) + Conduit volunteers | none | Psiphon blocked in Iran before the shutdown, but Conduit volunteers carried 40k+ Iranians during it | A tunnel for other routes, not a message store. Needs a Psiphon partnership |
| Waku / Logos | none | No data; libp2p fingerprintable | Heavy (go-waku/nwaku FFI); network run by the Status/Logos fleet |
| SimpleX SMP | none at all | Default servers blocked in Russia | Ideal protocol, but Haskell-only; self-hosted servers only |
| Session network | none | Blocked in China, Russia, Iran | Not meant for third-party use |
| Reticulum / Yggdrasil / I2P | none | Few public nodes, easy to list | Reticulum suits local or LoRa mesh |
| Bluetooth / Wi-Fi Direct mesh | none | Works in total shutdowns | Separate milestone (Conest has LAN only) |

## Recommendation

1. **Tor carrier with bridges** (T2): Snowflake, WebTunnel, Conjure.
2. **Nostr carrier**: no account, cheap to build, complements Iroh and Tor.
3. **Email/chatmail carrier**: survives whitelist shutdowns through
   allowlisted mail providers.
4. **Later**: Bluetooth/Wi-Fi Direct mesh for full shutdowns; Psiphon only
   with a partnership.
