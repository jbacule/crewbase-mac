# Design

The visual reference for Crewbase for Mac is a private design canvas:
https://claude.ai/artifact/MMwLrW5rm2Gspm24cu9P53

## Brand

Apply the brand everywhere the product shows itself: the sidebar rail logo (the mark at 28pt), the app icon, the menu bar icon (`menubar-template.svg` as a template image), the screen-edge dock, the About window, empty states (mark at 40–56pt in muted opacity), onboarding and the README. Use the light-text lockup on dark surfaces and the dark-text lockup on light ones. Never draw the old placeholder (single tile with two dots).

The canvas's "Brand" board shows everything below.

### Logo

The mark is two rounded tiles: a teal front tile with two ink eyes, and a deeper teal tile peeking out behind it with its own small eyes, so the mark reads as a small crew rather than one bot. A thin gap separates the tiles, so the mark works on any background.

| File | Use |
|---|---|
| [`brand/logo-mark.svg`](brand/logo-mark.svg) | The mark alone (in-app logo, avatars of the app itself, docs) |
| [`brand/logo-horizontal.svg`](brand/logo-horizontal.svg) | Mark + "Crewbase" wordmark in light text (`#E8EAED`), for dark backgrounds: the app, the About window in dark mode. The wordmark is live text in SF Pro / Inter 700 at −0.03em tracking; outline it before using it outside the Mac. |
| [`brand/logo-horizontal-dark-text.svg`](brand/logo-horizontal-dark-text.svg) | Same lockup with dark text (`#1F2328`), for light backgrounds: README, website, documents, light-mode About window. |
| [`brand/app-icon-1024.svg`](brand/app-icon-1024.svg) | macOS app icon source on the 1024 grid (824 body, 100 margin). Phase 9 renders it into the `AppIcon` asset set (16–1024 at 1x and 2x). |
| [`brand/app-icon-fullbleed-1024.svg`](brand/app-icon-fullbleed-1024.svg) | The same icon as full-bleed square art (tile color to the edges, no corners or margin) for the Icon Composer icon `App/Resources/AppIcon.icon`, which macOS 26 and later mask and render with the glass edge. |
| [`brand/menubar-template.svg`](brand/menubar-template.svg) | One-color template image for the `MenuBarExtra` (18 pt; macOS tints it). Phase 4 may use it before Phase 9. |

Wordmark: "Crewbase", weight 700, tracking −0.03em, Text color on dark (`#E8EAED`), `#1F2328` on light.

### Palette

The full token set is in Tokens below. Additions:

