<p align="center">
  <img src="docs/brand/logo-horizontal-dark-text.svg" alt="Crewbase" width="300">
</p>

# Crewbase for Mac

Crewbase is a native macOS app for running a small crew of AI agents through the command-line tools you already have: Claude Code and Codex (Gemini and OpenCode work in a text-only mode). Each agent has its own instructions, memories, skills, folder and account. You chat with them in the main window or a screen-edge dock, hand them background tasks, run them on a schedule, chain them in workflows and see what they cost. Everything stays on your Mac.

Product requirements: [docs/PRD.md](docs/PRD.md). Design and brand: [docs/DESIGN.md](docs/DESIGN.md).

## Screenshots

| Agents and Chat | Workflows | Usage |
|---|---|---|
| _Screenshot to come_ | _Screenshot to come_ | _Screenshot to come_ |

Screenshots will use a demo workspace with no personal data.

## Requirements

- macOS 14 Sonoma or later (Apple silicon or Intel).
- At least one agent CLI, installed and signed in:
  - [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
  - [Codex CLI](https://github.com/openai/codex) (`codex`)
  - Optional, text mode only: Gemini CLI (`gemini`), OpenCode (`opencode`)
- To build from source: Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

Crewbase finds the CLIs on your login shell's `PATH` (`zsh -l`), then in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.bun/bin` and nvm's Node folders.

## Build from Source

```sh
xcodegen generate
xcodebuild -scheme Crewbase -destination 'platform=macOS' -derivedDataPath build build
open "build/Build/Products/Debug/Crewbase Dev.app"
```

Core tests (database, parsers, run queue, workflows, apps):

```sh
cd Packages/CrewbaseCore && swift test
```

### Signing for Local Builds

Without any setup the app is signed ad-hoc. That works for anyone, but every build gets a new signature, so macOS asks again for Keychain access after each rebuild. To sign with your own Apple Development certificate instead (a free Apple account is enough):

1. Check that you have a development identity: `security find-identity -v -p codesigning` should list an "Apple Development" certificate. If not, add your Apple Account in Xcode › Settings › Accounts and choose Manage Certificates › + › Apple Development.
2. Copy the template and fill in your team ID (the 10-character ID in the certificate's Organizational Unit, or under Membership in the Apple Developer account):

   ```sh
   cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig
   # set DEVELOPMENT_TEAM in Config/Signing.local.xcconfig
   xcodegen generate
   ```

3. Build as above. `codesign -dv "build/Build/Products/Debug/Crewbase Dev.app` should show an Apple Development authority and `flags=0x10000(runtime)`.

`Config/Signing.local.xcconfig` is in `.gitignore`; never commit it. Delete it to go back to ad-hoc signing.

## Release Build

```sh
scripts/release.sh
```

The script archives a Release build and writes a DMG (the app plus an Applications shortcut) to `dist/`:

- **With a "Developer ID Application" certificate and a notarytool keychain profile:** it exports with Developer ID, notarizes and staples the app, then signs, notarizes and staples the DMG. The result opens on any Mac without warnings.
- **Without them:** it re-signs the app ad-hoc (hardened runtime on), builds `Crewbase-<version>-unsigned.dmg`, and prints the setup steps. That DMG runs on your Mac; other Macs need right-click › Open the first time.

Set up notarization once (needs a paid Apple Developer Program membership):

1. Create a Developer ID Application certificate: Xcode › Settings › Accounts › your team › Manage Certificates › + › Developer ID Application (the Account Holder can create it), or in the Apple Developer account under Certificates, Identifiers & Profiles.
2. Create an app-specific password at [account.apple.com](https://account.apple.com) › Sign-In and Security › App-Specific Passwords.
3. Save it as a keychain profile. You type the password at the prompt; it never goes into the repo:

   ```sh
   xcrun notarytool store-credentials "crewbase-notary" --apple-id "<your Apple Account email>" --team-id "<your team ID>"
   ```

4. Run `scripts/release.sh`, or `NOTARY_PROFILE=<name> scripts/release.sh` for another profile name. `SKIP_NOTARIZE=1` signs without notarizing; `DMG_BACKGROUND=path.png` adds an optional window background.

## Publishing a Release

Versions follow Semantic Versioning. `MARKETING_VERSION` in `project.yml` is the one version for the Mac and iOS apps; each target's `CURRENT_PROJECT_VERSION` is its build number, which only goes up.

```sh
scripts/publish-release.sh --dry-run 0.2.0   # build, notarize, notes and website data; publishes nothing
scripts/publish-release.sh 0.2.0             # the real release
```

The script bumps the version on `release/v<version>`, builds a notarized DMG with `scripts/release.sh`, writes its SHA-256 and release notes (Conventional Commit subjects since the last tag, grouped as Features, Fixes and Other), squash-merges the branch, then tags `v<version>` on `main` and creates a GitHub Release with the DMG and `.sha256`. Nothing is tagged or published unless notarization succeeds. Because the repository is private, the DMG is also uploaded to the Cloudflare R2 bucket `crewbase-releases`, and the website serves it:

- `https://crewbase.jbacule.com/download/` is the Download page (version, date, size, SHA-256).
- `https://crewbase.jbacule.com/download/latest` and `/download/<version>` download the DMG; `/download/<version>.sha256` its checksum.
- `https://crewbase.jbacule.com/latest.json` is the update feed. Settings › General › Check for Updates reads it (stable also checks once a day) and shows a banner with Download and What's New when a newer version is out. Nothing installs automatically.

`--skip-notarize` (dry runs only) skips Apple's notary for a quicker check. The script needs `gh` signed in, Wrangler signed in to the Cloudflare account, the Developer ID certificate and the notary profile above.

The app icon is rendered by `scripts/make-icons.sh`: `docs/brand/app-icon-1024.svg` becomes the `AppIcon` asset set, and `docs/brand/app-icon-fullbleed-1024.svg` becomes the layer of `App/Resources/AppIcon.icon`, the Icon Composer icon macOS 26 and later display. The script uses rsvg-convert when installed, otherwise the built-in `qlmanage` and `sips`.

## Connecting Apps

Marketplace › Apps connects these services so agents can use them as tools. Connect an app for everyone (Global) or for one client space; a space can be set to use only its own connection. Credentials go to the Keychain.

| App | What Agents Can Do | What You Need |
|---|---|---|
| Gmail | Search, read and save drafts (never sends) | A Google Cloud OAuth client of type Desktop app with the Gmail API enabled. Paste its client ID and secret, then sign in with Google in your browser. Global and each space can hold several accounts; agents then pass `account` to pick one |
| Google Calendar | List calendars and events, check free/busy, create, change and delete events (guests are emailed only when the agent asks) | The same Desktop app client, with the Google Calendar API enabled and the `calendar.readonly` and `calendar.events` scopes added under Data Access. Several accounts per scope, like Gmail |
| Google Chat | List spaces and read recent messages (read-only) | Google Workspace accounts only. The same Desktop app client, with the Google Chat API enabled, its Configuration page filled in (name, avatar URL, description, interactive features off) and the `chat.spaces.readonly` and `chat.messages.readonly` scopes added under Data Access |
| Slack | List channels, read a channel, post a message | A Slack app with the bot scopes `channels:read`, `channels:history` and `chat:write`, installed to your workspace. Paste the Bot User OAuth Token and invite the bot to channels |
| Jira | Search with JQL, read, create, comment, change status | Your Jira Cloud site URL, your Atlassian account email and an API token from id.atlassian.com › Security › API tokens |
| Notion | Search, read pages, create pages | An internal integration secret from notion.so/my-integrations. Share the pages agents should see with that integration |
| GitHub | List repositories, list issues and pull requests, create issues, comment | A fine-grained personal access token with read access to repositories and read and write access to issues |

## Privacy

- **Local only.** Crewbase has no account, server or telemetry. Agents reach their providers through the CLIs you installed, under your own sign-ins.
- **Data:** `~/Library/Application Support/Crewbase/crewbase.sqlite` (owner-only, WAL mode). Agent workspaces live in `~/Crewbase/`, one folder per space plus `Personal`.
- **Secrets:** API keys, app tokens and vault items are stored only in the macOS Keychain (service `app.crewbase.mac`). Refreshed Gmail, Google Calendar and Google Chat access tokens (valid about an hour) are cached under a separate service, `app.crewbase.mac.gmail-access-tokens`. Runs get vault items as `CREWBASE_SECRET_<NAME>` environment variables.
- **Webhooks** listen on 127.0.0.1 only and refuse connections from other machines.

## Webhooks

Workflows with a webhook trigger listen on `http://127.0.0.1:4317/hooks/workflows/<workflow id>`. Copy a workflow's full URL from its trigger step. The JSON body becomes `{{trigger}}` and the first step's input:

```sh
curl -X POST http://127.0.0.1:4317/hooks/workflows/<workflow-id> \
  -H 'Content-Type: application/json' \
  -d '{"text": "Summarize the new support tickets"}'
# 202 {"runId":"…","status":"running"}
```

Settings › General › Webhooks shows whether the listener is running, the base URL with a copy button, and the port (default 4317). Bodies are limited to 1 MB.

## Keyboard Shortcuts

Help › Keyboard Shortcuts (⌘/) shows them in the app.

| Shortcut | Action |
|---|---|
| ⌘N / ⇧⌘N | New thread / new agent |
| ⌘T | New thread tab |
| ⌘W | Close the thread tab (on an agent's main chat, close the window) |
| ⌃Tab / ⌃⇧Tab | Next / previous thread tab |
| ⌘1 – ⌘7 | Agents, Tasks, Schedule, Workflows, Usage, Library, Marketplace |
| ⌘F | Search chats |
| ⌥⌘↓ / ⌥⌘↑ | Next / previous agent |
| ⌘. | Stop the running reply (in a channel, every member's run) |
| ⌘, | Settings |
| Return / ⇧Return | Send / new line |
| ⌘Return | Run as a background task (dock and composer) |
| ⌥⌘Space | Show or hide the screen-edge dock (change it in Settings › Dock) |
| Esc | Close a dialog or menu, collapse the dock |
| ⌘R / ⌘0 / ⌘+ ⌘− | Workflow canvas: run, fit, zoom |
| Arrows / ⇧ Arrows | Move the selected workflow step (further with Shift) |
| ⌥ Arrows | Select the next or previous workflow step |
| Delete | Delete the selected step or connection |

In a step's inspector, **Connect To…** adds a connection without dragging. Turn on Keyboard Navigation in System Settings › Keyboard to move between controls with Tab.

## Troubleshooting

**macOS asks for Keychain access after every rebuild.** Ad-hoc signed builds get a new signature each time. Set up [Signing for Local Builds](#signing-for-local-builds). Items saved by an older ad-hoc build ask once more after you switch; choose Always Allow.

**An agent's tools (memories, apps) stop responding.** A Keychain prompt may be waiting behind other windows, and the tool server waits for it. Answer it with Always Allow, or sign builds as above.

**"Address in Use" under Settings › General › Webhooks.** Another app holds port 4317. Enter a free port (for example 4318) and click Apply; webhook URLs change to the new port. For a single launch, the `-webhookPort 4318` launch argument also works.

**A CLI shows as not found.** Install it, sign in once in Terminal (`claude`, then `codex login`), and click Check Again in Settings › Providers. If it's installed somewhere unusual, add that folder to your login shell's `PATH`.

**Webhook calls get "connection refused".** Crewbase must be running. It keeps running with the window closed; quit only with ⌘Q. Check the status in Settings › General › Webhooks.
