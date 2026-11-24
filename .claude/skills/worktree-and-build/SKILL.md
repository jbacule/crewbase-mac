---
name: worktree-and-build
description: Create a git worktree for a Crewbase change, copy the local signing file, generate the Xcode project, build the Mac and iOS apps and run the package tests. Use when starting work on a new branch, or when asked to build, compile or test Crewbase.
---

# Worktree and Build

Run each step from the repo root of the worktree. Builds take a few minutes: run them in the background.

## 1. Create the Worktree

Skip this if the session already runs in a worktree (Claude Code's own worktrees live under `.claude/worktrees/`).

```sh
git worktree add ../crewbase-mac-<name> -b <branch> main
cd ../crewbase-mac-<name>
```

## 2. Copy Signing and Generate the Project

`Config/Signing.local.xcconfig` is gitignored, so a new worktree doesn't have it. Copy it from the main checkout (don't open or print it; it holds the team ID):

```sh
cp <main checkout>/Config/Signing.local.xcconfig Config/
xcodegen generate -q
```

If the main checkout has no such file, skip the copy: the Mac build falls back to ad-hoc signing (`Config/Signing.xcconfig`), which works but makes macOS ask for Keychain access after every rebuild.

Run `xcodegen generate -q` again whenever files are added or removed or `project.yml` changes. Never edit `Crewbase.xcodeproj` by hand.

## 3. Build the Mac App

```sh
xcodebuild -project Crewbase.xcodeproj -scheme Crewbase -configuration Debug -derivedDataPath build build -quiet
```

Product: `build/Build/Products/Debug/Crewbase Dev.app`. Built inside `.claude/worktrees/<name>/` it is the Dev instance `<name>` (bundle `app.crewbase.mac.dev.<name>`, own data and Keychain), so it runs beside other worktrees' Dev builds; for a worktree elsewhere add `CREWBASE_INSTANCE=<name>` to this line. A new instance starts empty: `scripts/dev-seed.sh --instance <name>` copies stable data in. Quit only your own instance (`osascript -e 'tell application id "app.crewbase.mac.dev.<name>" to quit'`).

## 4. Build the iOS App for the Simulator

```sh
xcodebuild -project Crewbase.xcodeproj -scheme CrewbaseMobile -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build-ios \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build -quiet
```

The signing overrides are required: `Config/MobileSigning.xcconfig` pulls in the local team, and the Simulator Keychain only works with this ad-hoc setup. Product: `build-ios/Build/Products/Debug-iphonesimulator/Crewbase Dev.app`.

## 5. Run the Tests

```sh
(cd Packages/CrewbaseCore && swift test)        # about 360 XCTest tests
(cd Packages/CrewbaseMobileKit && swift test)   # Swift Testing; relay tests skip without CREWBASE_RELAY_URL
git checkout -- Packages/CrewbaseCore/Package.resolved
```

`swift test` rewrites `Package.resolved`; always restore it so it doesn't land in a commit.

## 6. Report

Say which steps passed, and for any failure quote the first compiler error or failing test name. `-quiet` prints only warnings and errors, so empty output means success.
