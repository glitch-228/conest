# Conest Signature Redesign — Roadmap

Source: Claude Design handoff bundle (`claude.ai/design`) — Conest.html + imports
(themes/seals/widgets/shell/screens/decorations.jsx) plus 3 chat transcripts.

## Scope (agreed)

Implement the **Signature** theme family only — `Signature · Dark`, `Signature ·
Light`, `Signature · Black (OLED)` — but with the full structural richness
(shells, home layouts, bespoke widgets). The 5 "world" themes (Cyberpunk,
Resistance, Concrete Jungle, Sci-Fi, standalone Dark) and their per-theme
decoration variants are **out of scope** for now.

All work is a **visual reskin — 100% of existing functionality is preserved.**

### Decisions
- **Fonts:** bundle OFL TTFs in `assets/fonts/` (Space Grotesk 400–700,
  JetBrains Mono 400–600). No `google_fonts` runtime fetch — offline/deterministic
  fits a privacy/security app. (See [[flutter-sdk-local-install]] for the SDK used.)
- **Default theme:** keep `System` default (auto Light/Dark) rendered in Signature;
  existing saved Light/Dark/Adaptive choices preserved; **Black (OLED)** is opt-in.
- **Decoration overlay:** subtle by default, with a Decoration intensity control in
  Settings (clean ↔ full), matching the prototype's tweak.

## Design anchors
- Mint `#0EFF9A`, Pink `#FF0E73` (Light darkens to `#00B86E` / `#E60068` for AA).
- Type: Space Grotesk (display/body) + JetBrains Mono (labels/chips/receipts).
- Geometry: radii **10 / 4 / 18**.
- Surface tiers: bg · panel · panel2 · panel3 · border · borderStrong.
- Brightness modes: Dark `#0E1116` · Light `#F4F2EC` · Black `#000`.

## Phases (each its own reviewable PR)

1. **Foundation** *(done)* — Signature tokens (Dark/Light/Black) + bundled fonts +
   10/4/18 geometry applied globally via `ConestPalette.themeData()`; the reusable
   primitives (`SealAvatar` in `lib/src/ui/seal_avatar.dart`; `TrustChip`,
   `Sparkline`, `MonoSectionLabel`, `StatusStrip`, `RouteBadge` in
   `lib/src/ui/signature_widgets.dart`; `SignatureDecoration` in
   `lib/src/ui/signature_decoration.dart`); identity + contact seal avatars; node
   `StatusStrip` atop the sidebar; decoration overlay behind the home shell +
   intensity slider in Settings; Black(OLED) mode in the theme picker. No screen
   logic touched. Verified: `flutter analyze` clean, theme tests + full suite green
   (one pre-existing load-flake unrelated), `flutter build linux` succeeds, app
   renders Signature·Dark correctly.
   - `signature_widgets.dart`'s `TrustChip`/`Sparkline`/`MonoSectionLabel`/
     `RouteBadge` are built + analyzer-clean but only `StatusStrip` is wired so far;
     the rest are the Phase-2 toolkit.
2. **Screen polish** *(done)* — chat bubbles now use the mint→teal gradient
   self-bubble + glow + mono receipts (DM, group, album); inbound bubbles get a
   hairline border. Composer inherits the Signature input/button theme (no change
   needed). Settings sections use `// SECTION` mono headers. Contact rows show an
   e2ee `TrustChip` + mono safety number. Invite QR gets the `_SignatureQrFrame`
   (corner brackets + rotated `CONEST · ci5 · YEAR` stamp). Onboarding gains the
   `◢ SECURE TEXT EXCHANGE` mono wordmark. Verified: analyze clean, 207/207 tests,
   `flutter build linux` succeeds.
   - Deferred: the structural SCAN/PASTE/CODEPHRASE *tab* refactor of AddContact
     (behavior-adjacent; the dialog already adopts the Signature theme globally).
3. **Bespoke widgets** on real data *(done)* — all in `lib/src/ui/signature_panels.dart`:
   `CodephraseRing` (invite, driven by `currentPairingCodeSnapshotForPayload` +
   `pairingCodeWindow`), `RouteInspector` (chat header toggle, LAN/relay paths from
   `contact.routeHints` + `routeHealthFor`), relay health dashboard `RelayStat` strip
   + `RelayHealthRow` w/ `Sparkline` from `relayHealthScores` (live via
   `ListenableBuilder`), `TrustMap` (group details fanout, mint = paired contact).
   Also: animated seal + mono route line added to the chat header. Verified: analyze
   clean, 206/207 tests (1 known load-flake), `flutter build linux` succeeds.
4. **Home layouts** *(done)* — `ConestHomeLayout` {signalCards, stationFeed, classic}
   persisted in `conest_theme.json` (default signalCards), selectable from a
   SegmentedButton in Settings → Appearance, threaded to `_Sidebar`. Signal Cards =
   the existing rich tiles; Classic = compact one-line rows (`_buildClassicRows`);
   Station Feed = newest-first activity log of the latest message per peer with a
   time gutter + seal + SENT/RECV mono tag (`_buildStationFeed`). Verified: analyze
   clean, 208/208 tests (added home-layout persistence test). Also fixed a Phase-3
   regression — the group-details TrustMap was pushing the role rows out of the
   dialog viewport; it now renders below the member list.
5. **Phone shells** *(done)* — `ConestShell` {signature, garrison, courier} persisted
   in `conest_theme.json`, selectable from a SegmentedButton in Settings → Appearance
   (Home layout is gated to the Signature shell). `_CourierHome` = a Telegram-shaped
   unified conversation list (contacts + groups + LAN lobby, recency-sorted, seal rows
   + FAB). `_GarrisonHome` = a Discord-shaped rail of cells (Home/DMs + one per group)
   with a content column (DM list, or group header + members + open-chat). All three
   shells render in the home left column and reuse the shared chat panels via the
   extracted `_selectHomeContact/Group/LanLobby` handlers. Verified: analyze clean,
   208/209 tests (1 known load-flake), `flutter build linux` succeeds.

## Status: all 5 phases complete. The Signature redesign is fully implemented.

## Key integration facts
- Every screen reads `ConestPalette` threaded as a `palette` arg; `MaterialApp`
  uses `palette.themeData()`. Extending the palette in place propagates app-wide
  with no call-site churn — the chosen low-risk seam.
- `ConestThemeController` (`lib/src/conest_theme.dart`) persists the mode in
  `conest_theme.json`; gains a `decorationIntensity` field in Phase 1.
