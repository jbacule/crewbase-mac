#!/usr/bin/env bash
# Builds a Crewbase release DMG in dist/.
#
#   scripts/release.sh                 archive Release, sign, notarize, staple, make the DMG
#   NOTARY_PROFILE=name scripts/release.sh   use another notarytool keychain profile
#   SKIP_NOTARIZE=1 scripts/release.sh       sign with Developer ID but don't notarize
#   DMG_BACKGROUND=path.png scripts/release.sh  optional DMG window background (uses Finder scripting)
#
# Full release (when this Mac has a "Developer ID Application" certificate and a notarytool
# keychain profile): archive → export with Developer ID → notarize the app and staple it → DMG →
# sign the DMG → notarize the DMG and staple it.
#
# Fallback (no Developer ID certificate or no notary profile): the same archive, re-signed ad-hoc
# with the hardened runtime, in a DMG that is NOT notarized. It runs on this Mac; on other Macs
# Gatekeeper blocks it until it's opened with right-click › Open. The script prints what to set up.
#
# Credentials never live in this repo: the certificate stays in your login keychain and the
# notary password in the keychain profile created by `xcrun notarytool store-credentials`.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

APP_NAME="Crewbase"
SCHEME="Crewbase"
NOTARY_PROFILE="${NOTARY_PROFILE:-crewbase-notary}"
DIST="$root/dist"
WORK="$DIST/work"
ARCHIVE="$WORK/$APP_NAME.xcarchive"
EXPORT="$WORK/export"
ENTITLEMENTS="$root/App/Resources/Crewbase.entitlements"

step() { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }

rm -rf "$WORK"
mkdir -p "$WORK" "$DIST"

# --- 1. Project and archive ------------------------------------------------------------------
if command -v xcodegen >/dev/null 2>&1; then
  step "Generating the Xcode project"
  xcodegen generate --quiet
fi

step "Archiving $SCHEME (Release)"
xcodebuild -scheme "$SCHEME" -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" -derivedDataPath "$WORK/DerivedData" archive -quiet
ARCHIVED_APP="$ARCHIVE/Products/Applications/$APP_NAME.app"
[[ -d "$ARCHIVED_APP" ]] || { echo "error: archive has no $APP_NAME.app" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ARCHIVED_APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ARCHIVED_APP/Contents/Info.plist")"
note "Version $VERSION ($BUILD)"

# --- 2. Signing identity and notary profile --------------------------------------------------
DEVID_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 '"Developer ID Application' || true)"
DEVID_NAME=""
TEAM_ID=""
if [[ -n "$DEVID_LINE" ]]; then
  DEVID_NAME="$(sed -E 's/.*"(Developer ID Application[^"]*)".*/\1/' <<<"$DEVID_LINE")"
  TEAM_ID="$(sed -E 's/.*\(([A-Z0-9]{10})\)$/\1/' <<<"$DEVID_NAME")"
fi

HAVE_PROFILE=0
if [[ -n "$DEVID_NAME" && -z "${SKIP_NOTARIZE:-}" ]]; then
  if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    HAVE_PROFILE=1
  fi
fi

APP="$WORK/app/$APP_NAME.app"
mkdir -p "$WORK/app"
SIGNED_FOR_RELEASE=0
NOTARIZED=0

if [[ -n "$DEVID_NAME" ]]; then
  step "Exporting with Developer ID (team found in the certificate)"
  cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$TEAM_ID</string>
</dict>
</plist>
PLIST
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
    -exportOptionsPlist "$WORK/ExportOptions.plist" -quiet
  ditto "$EXPORT/$APP_NAME.app" "$APP"
  codesign --verify --strict --deep "$APP"
  SIGNED_FOR_RELEASE=1

  if [[ "$HAVE_PROFILE" == 1 ]]; then
    step "Notarizing the app (this can take a few minutes)"
    ditto -c -k --keepParent "$APP" "$WORK/$APP_NAME.zip"
    xcrun notarytool submit "$WORK/$APP_NAME.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
  fi
else
  step "No Developer ID certificate: re-signing ad-hoc for a local, unnotarized DMG"
  ditto "$ARCHIVED_APP" "$APP"
  # Ad-hoc, with the hardened runtime, so the DMG doesn't carry a personal development signature.
  codesign --force --deep --options runtime --entitlements "$ENTITLEMENTS" --sign - "$APP"
  codesign --verify --strict --deep "$APP"
fi

# --- 3. DMG ----------------------------------------------------------------------------------
SUFFIX=""
[[ "$SIGNED_FOR_RELEASE" == 1 ]] || SUFFIX="-unsigned"
DMG="$DIST/$APP_NAME-$VERSION$SUFFIX.dmg"
STAGE="$WORK/dmg"
step "Building $(basename "$DMG")"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

if [[ -n "${DMG_BACKGROUND:-}" && -f "${DMG_BACKGROUND}" ]]; then
  # Optional window background: needs a read-write image and Finder scripting (macOS may ask to
  # allow Terminal to control Finder).
  mkdir -p "$STAGE/.background"
  cp "$DMG_BACKGROUND" "$STAGE/.background/background.png"
  RW="$WORK/rw.dmg"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
  MOUNT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"
  osascript <<OSA || note "Couldn't style the DMG window; continuing without a background."
tell application "Finder"
  tell disk "$(basename "$MOUNT")"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 760, 480}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set background picture of viewOptions to file ".background:background.png"
    set position of item "$APP_NAME.app" of container window to {150, 180}
    set position of item "Applications" of container window to {410, 180}
    close
  end tell
end tell
OSA
  sync
  hdiutil detach "$MOUNT" -quiet
  hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
else
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 \
    -ov "$DMG" >/dev/null
fi

if [[ "$SIGNED_FOR_RELEASE" == 1 ]]; then
  codesign --force --timestamp --sign "$DEVID_NAME" "$DMG"
  if [[ "$HAVE_PROFILE" == 1 ]]; then
    step "Notarizing the DMG"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose "$DMG" || true
    NOTARIZED=1
  fi
fi
hdiutil verify "$DMG" >/dev/null

# --- 4. Summary ------------------------------------------------------------------------------
step "Done: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
if [[ "$NOTARIZED" == 1 ]]; then
  note "Signed with Developer ID, notarized and stapled. Ready to share."
  exit 0
fi

if [[ "$SIGNED_FOR_RELEASE" == 1 ]]; then
  note "Signed with Developer ID but NOT notarized."
else
  note "Ad-hoc signed and NOT notarized: fine on this Mac; other Macs need right-click › Open."
fi
cat <<'HELP'

To ship a notarized DMG:

  1. Create a Developer ID Application certificate (needs a paid Apple Developer Program
     membership; the Account Holder role creates it):
       Xcode › Settings › Accounts › your team › Manage Certificates… › + › Developer ID Application
     or developer.apple.com › Certificates, Identifiers & Profiles › Certificates › + ›
     Developer ID Application (upload a CSR from Keychain Access › Certificate Assistant ›
     Request a Certificate from a Certificate Authority, then open the downloaded .cer).
     Check it with:  security find-identity -v -p codesigning

  2. Create an app-specific password at account.apple.com › Sign-In and Security ›
     App-Specific Passwords, then save a notarytool profile in your keychain (run it yourself;
     it asks for the password, which never goes into this repo):
       xcrun notarytool store-credentials "crewbase-notary" \
         --apple-id "<your Apple ID email>" --team-id "<your team ID>"

  3. Run the script again:  scripts/release.sh
     (or NOTARY_PROFILE=<profile name> scripts/release.sh for another profile name)
HELP
