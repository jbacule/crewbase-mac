---
name: release-mac
description: Build a Crewbase release DMG with scripts/release.sh, install it to /Applications and verify the signature, or publish a versioned release (tag, GitHub Release, R2 download, website) with scripts/publish-release.sh. Use when asked to make or publish a release, bump the version, ship a build, update the installed app or build a DMG.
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

## 4. Publish a Release

`scripts/publish-release.sh <version>` is the public release (PRD 7.22). Versions are Semantic Versioning; `MARKETING_VERSION` in `project.yml` is the one version for Mac and iOS, and the script raises the Mac build number (`CURRENT_PROJECT_VERSION` under "Mac build number").

Always start with a dry run (run it in the background; notarizing takes several minutes):

```sh
scripts/publish-release.sh --dry-run 0.2.0
scripts/publish-release.sh --dry-run --skip-notarize --from HEAD 0.2.0   # quick check of an unmerged branch
```

A dry run builds and notarizes the DMG, writes `dist/Crewbase-<v>.dmg.sha256`, `dist/release-notes-v<v>.md` and `dist/dry-run-v<v>.patch` (bump and website data), then returns to the starting branch. It never pushes, tags, releases, uploads or deploys.

The real run is public: **ask the user and wait for a clear yes first.** It needs a clean tree and no existing tag. In order: branch `release/v<v>` from `origin/main` and bump → `scripts/release.sh` (stops unless the DMG is stapled and `spctl` says "Notarized Developer ID") → SHA-256, notes, `site/src/data/release.json` and `changelog.json` → push, PR, squash-merge → tag `v<v>` on the merge commit → `gh release create` with the DMG and `.sha256` → upload both to R2 `crewbase-releases` → `wrangler deploy` of `site/`.

Verify after publishing:

```sh
gh release view v0.2.0 --json assets -q '.assets[].name'
curl -sI https://crewbase.jbacule.com/download/latest | grep -iE 'HTTP|disposition|length'
curl -s https://crewbase.jbacule.com/latest.json
```

Then download it, mount it and run `spctl -a -vv` on the app (expect `source=Notarized Developer ID`). An installed older version shows the update banner after Settings › General › Check for Updates.

Website routes to keep working after any `site/` change: `/`, `/privacy`, `/privacy/`, `/terms`, `/terms/`, `/download`, `/download/`, `/changelog/`, `/latest.json`, `/download/latest`, `/download/<version>` and a 404 for unknown paths. Test the R2 route with a throwaway object (`npx wrangler r2 object put crewbase-releases/Crewbase-9.9.9.dmg --remote --file …`) and delete it afterwards (`npx wrangler r2 object delete crewbase-releases/Crewbase-9.9.9.dmg --remote`).