| Set | Values |
|---|---|
| Accent family | Accent `#2DD4BF`, Accent Light `#5EEAD4` (hover), Accent Deep `#14B8A6` (the mark's back tile only), Ink `#052E2A` (text and eyes on accent) |
| Agent and space colors | `#2DD4BF` `#60A5FA` `#A78BFA` `#F472B6` `#FB923C` `#FBBF24` `#34D399` `#F87171` (shown at 15% fill with a 40% border on avatars) |
| Light mode | Ground `#F7F7F6`, Card `#FFFFFF`, Line `#E4E4E1`, Text `#1F2328`, Muted `#5E6670`, same accent |

Labels on colored surfaces use Ink `#0E1012` on light colors and Text `#E8EAED` on dark ones, so they keep at least 4.5:1 contrast.

### Type Scale

SF Pro in the app (Inter as the canvas stand-in).

| Role | Size / Weight |
|---|---|
| Display | 34 / 700, tracking −0.02em |
| Title | 22 / 650 |
| Section | 15 / 650 |
| Body | 14 / 400 |
| Small | 12.5 / 400 |
| Label | 12 / 600, uppercase, tracking 0.06em |

### Usage Rules

- Clear space around the mark: a quarter of the mark's height on every side.
- Minimum size 16 px; below 24 px drop the back tile's small eyes (the menu bar template already omits them as cut-outs only).
- Never recolor the eyes: always Ink `#052E2A`, or cut out in the one-color mark.
- Never place the teal tile on a teal or busy background; use the dark app icon tile or a neutral surface.
- Don't stretch, rotate, outline, or add gradients or shadows to the mark.
- The one-color mark is for templates, print and the menu bar.

| Screen | What It Shows |
|---|---|
| Agents and Chat | Sidebar rail with account usage rings and hover popover, space switcher and agents grouped by client space, streaming chat with steps, agent settings inspector |
| Screen-Edge Dock | Collapsed edge tab with pinned agents, expanded quick chat |
| Tasks | Task box and Needs You / Working / Waiting / Done groups |
| Schedule | Month calendar with routine runs and handwritten notes |
| Workflows | Node canvas, connectors with Yes/No branches, inspector, approval |
| Usage | Total cost, daily chart, totals, breakdown table |
| Marketplace | Apps grouped by category with Connect / Disconnect |
| Settings › Providers | Accounts with usage bars, pooling, runtime, models, Test Connection |
| Client Space Settings | Client brief, shared memories, default accounts, per-space app connections, folder, archive |

## Tokens

| Token | Value |
|---|---|
| Ground | `#0E1012` |
| Rail and title bar | `#0A0B0D` |
| Pane | `#14171A` |
| Card | `#1C2025` |
| Card raised | `#22272D` |
| Line | `#262B31` |
| Line strong | `#323840` |
| Text | `#E8EAED` |
| Muted text | `#9AA3AD` |
| Faint text | `#7D8590` |
| Accent | `#2DD4BF` (ink on accent `#052E2A`) |
| User bubble | `#1F3B37`, border `#2B524C` |
| Working | `#FBBF24` |
| Waiting / approval | `#FB923C` |
| Error | `#F87171` |
| Success | `#34D399` |

Radii: cards 12, bubbles 16 (5 on the tail corner), buttons 8–9, avatars about 28% of size.
Type: SF Pro (system font) in the app; the canvas uses Inter as a stand-in. Routine notes use a handwritten accent font (Bradley Hand or Marker Felt on macOS).
Icons: SF Symbols in the app.

The app should follow the system light/dark setting; the canvas shows dark mode. Light mode uses the same accent with neutral light surfaces.

## Components

Every control uses these custom styles. Do not ship default SwiftUI or AppKit control chrome (bezeled buttons, system pickers, system toggles, system segmented controls, focus rings) anywhere in the app. Shared styles live in `App/DesignSystem/`; screens use them instead of styling controls one by one.

| Component | Spec |
|---|---|
| Primary button | Fill accent `#2DD4BF`, text `#052E2A`, weight 600, radius 9, height 34 (small 30), horizontal padding 14 (small 11). Hover slightly lighter (`#5EEAD4`), pressed 90% opacity, disabled 45% opacity. |
| Secondary button | Fill `#22272D`, 1px border `#323840`, text `#E8EAED`, weight 550. Hover fill `#2A3037`. |
| Ghost button | Transparent fill, 1px border `#323840`. Selected/on state fill `#22272D`. |
| Danger button | Ghost button with text `#F87171`. Destructive actions always confirm first. |
| Icon button | 32×32, radius 8, icon `#9AA3AD`. Hover/on: fill `#22272D`, icon `#E8EAED`. Always has an accessibility label. |
| Send button | 34×34 circle, accent fill, arrow icon in ink. While running it turns into Stop: light fill `#E8EAED` with a dark square. |
| Text field | Fill `#1C2025`, 1px border `#323840`, radius 9, padding 8×11, text 14. Focus: border accent, no system focus ring. Placeholder `#7D8590`. |
| Text editor | Same as text field, min height 40, grows with content up to a max. |
| Search field | Text field with a leading magnifier icon, height 34, border `#262B31`. |
| Select / dropdown | A field-styled pill (text field look, height 34) with the value and a chevron on the right. Opens a custom popover menu, never the system `Picker` menu. |
| Menu / popover | Fill `#181B1F`, 1px border `#323840`, radius 11, padding 6, shadow 0 12 40 black 50%. Rows: padding 7×9, radius 7, hover `#22272D`, selected row shows a check. Group labels 11pt uppercase `#5D656E`. Separators 1px `#262B31`. |
| Toggle | Track 38×22 radius 11: off `#323840`, on accent. Knob 16pt white, 3pt inset, animates. |
| Segmented control | Container fill `#1C2025`, 1px border `#262B31`, radius 9, padding 2. Active segment fill `#22272D` radius 7, text `#E8EAED`; inactive text `#9AA3AD`. |
| Card | Fill `#1C2025`, 1px border `#262B31`, radius 12. |
| Settings row | Inside a card: padding 12×16, title 14 weight 550, subtitle 12.5 muted, trailing control; rows separated by 1px `#262B31`. |
| Section label | 12pt, weight 600, uppercase, tracking 0.06em, `#9AA3AD` (11.5pt `#5D656E` inside narrow panels). |
| Sheet / dialog | Panel `#181B1F`, border `#323840`, radius 16; header title 16 weight 650 with a close icon button; footer row with buttons right-aligned and a separator above. Dimmed backdrop 60% black. |
| Chip | Fill `#22272D`, 1px border `#323840`, radius 7, padding 2×8, text 12. |
| Pill badge | Radius 10, padding 2×8, 11pt weight 600: success (`#34D399` text on 15% fill), neutral (muted on `#22272D`). |
| Status dot | 9pt circle: teal = needs you/done, amber `#FBBF24` pulsing = working, orange `#FB923C` = waiting, red `#F87171` = error, `#3A424B` = idle. |
| Avatar | Rounded square, radius about 28% of size, fill = agent color at 15%, 1px border = agent color at 40%, emoji or initial centered. |
| Chat bubbles | User: fill `#1F3B37`, border `#2B524C`, radius 16 with a 5pt bottom-right corner. Agent: fill `#1C2025`, border `#262B31`, radius 16 with a 5pt bottom-left corner. |
| Sidebar rail | 60pt wide, under the 38pt title strip (window buttons and the area name, fill `#0A0B0D`, bottom border `#262B31`), fill `#0A0B0D`, buttons 40×40 radius 10; active: fill accent at 12%, icon accent. |

Motion: 150 ms ease for hover and toggles; respect Reduce Motion. Light mode: same structure with neutral light surfaces (ground `#F7F7F6`, card `#FFFFFF`, line `#E4E4E1`, text `#1F2328`, muted `#5E6670`) and the same accent; dark mode is the reference.
