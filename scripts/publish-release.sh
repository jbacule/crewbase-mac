#!/usr/bin/env bash
# Publishes a Crewbase release (PRD 7.22).
#
#   scripts/publish-release.sh 0.2.0                 the full release
#   scripts/publish-release.sh --dry-run 0.2.0        everything except tag, push, release, upload, deploy
#   scripts/publish-release.sh --dry-run --skip-notarize 0.2.0   a quicker dry run (Developer ID, no notary)
#   scripts/publish-release.sh --dry-run --from HEAD 0.2.0        dry-run another start point (default origin/main)
#
# Steps:
#   1. Checks: a clean tree, a new Semantic Version above project.yml's, no tag v<version> yet, gh signed
#      in, the "Developer ID Application" certificate and the notarytool profile (crewbase-notary or
#      NOTARY_PROFILE).
#   2. Branch release/v<version> from origin/main: bump MARKETING_VERSION and the Mac build number in
#      project.yml (commit "chore(release): <version>").
#   3. scripts/release.sh builds, signs, notarizes and staples dist/Crewbase-<version>.dmg. The script
#      stops here unless the DMG is stapled and Gatekeeper calls the app "Notarized Developer ID".
#   4. SHA-256 into dist/Crewbase-<version>.dmg.sha256; notes from the Conventional Commit subjects since
#      the last v* tag (Features, Fixes, Other) into dist/release-notes-v<version>.md; the website data
#      (site/src/data/release.json and changelog.json, which build /latest.json, the Download page and
#      the Changelog) committed on the branch.
#   5. Push the branch, open a PR and squash-merge it into main.
#   6. Tag v<version> on that merge commit and push the tag; gh release create with the DMG, its
#      .sha256 and the notes.
#   7. Upload the DMG and .sha256 to the R2 bucket crewbase-releases (served at
#      https://crewbase.jbacule.com/download/<version> and /download/latest), then build and deploy the
#      site and check that the download and /latest.json answer.
#
# Nothing public happens before notarization succeeds. A dry run leaves the DMG, notes and
# dist/dry-run-v<version>.patch (the bump and website data it would merge) in dist/, then returns to
# the starting branch and deletes its local release branch.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

DRY_RUN=0
SKIP_NOTARIZE_FLAG=0
VERSION=""
FROM="origin/main"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --skip-notarize) SKIP_NOTARIZE_FLAG=1 ;;
    --from) FROM="${2:?--from needs a ref}"; shift ;;
    -h|--help) sed -n '2,33p' "$0"; exit 0 ;;
    -*) echo "error: unknown option $1" >&2; exit 2 ;;
    *) VERSION="$1" ;;
  esac
  shift
done

ACCOUNT_ID="021f71e88e1a2621cdd50892de519c20"
BUCKET="crewbase-releases"
SITE_URL="https://crewbase.jbacule.com"
NOTARY_PROFILE="${NOTARY_PROFILE:-crewbase-notary}"
TAG="v$VERSION"
BRANCH="release/$TAG"
DIST="$root/dist"
DMG="$DIST/Crewbase-$VERSION.dmg"
SHA_FILE="$DMG.sha256"
NOTES="$DIST/release-notes-$TAG.md"

step() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
dry() { if [[ "$DRY_RUN" == 1 ]]; then note "dry run, skipped: $*"; return 0; fi; return 1; }

[[ -n "$VERSION" ]] || die "usage: scripts/publish-release.sh [--dry-run] [--skip-notarize] <version>"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || die "$VERSION isn't a Semantic Version (MAJOR.MINOR.PATCH)"
[[ "$SKIP_NOTARIZE_FLAG" == 0 || "$DRY_RUN" == 1 ]] || die "--skip-notarize only works with --dry-run: published DMGs are always notarized"
[[ "$FROM" == "origin/main" || "$DRY_RUN" == 1 ]] || die "--from only works with --dry-run: releases start from origin/main"

# --- 1. Checks -------------------------------------------------------------------------------
step "Checking $TAG"
[[ -z "$(git status --porcelain)" ]] || die "the working tree has changes; commit or set them aside first"
command -v gh >/dev/null || die "gh isn't installed"
gh auth status >/dev/null 2>&1 || die "gh isn't signed in (run gh auth login yourself)"
git fetch --quiet --tags origin main
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists"
git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1 && die "tag $TAG already exists on origin"

