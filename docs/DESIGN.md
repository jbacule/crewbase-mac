# Design

The visual reference for Crewbase for Mac is a private design canvas:
https://claude.ai/artifact/MMwLrW5rm2Gspm24cu9P53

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
