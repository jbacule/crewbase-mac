# Crewbase

Crewbase is a native macOS SwiftUI app (macOS 14+) for running a small crew of AI coding agents through the CLIs on the Mac (Claude Code, Codex; Gemini and OpenCode in text-only mode), organized in spaces, channels and threads. Crewbase Mobile is its iPhone and iPad companion (iOS 18+, bundle `app.crewbase.ios`). It reaches the Mac over the LAN (Bonjour `_crewbase._tcp`) or through an end-to-end encrypted Cloudflare relay (`relay/`, deployed at `crewbase-relay.jbacule.workers.dev`).

Product spec: `docs/PRD.md` (mobile is section 7.20, coding agents 7.18). Design and color tokens: `docs/DESIGN.md`. User-facing docs: `README.md`.

## Layout

| Path | What |
|---|---|
| `App/` | Mac app target `Crewbase` (bundle `app.crewbase.mac`). `AppModel.swift` plus feature models, `Views/`, `DesignSystem/` (`Theme`, controls), `Coding/`, `Workflows/`, `Rich/`, `ThisComputer/`, `Background/`, `Speech/` (`SpeechModel`: composer dictation, push to talk) |
| `App/Mobile/` | Mac side of mobile: `MobileBridge` (relay, pairing, sessions, snapshots), `MobileLANServer`, `MobileMapping`, `MobileState` |
| `App/Debug*.swift` | `#if DEBUG` launch-argument automation used for smoke tests (see Debug Harness) |
| `Mobile/` | iOS app target `CrewbaseMobile`: `CrewbaseMobileApp.swift`, `Store/MobileStore.swift`, `Views/` (own `Theme.swift`) |
| `Packages/CrewbaseCore` | Mac-only core: database (GRDB), providers, runs, scheduler, workflows, apps, tool server. XCTest suite |
| `Packages/CrewbaseSpeech` | On-device speech to text. Product `CrewbaseSpeech` (both apps and CrewbaseCore): `LiveDictation`, `AppleFileTranscriber`, `DictationText`, voice options, permissions; `SpeechAnalyzer` on macOS/iOS 26+, `SFSpeechRecognizer` (on-device only) before. Product `CrewbaseWhisper` (Mac only): Whisper models through WhisperKit 1.1.1, downloaded into `<data folder>/Speech Models`. Settings live in Settings › This Computer › Voice (`SpeechSettings` in CrewbaseCore). Tested in `CrewbaseCoreTests/SpeechTests.swift` |
| `Packages/CrewbaseMobileKit` | Shared by both apps: `Frames.swift` (`MFrame`, `MCommand`), `Models.swift`, `Pairing.swift`, `Secure.swift`, sockets. Swift Testing |
| `relay/` | Cloudflare Worker (plain JS, `src/index.js`) plus a Durable Object per room; `wrangler.toml` |
| `site/` | Website at `crewbase.jbacule.com`: Astro pages in `src/pages/`, version in `src/data/release.json` (also builds `/latest.json`), changelog in `src/data/changelog.json`, redirects in `public/_redirects`. Deployed as the Worker `crewbase-site`: static assets plus `worker/index.js`, which serves `/download/latest` and `/download/<version>` from the R2 bucket `crewbase-releases` |
| `scripts/` | `release.sh` (DMG), `publish-release.sh` (version bump, notarized DMG, tag, GitHub Release, R2 upload, site deploy; helper `release-data.py`), `make-icons.sh` (app icon from `docs/brand/`) |
| `Config/` | `Signing.xcconfig` (Mac, ad-hoc by default), `MobileSigning.xcconfig`, `Signing.local.xcconfig.example`. `Signing.local.xcconfig` is untracked |
| `project.yml` | XcodeGen spec. `Crewbase.xcodeproj` is generated and gitignored: never edit it, edit `project.yml` and regenerate |
| `reference/` | Reference material, not built |

## Commands

Run from the repo root unless a `cd` is shown.