FROM_SHA="$(git rev-parse --verify "$FROM^{commit}")"
CURRENT="$(git show "$FROM_SHA":project.yml | sed -nE 's/^    MARKETING_VERSION: "([^"]+)"/\1/p' | head -1)"
[[ -n "$CURRENT" ]] || die "couldn't read MARKETING_VERSION from $FROM's project.yml"
python3 - "$CURRENT" "$VERSION" <<'PY' || die "$VERSION must be above $FROM's $CURRENT"
import re, sys
def key(v):
    core, _, pre = v.partition("-")
    nums = tuple(int(x) for x in core.split("."))
    return nums + ((1,) if not pre else (0,) + tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in pre.split(".")))
sys.exit(0 if key(sys.argv[2]) > key(sys.argv[1]) else 1)
PY
note "$FROM is $CURRENT, publishing $VERSION"

security find-identity -v -p codesigning | grep -q '"Developer ID Application' || die "no Developer ID Application certificate in the keychain"
if [[ "$SKIP_NOTARIZE_FLAG" == 0 ]]; then
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || die "no notarytool profile \"$NOTARY_PROFILE\". Create it yourself (it asks for an app-specific password):
    xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --apple-id \"<your Apple ID email>\" --team-id \"<your team ID>\""
fi
[[ -f Config/Signing.local.xcconfig ]] || note "warning: no Config/Signing.local.xcconfig; the archive is signed ad-hoc before the Developer ID export"
[[ -d site/node_modules ]] || (cd site && npm install --silent)

LAST_TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*' "$FROM_SHA" 2>/dev/null || true)"
BASE="${LAST_TAG:--}"
note "notes from ${LAST_TAG:-the changes after the 0.1.0 changelog seed}"

START_REF="$(git symbolic-ref --quiet --short HEAD || git rev-parse HEAD)"
cleanup_dry_run() {
  git switch --quiet --force "$START_REF" 2>/dev/null || git checkout --quiet --force "$START_REF"
  git branch -D "$BRANCH" >/dev/null 2>&1 || true
}
if [[ "$DRY_RUN" == 1 ]]; then trap cleanup_dry_run EXIT; fi

# --- 2. Branch and bump ----------------------------------------------------------------------
step "Bumping project.yml on $BRANCH"
git show-ref --quiet "refs/heads/$BRANCH" && die "branch $BRANCH already exists; delete it or finish that release"
git switch --quiet -c "$BRANCH" "$FROM_SHA"
python3 scripts/release-data.py bump "$VERSION"
git commit --quiet -am "chore(release): $VERSION"

# --- 3. Notarized DMG ------------------------------------------------------------------------
step "Building the DMG with scripts/release.sh"
rm -f "$DMG" "$SHA_FILE"
if [[ "$SKIP_NOTARIZE_FLAG" == 1 ]]; then
  SKIP_NOTARIZE=1 NOTARY_PROFILE="$NOTARY_PROFILE" scripts/release.sh
else
  NOTARY_PROFILE="$NOTARY_PROFILE" scripts/release.sh
fi
[[ -f "$DMG" ]] || die "release.sh didn't produce $(basename "$DMG") (an -unsigned DMG means no Developer ID)"
APP="$DIST/work/app/Crewbase.app"
BUILT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$BUILT" == "$VERSION" ]] || die "the app says $BUILT, expected $VERSION"

if [[ "$SKIP_NOTARIZE_FLAG" == 0 ]]; then
  step "Checking notarization"
  xcrun stapler validate "$DMG" >/dev/null || die "the DMG isn't stapled"
  ASSESS="$(spctl -a -vv "$APP" 2>&1 || true)"
  note "$ASSESS"
  grep -q "source=Notarized Developer ID" <<<"$ASSESS" || die "Gatekeeper doesn't see a notarized app"
else
  note "not notarized (--skip-notarize): this DMG is for checking the script only"
fi

# --- 4. SHA-256, notes and site data ---------------------------------------------------------
step "SHA-256, release notes and website data"
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
printf '%s  %s\n' "$SHA" "$(basename "$DMG")" > "$SHA_FILE"
note "$SHA"
python3 scripts/release-data.py notes "$VERSION" "$BASE" "$NOTES"
python3 scripts/release-data.py site "$VERSION" "$BASE" "$DMG" "$SHA"
(cd site && npm run build --silent >/dev/null)
grep -q "\"version\": \"$VERSION\"" site/dist/latest.json || die "site/dist/latest.json doesn't show $VERSION"
git add site/src/data/release.json site/src/data/changelog.json
git commit --quiet -m "chore(release): publish $VERSION on the website"
note "notes: $NOTES"

if [[ "$DRY_RUN" == 1 ]]; then
  git diff "$FROM_SHA"..HEAD > "$DIST/dry-run-$TAG.patch"
  step "Dry run done"
  note "DMG:    $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
  note "SHA:    $SHA"
  note "Notes:  $NOTES"
  note "Diff:   $DIST/dry-run-$TAG.patch (version bump and website data)"
  dry "push $BRANCH, PR and squash-merge, tag $TAG, gh release create, R2 upload, site deploy"
  exit 0
fi

# --- 5. Merge --------------------------------------------------------------------------------
step "Merging $BRANCH into main"
git push --quiet -u origin "$BRANCH"
PR_URL="$(gh pr create --base main --head "$BRANCH" --title "chore(release): $VERSION" \
  --body "Release $VERSION: version bump (project.yml) and website data. Built, notarized and stapled by scripts/publish-release.sh.")"
note "$PR_URL"
BRANCH_HEAD="$(git rev-parse HEAD)"
# No --delete-branch: gh would then check out main locally, which fails when main is checked out in
# another worktree. The remote branch is deleted below instead.
gh pr merge "$PR_URL" --squash --subject "chore(release): $VERSION" >/dev/null
git push --quiet origin --delete "$BRANCH" || note "couldn't delete origin/$BRANCH; delete it by hand"
git fetch --quiet origin main
MERGED="$(git rev-parse origin/main)"
# The tag must hold exactly what was built (main may not have moved in between).
git diff --quiet "$BRANCH_HEAD" "$MERGED" || die "origin/main ($MERGED) differs from what was built; tag it by hand after checking"

# --- 6. Tag and GitHub Release ---------------------------------------------------------------
step "Tagging $TAG and creating the GitHub Release"
git tag -a "$TAG" "$MERGED" -m "Crewbase $VERSION"
git push --quiet origin "refs/tags/$TAG"
gh release create "$TAG" "$DMG" "$SHA_FILE" --verify-tag --title "Crewbase $VERSION" --notes-file "$NOTES"

# --- 7. R2 and the website -------------------------------------------------------------------
step "Uploading to R2 ($BUCKET)"
export CLOUDFLARE_ACCOUNT_ID="$ACCOUNT_ID"
(cd site && npx wrangler r2 object put "$BUCKET/$(basename "$DMG")" --remote --file "$DMG" \
  --content-type application/x-apple-diskimage)
(cd site && npx wrangler r2 object put "$BUCKET/$(basename "$SHA_FILE")" --remote --file "$SHA_FILE" \
  --content-type 'text/plain; charset=utf-8')

step "Deploying the website"
git switch --quiet --detach "$MERGED"
(cd site && npm run build --silent >/dev/null && npx wrangler deploy)
git switch --quiet "$START_REF" 2>/dev/null || true
git branch -D "$BRANCH" >/dev/null 2>&1 || true

step "Checking the live site"
sleep 5
curl -fsS "$SITE_URL/latest.json" | grep -q "\"version\": \"$VERSION\"" && note "latest.json shows $VERSION" \
  || note "warning: latest.json doesn't show $VERSION yet"
HEAD_OUT="$(curl -fsSI "$SITE_URL/download/latest" || true)"
grep -qi "filename=\"$(basename "$DMG")\"" <<<"$HEAD_OUT" && note "/download/latest serves $(basename "$DMG")" \
  || note "warning: /download/latest doesn't serve $(basename "$DMG") yet"

step "Published Crewbase $VERSION"
note "Release:  $(gh release view "$TAG" --json url -q .url)"
note "Download: $SITE_URL/download/$VERSION"
note "SHA-256:  $SHA"
