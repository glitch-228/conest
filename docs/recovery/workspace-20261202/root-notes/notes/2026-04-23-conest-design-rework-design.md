# Conest design rework

Date: 2026-04-23
Branch: `design-rework`
Status: Approved for planning

## Goal

Refactor Conest’s GUI design and visual flows so the app feels professional, user-friendly, stylish, and creative without breaking any existing functionality.

The redesign should produce a balanced Telegram/Discord hybrid feel, using a bold neon-cyber direction anchored by mint and pink accents. It must work well on both phone and desktop form factors and add persistent theme controls in settings.

## Product direction

Conest should remain a direct secure messenger, not become a community/server-style product. The redesign should therefore borrow:

- **Telegram qualities:** clean messaging-first structure, clarity, usability, restrained flow design
- **Discord qualities:** deeper panel separation, richer dark surfaces, stronger status styling, more visual atmosphere

The chosen design direction is a **balanced Telegram/Discord hybrid**.

## Visual direction

### Core personality

The approved visual direction is **full neon cyber** with strong discipline around readability.

The app should feel:

- secure
- modern
- distinctive
- premium
- intentionally cross-platform

It must not feel noisy, messy, or gimmicky.

### Color system

The color system should be built around these branded anchors:

- **Mint primary:** `#0EFF9A`
- **Pink secondary/emphasis:** `#FF0E73`

These should be supported by deep graphite/dark surfaces for dark mode and cleaner neutral surfaces for light mode.

#### Usage rules

- Mint is the primary action, status, and positive-signal color.
- Pink is the secondary emphasis, alert, or high-energy accent.
- Neon colors should be concentrated at meaningful focal points rather than spread everywhere.
- Readability and contrast take priority over expressive color usage.
- Color must never be the only carrier of meaning.

## Platform strategy

This redesign is explicitly for **phone and desktop** versions of the app.

### Shared principle

Use one design system with two form-factor expressions:

- same product identity
- same behavioral model
- same theme system
- same component language
- different layout expression for narrow and wide screens

### Desktop/tablet

Desktop and wider layouts should feel like a messaging workspace:

- left rail/panel for identity, quick actions, and contacts
- dominant main chat pane
- secondary details shown contextually rather than permanently overloading the layout

### Phone

Phone layouts should feel intentionally mobile rather than like compressed desktop UI:

- compact but strong top bars
- clearer section hierarchy
- safer spacing for touch and bottom edges
- dialogs/sheets for secondary actions where appropriate
- chat remains central

## App shell design

### Primary layout direction

The home screen should follow a **messaging-first shell**.

For wide layouts:

- default to **two primary columns**, not a permanent three-column dashboard
- left side contains identity card, key actions, LAN lobby entry, and contacts
- right side contains the active conversation view
- deeper details appear contextually in dialogs, sheets, or overlays rather than taking permanent width by default

For narrow layouts:

- preserve the existing single-panel flow
- improve spacing, headers, section separation, and hierarchy
- keep functionality intact while making the experience feel more deliberate and polished

### Structural inspiration

- Telegram contributes clarity and messaging focus
- Discord contributes depth, panel layering, and presence/status richness

## Component redesign

### Sidebar / navigation panel

Keep all current functions, but redesign the visual structure.

The sidebar should:

- present identity in a more polished card
- improve spacing and hierarchy for quick actions
- make contacts easier to scan
- use stronger unread indicators and presence styling
- feel layered and premium without becoming heavy

### Chat header

The chat header should:

- keep contact identity and reachability visible
- preserve key actions
- reduce visual noise
- improve grouping and scanability

### Message list

Message behavior must remain unchanged.

The redesign may change presentation only:

- more refined bubble shapes
- clearer spacing rhythm
- better distinction between inbound and outbound messages
- more legible timestamps and state indicators
- cleaner treatment of unread emphasis

Existing send/edit/cancel/delete/read behavior must remain intact.

### Composer

The composer should feel more anchored and intentional, similar to a modern polished messenger.

It should:

- retain current functionality
- improve clarity of the input surface
- better separate primary action from secondary affordances
- work comfortably on desktop and touch screens

### Settings

Settings should be visually reorganized into clearer sections/cards.

The theme control belongs in the personal/preferences area, not mixed into relay/network controls.

## Theme architecture

### Theme modes

The redesigned app should support these user-selectable modes:

- **System**
- **Light**
- **Dark**
- **Adaptive**

### Adaptive mode

Adaptive mode is optional and should not be platform-exclusive.

It should:

- use platform or environment-derived dynamic colors when available
- support Android Monet-style dynamic colors where available
- support desktop/system/wallpaper-derived accent sources where available
- fall back safely when dynamic extraction is unavailable

### Fallback behavior

If dynamic colors are unavailable or fail, Adaptive mode should fall back to a Conest-branded palette derived from the mint/pink identity.

### Theme token model

Replace the current single hardcoded palette with a token-based system that can resolve theme variants from one shared semantic model.

The semantic model should cover at least:

- backgrounds
- elevated surfaces
- borders/strokes
- primary text
- secondary/muted text
- accent colors
- success/status colors
- destructive/emphasis colors
- message bubble colors
- selection/unread/highlight states

### Flutter integration

`MaterialApp` should derive `ThemeData` from the active theme mode and resolved palette rather than a hardcoded light-only palette.

Widgets may still consume a palette/theme object, but it must come from the active theme resolver.

### Persistence

The selected theme mode must persist across app restarts.

## Functional boundaries

This redesign must not alter the meaning, triggers, or product logic of existing features.

The following behaviors must remain intact:

- onboarding and identity creation
- contact pairing
- QR scanning flow
- LAN lobby behavior
- relay configuration and connectivity
- sending messages
- editing messages
- canceling messages
- deleting messages
- read receipts and delivery states
- updater flows
- vault and storage behavior

This is a presentation, theming, and structure refinement — not a transport or messaging logic rewrite.

## Refactor boundaries

`lib/main.dart` is currently very large. Some extraction is justified if it directly supports the redesign.

Allowed targeted extraction includes:

- theme definitions
- theme resolution logic
- particularly oversized visual sections that are directly involved in the redesign

Avoid broad unrelated refactoring.

## Error and empty states

Error, empty, and validation states may be visually improved, but their meaning and triggers must stay the same.

This includes:

- onboarding validation
- relay errors
- offline/reachability states
- empty chats
- QR scan failures

## Accessibility and usability guardrails

The redesign must preserve or improve usability.

Required guardrails:

- maintain strong text contrast in light, dark, and adaptive modes
- do not rely on color alone for meaning
- preserve readable status indicators
- maintain adequate touch target sizes
- maintain clear keyboard/focus visibility where relevant
- avoid dense or cluttered layouts on phone screens
- avoid touch-hostile controls on mobile

## Verification requirements

The redesign must be validated visually and functionally across phone and desktop-oriented layouts.

Minimum verification coverage:

- onboarding flow
- opening an existing conversation
- sending a message
- editing a message
- canceling a message
- deleting a message
- opening settings
- switching theme modes
- QR flow
- LAN lobby access
- narrow-width layout check
- wide-width layout check

## Implementation principle

Make targeted, controlled redesign passes.

Do not rewrite product logic.
Do not break existing flows.
Do not add unrelated features.

The final result should feel substantially more polished and distinctive while remaining clearly recognizable as the same app with the same capabilities.