```sh
# Generate the Xcode project (after cloning, adding files, or editing project.yml)
xcodegen generate -q

# Mac app, Debug → build/Build/Products/Debug/Crewbase Dev.app (Crewbase Dev, see docs/ENVIRONMENTS.md)
xcodebuild -project Crewbase.xcodeproj -scheme Crewbase -configuration Debug -derivedDataPath build build -quiet

# iOS app for the Simulator → build-ios/Build/Products/Debug-iphonesimulator/Crewbase Dev.app (app.crewbase.ios.dev)
# (the signing overrides are needed for the Simulator Keychain)
xcodebuild -project Crewbase.xcodeproj -scheme CrewbaseMobile -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build-ios \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build -quiet

# Tests
(cd Packages/CrewbaseCore && swift test)        # ~360 XCTest tests; read the "Executed N tests" line, the Swift Testing summary after it says 0
(cd Packages/CrewbaseMobileKit && swift test)
(cd Packages/CrewbaseCore && CREWBASE_SPEECH_LIVE=1 swift test --filter testAppleTranscriberLive)   # live on-device transcription of a `say` file
(cd Packages/CrewbaseCore && CREWBASE_WHISPER_LIVE=/tmp/whisper swift test --filter testWhisperLive)  # downloads Whisper Tiny (~75 MB) there first
git checkout -- Packages/CrewbaseCore/Package.resolved   # swift test rewrites it

# Relay integration tests (needs the local relay running: cd relay && npm run dev)
(cd Packages/CrewbaseMobileKit && CREWBASE_RELAY_URL=http://localhost:8787 swift test --filter Relay)

# Local relay on http://localhost:8787
(cd relay && npm install && npm run dev)

# Website: preview on http://localhost:8788, then build and deploy (Google OAuth Branding links /, /privacy/ and /terms/, keep them working)
(cd site && npm install && npm run build && npx wrangler dev --port 8788)
(cd site && npm run build && CLOUDFLARE_ACCOUNT_ID=021f71e88e1a2621cdd50892de519c20 npx wrangler deploy)

# Release DMG into dist/ (see the release-mac skill for installing it)
SKIP_NOTARIZE=1 scripts/release.sh

# Publish a release (see the release-mac skill); --dry-run publishes nothing
scripts/publish-release.sh --dry-run 0.2.0
```

`relay/package.json` has a `test` script pointing at `test/relay.test.mjs`, which doesn't exist yet; don't rely on `npm test`.

Skills in `.claude/skills/` cover the longer routines: `worktree-and-build`, `release-mac`, `relay-deploy`, `mobile-e2e`.

## Conventions

- **Swift 6, strict concurrency complete** (`project.yml`, both packages use tools 6.0). Models and views are `@MainActor`; values crossing actors are `Sendable`. Fix concurrency errors with isolation or real `Sendable` types; reach for `@unchecked Sendable` or `nonisolated(unsafe)` only when the type is locked internally, as the existing uses are.
- **Observation**: models use `@Observable`, not `ObservableObject`.
- **UI strings**: literals in `Text("…")`/`Button("…")` are localized keys; strings built in code use `String(localized: "…")`. Labels, buttons, tabs, menu items, column headers and dialog titles are Title Case ("Save Changes", "Run without Placing Orders"); helper text, placeholders and errors stay sentence case.
- **Colors and metrics** come from `Theme` (`App/DesignSystem/Theme.swift` on the Mac, `Mobile/Views/Theme.swift` on iOS): `Theme.text`, `Theme.muted`, `Theme.faint`, `Theme.accent`, `Theme.card`, `Theme.line`, `Theme.cardRadius`… No raw hex or system colors in views. Tokens are defined in `docs/DESIGN.md`.
- **Mobile protocol stays additive.** `FrameCoding.decode` failures are dropped silently (`try?`) on both sides, so an older phone ignores any frame it can't decode. New frames are new `MFrame` cases; new model fields are optional (`var x: T?`) so old payloads still decode. Never rename or remove cases or fields, never make an optional field required, and think twice before adding a case to an enum nested in an existing payload (an old phone then drops the whole frame). Bump `mobileProtocolVersion` only for a real break.
- **Secrets** go to the Keychain (service `app.crewbase.mac`), never to the database or files. Debug-only code sits in `#if DEBUG`.
- **Versions**: Semantic Versioning in one place, `MARKETING_VERSION` in `project.yml` (Mac and iOS). Build numbers are each target's `CURRENT_PROJECT_VERSION` and only go up; `scripts/publish-release.sh` raises the Mac one, raise the iOS one for each TestFlight upload. The update check (`UpdateFeed`/`UpdateCheck` in CrewbaseCore, `App/Background/UpdatesModel.swift`) reads `https://crewbase.jbacule.com/latest.json`; Crewbase Dev skips the daily background check.
- **Commits**: Conventional Commits (`feat(mobile): …`, `fix(coding): …`), no AI attribution or `Co-Authored-By` lines. PRs are squash-merged into `main`.

