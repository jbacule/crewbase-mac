---
name: release-mac
description: Build a Crewbase release DMG with scripts/release.sh, install it to /Applications and verify the signature. Use when asked to make a release, ship a build, update the installed app or build a DMG.
---

# Release the Mac App

`scripts/release.sh` archives the `Crewbase` scheme (Release), signs it and writes `dist/Crewbase-<version>[-unsigned].dmg`. The app it builds is left at `dist/work/app/Crewbase.app`.

## 1. Build

```sh
SKIP_NOTARIZE=1 scripts/release.sh
```

Run it in the background; archiving takes a few minutes. What it does:

- Runs `xcodegen generate` first.
- With a "Developer ID Application" certificate in the keychain it exports with Developer ID. With `SKIP_NOTARIZE=1` it stops before notarizing.
- Without that certificate it re-signs ad-hoc with the hardened runtime and names the DMG `-unsigned`.

A notarized release is the full run (`scripts/release.sh` without `SKIP_NOTARIZE`). It needs the `crewbase-notary` keychain profile (or `NOTARY_PROFILE=<name>`). Creating that profile asks for an app-specific password: the user runs `xcrun notarytool store-credentials` themselves, never Claude.

## 2. Install

Replacing the installed app deletes the old bundle, so confirm with the user first. Quit Crewbase before replacing it (agents running in it stop):

```sh
osascript -e 'quit app "Crewbase"'
rm -rf /Applications/Crewbase.app && ditto dist/work/app/Crewbase.app /Applications/Crewbase.app
```

The app's data (`~/Library/Application Support/Crewbase/`, `~/Crewbase/`, Keychain items) is not touched. Release builds are the stable environment; Debug builds are Crewbase Dev (see `docs/ENVIRONMENTS.md`).

## 3. Verify

```sh
codesign --verify --deep --strict /Applications/Crewbase.app && echo OK
codesign -dv /Applications/Crewbase.app 2>&1 | grep -E 'Authority|flags'
```

Expect `OK`, and `flags=0x10000(runtime)` (hardened runtime). Report the DMG path, the version printed by the script, whether it was Developer ID or ad-hoc signed, and whether it was notarized.
