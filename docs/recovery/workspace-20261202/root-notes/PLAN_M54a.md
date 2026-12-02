# M54a: USB and wire, plus I1 (Iroh without internet)

Read `PLAN_AGENTS.md` in full before anything else. It holds the shared rules: Lanes, Design note first, Known pitfalls, Strict fakes, and "Transports and networks follow one design".

- **Worktree:** `.worktrees/agent-m54a`
- **Branch:** `agent/m54a-usb-wire`
- **Base:** `integration/g7-g8` (f389855). It becomes `feature/matrix-client` once its gate passes; merge it into your branch when the main session says so.
- **Lanes:**
  - **Careful:** discovery, the LAN transport, Iroh dial hints, any new link or wire format, and capabilities.
  - **Fast:** the settings page and its texts. These may go to `canary` separately once the core is merged.
- **Start with the design note** in this file. It covers the approach, the invariants checked against Known pitfalls 1–20, the failure cases, and the tests with their strict fakes. Then stop and report. Implement only after the design review passes.
- **Background (read only):** the maintainer's plan `<private-plans>/plans/velvet-seeking-walrus.md`. The relevant sections are:
  - "M54a. USB and wire (first of M54)" under "Update 2026-11-01";
  - "I1. Iroh over LAN and direct cables with no internet" under "Update 2026-11-04".

## Goal

Two of the user's own devices, or two contacts' devices, talk at full speed over a cable, with no router and no internet:
- **messages, files and calls**;
- **cables:** a direct Ethernet cable between PCs, USB tethering between a phone and a PC, and later a USB data link without tethering;
- **paths:** both our LAN transport and Iroh work over the cable.

## Phases (the design note may refine them)

1. **P1: link-local LAN and USB tethering, with I1** (careful lane):
   - **Discovery and the LAN transport on link-local interfaces:**
     - addresses on 169.254/16 and on IPv6 fe80::/10 (with the zone or scope id) are included;
     - this works with no DHCP and no default route.
   - **Tethering:** Android USB tethering (rndis, ncm or usb interfaces) is treated as a LAN.
   - **I1:** Iroh dials carry fresh addresses learned from our LAN beacon and route updates:
     - link-local addresses included;
     - newest first, at most 8;
     - refreshed on network changes.
   - **No mDNS by default.** `iroh-mdns-address-lookup` broadcasts the stable endpoint id, which can be used to track the device.
2. **P2: Android Open Accessory (AOA)** for phone↔PC without tethering:
   - **Phone side:** `UsbAccessory` in Kotlin, which needs no root.
   - **PC side:** libusb through the Rust `rusb` crate in `conest_native`. Check the licence fit with MPL-2.0 and dynamic linking. Note the Windows driver question (WinUSB).
   - **Framing:** reuse `lib/src/radio/byte_link.dart`.
   - **Feasibility first:** if the Windows driver story is too heavy, the design note proposes Linux-only first, or deferring P2. Say so plainly.
3. **P3: USB serial byte link (CDC-ACM)**, using the same framing. Its value is lower (PC↔PC serial adapters, a phone over OTG to a serial device). The note may defer it.

## Today (facts to verify, not trust)

**LAN discovery** (`lib/src/local_relay_node.dart`):
- `discoverLanAddresses()` (~1080) collects IPv4 only.
- `isLanDiscoveryAddress` (~1144) accepts 10/8, 192.168/16, 172.16/12 and 169.254/16.
- `isIgnoredLanInterfaceName` (~1106) drops virtual and VPN interfaces. Check whether the tethering interface names on Linux, Windows and Android pass that filter.
- IPv6 link-local is not collected at all.

**Invite address ranking** (`messenger_controller.dart` ~33490, `_lanInviteAddressPriority`): 169.254 is ranked last.

**Iroh dial hints:**
- `_transportPeerForContact` (`messenger_controller.dart` ~30981) passes only `contact.directInternetRouteHints` with protocol udp. These are the Iroh-advertised direct addresses, which go stale offline or after DHCP changes.
- LAN route hints (`lanRouteHints`, models.dart ~2374) are not used for Iroh.
- `api.rs` `send_to_with_hints` (~203–240) takes up to 8 addresses.
- `iroh_ffi_bridge.dart` ~223.

**Without internet, Iroh has no relay and no discovery,** so hints are its only way in.

## Must follow

- **"Transports and networks follow one design"** (PLAN_AGENTS.md), including its own settings page (M59 spec). For P1 this is a "Cable and USB" page that:
  - lists detected wired links and their state;
  - offers "Open tethering settings" on Android (apps cannot turn tethering on);
  - gives short help text.
- **Censored-network gate:** not applicable, since these are local links. Say so in the note.
- **Group parity:** groups use the cable path to members on the cable.
- **Own-device sharing modes:** say what applies.
- **Performance is a release rule:**
  - native data path for files;
  - no polling where interface-change events exist, with a bounded fallback only where the OS has none;
  - measure throughput over a real cable in the lab later.
- **Rust:** builds and tests run only in CI (`rust-tests.yml`). Add a Rust test where two endpoints with relays disabled connect by provided direct and link-local addresses.
- **Strict fakes:**
  - a fake interface list, for link-local only, IPv6 with zone, tethering names, and changes;
  - a fake Iroh bridge that records the hints;
  - each new behaviour sabotage-checked.

## Lab (later, by the main session)

- **Phone 1 ↔ Linux over USB tethering**, with Wi-Fi off on the phone and the internet blocked: messages, a 100 MB file, and a call, over LAN and over Iroh.
- **Linux ↔ Windows over a direct Ethernet cable,** if available. Otherwise link-local on a switch with DHCP off.

## Design note

(to be written by the agent)

## Handoff

(to be written by the agent)

## Progress log

(to be written by the agent)
