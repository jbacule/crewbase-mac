---
name: mobile-e2e
description: End-to-end test of Crewbase Mobile - the Mac debug build against a local relay, paired with the iOS app in the Simulator, optionally driving a coding run with the -debugP15Steps harness. Use when verifying a change to App/Mobile, Mobile/, CrewbaseMobileKit frames or the relay in the real apps.
---

# Mobile End-to-End

Pieces: the local relay (`relay/`, port 8787), the Mac Debug build with launch arguments from `App/Mobile/MobileBridge.swift` and `App/DebugPhase15.swift`, and the iOS app in the Simulator. Live AI runs use only Claude or Codex.

The Mac debug build uses the user's real database, workspaces and Keychain. Agents the harness creates stay afterwards, and removing them (`-debugDeleteAgents`) or paired devices (`-debugMobileRemoveAfter`) deletes data: ask the user first.

## 1. Build

Follow the `worktree-and-build` skill, steps 2 to 4, so both `build/Build/Products/Debug/Crewbase Dev.app` and `build-ios/Build/Products/Debug-iphonesimulator/Crewbase Dev.app` exist.

## 2. Start the Local Relay

In the background:

```sh
cd relay && npm install && npm run dev
```

Wait for wrangler's ready line on `http://localhost:8787`. The Simulator reaches it at `localhost` too.

## 3. Prepare a Scratch Repo (Coding Runs Only)

Point coding agents at a throwaway repo, never at Crewbase itself:

```sh
E2E=<scratchpad>/e2e-repo
mkdir -p "$E2E" && cd "$E2E" && git init -q -b main && echo "# E2E" > README.md && git add . && git commit -qm "chore: init"
```

## 4. Launch the Mac Debug Build

Quit the installed Crewbase first (`osascript -e 'quit app "Crewbase"'`); two copies would share one database and the webhook port.

```sh
OFFER=<scratchpad>/crewbase-offer.txt
open "build/Build/Products/Debug/Crewbase Dev.app" --args \
  -debugMobileRelay http://localhost:8787 \
  -debugMobileOfferFile "$OFFER" \
  -debugMobileAutoAllow YES \
  -debugP15Steps "agent:E2E Dev|$E2E ;; provider:E2E Dev|claude ;; answer:allow ;; wait:20000 ;; coding:E2E Dev|worktree|Add a line to README.md that says hello ;; plan ;; log ;; snap:<scratchpad>/mac.png"
```

- `-debugMobileRelay` points the bridge at the local relay; `-debugMobileOfferFile` writes a fresh `crewbase-dev://pair?d=…` link about 3 seconds after launch; `-debugMobileAutoAllow YES` accepts the phone's pairing request without the Settings prompt.
- Leave out `-debugP15Steps` for a pairing-only test. The `wait:20000` gives you time to pair before the coding run starts, so the phone sees it live.
- P15 steps (separated by ` ;; `): `agent:Name|<repo>|<copy files>`, `provider:Name|claude|codex[|model]`, `answer:none|allow|always|deny`, `coding:Name|worktree|checkout|<task>` (waits for the run), `codingNoWait:…` plus `waitAll`, `send:<text>`, `plan` (logs the live plan), `state`, `log`, `snap:<png>`, `wait:<ms>`. The full list is the doc comment at the top of `App/DebugPhase15.swift`.

Follow the harness in the log:

```sh
log stream --style compact --predicate 'subsystem == "app.crewbase.mac" AND eventMessage BEGINSWITH "debug:"'
```

## 5. Run and Pair the Phone

Use the iOS Simulator tool (`attach`, then `launch` with the `.app` path) so the user can watch, or `simctl`:

```sh
xcrun simctl boot "<device name>" 2>/dev/null; open -a Simulator
xcrun simctl install booted "build-ios/Build/Products/Debug-iphonesimulator/Crewbase Dev.app"
xcrun simctl launch booted app.crewbase.ios.dev
xcrun simctl openurl booted "$(cat "$OFFER")"
```

The link opens the app's pairing flow (`onOpenURL` in `Mobile/CrewbaseMobileApp.swift`). The code works once, for five minutes: pair soon after launching the Mac app, or relaunch it for a new link.

To test the relay path rather than the LAN, turn off Prefer Same Wi‑Fi in the phone's settings; otherwise it connects over Bonjour on this Mac.

## 6. Check

- The phone lists the Mac's spaces and agents, and the coding chat streams with its steps and the live plan card.
- Screenshot the phone (Simulator tool `screenshot`, or `xcrun simctl io booted screenshot <scratchpad>/phone.png`) and compare with `mac.png`.
- For a protocol change, also run the relay integration tests: `cd Packages/CrewbaseMobileKit && CREWBASE_RELAY_URL=http://localhost:8787 swift test --filter Relay`.

## 7. Clean Up

- Stop the relay and quit the debug app.
- `-debugMobileRelay` changes the relay URL in memory, and any settings change during the session saves it. Check Settings › Mobile › Relay is back to `https://crewbase-relay.jbacule.workers.dev`, and tell the user if it isn't.
- List what the run left (the `E2E Dev` agent, the paired Simulator device, worktrees in the scratch repo) and ask before deleting any of it.