## Debug Harness

Debug builds read launch arguments (UserDefaults argument domain) to drive the app without clicking. The full list is in the doc comments of `App/DebugAutomation.swift` and `App/DebugPhase*.swift`. Useful ones:

- `-debugP15Steps "step ;; step ;; …"` (`App/DebugPhase15.swift`): coding runs, e.g. `agent:Dev|<repo path>|<copy file>`, `answer:allow`, `coding:Dev|worktree|<task>`, `send:<text>`, `plan`, `snap:/tmp/x.png`, `wait:<ms>`, `log`.
- `-debugP18Steps "…"` (`App/DebugPhase18.swift`): dictation, e.g. `agent:Name`, `dictate:Name`, `return`, `cancel`, `ptt:down`, `ptt:up`, `attach:Name|<file>`, `send:Name|<text>`, `draft:Name`. Add `-debugSpeechFile <audio>` (Mac and iOS) so dictation plays that file through the live recognizer instead of the microphone.
- `-debugMobileRelay <url>`, `-debugMobileOfferFile <path>` (writes the `crewbase-dev://pair?d=…` link in Debug builds), `-debugMobileAutoAllow YES`, `-debugMobileShowSettings YES`, `-debugMobileRemoveAfter <s>` (`App/Mobile/MobileBridge.swift`).

Launch with `open "build/Build/Products/Debug/Crewbase Dev.app" --args -debugX value …`; logs go to the unified log (`log stream --predicate 'subsystem == "app.crewbase.mac"'`; harness lines start with `debug:`).

## Gotchas

- Debug builds are **Crewbase Dev** (`app.crewbase.mac.dev`): their own data in `~/Library/Application Support/Crewbase Dev/`, `~/Crewbase Dev/` workspaces, `app.crewbase.mac.dev` Keychain items and the dev relay, so they run beside the installed stable app. See `docs/ENVIRONMENTS.md`. `scripts/dev-seed.sh` copies stable data into Dev without app connections. Built inside `.claude/worktrees/<name>/`, Dev is its own instance (`app.crewbase.mac.dev.<name>`, data in `Crewbase Dev Instances/<name>/`), so several worktrees' Dev builds run at once; `CREWBASE_INSTANCE=<name>` on the xcodebuild line names one anywhere else (docs/ENVIRONMENTS.md). Release builds (`scripts/release.sh`) are stable and use the user's real data. Harness cleanup arguments (`-debugDeleteAgents`, …) delete Dev data in Debug builds; still ask before using them.
- Coding agents' project folders are real repos in both environments.
- Dictation needs microphone and speech recognition permission (`NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription` and the `com.apple.security.device.audio-input` entitlement in `project.yml`). Ask the user before triggering the permission prompt; use `-debugSpeechFile` to test without the microphone.
- Ad-hoc signed builds get a new signature each time, so macOS asks for Keychain access again after every rebuild. `Config/Signing.local.xcconfig` (copied from the `.example`) fixes that; it is gitignored, and each new worktree needs a copy before `xcodegen generate`.
- `Config/MobileSigning.xcconfig` includes `Signing.local.xcconfig` too, so Simulator builds need the explicit `CODE_SIGN_*` overrides above.
- After adding or removing Swift files, run `xcodegen generate -q` again or the build won't see them.
- Live AI tests use only Claude and ChatGPT/Codex. Never run a real CLI login or logout (`claude`, `codex login`, `wrangler login`); the user does that, and types any password themselves.
- Never read or edit `.env` files or `relay/.dev.vars`. Relay secrets (`APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`) are set by the user with `npx wrangler secret put`.
- Publishing a release (`scripts/publish-release.sh` without `--dry-run`) tags, creates a GitHub Release, uploads a public DMG and redeploys the site: ask the user first. Test objects put in the `crewbase-releases` bucket must be deleted afterwards.
- Deleting user data (agents, spaces, chats, paired devices, `/Applications/Crewbase.app`) needs the user's confirmation.
