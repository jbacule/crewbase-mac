#!/usr/bin/env bash
# Renders the app icon:
#   docs/brand/app-icon-1024.svg           → App/Resources/Assets.xcassets/AppIcon.appiconset
#                                            (16–512 pt at 1x and 2x)
#   docs/brand/app-icon-fullbleed-1024.svg → App/Resources/AppIcon.icon/Assets/icon.png, the
#                                            Icon Composer icon macOS 26 and later show (the system
#                                            masks the full-bleed square and adds the glass edge;
#                                            without it macOS 26+ boxes the old-style icon in a
#                                            light tile). Xcode builds AppIcon.icns from it too.
#
# Renderer: rsvg-convert (Homebrew: `brew install librsvg`) when installed, which renders each size
# straight from the SVG. Otherwise it falls back to the tools that ship with macOS: `qlmanage`
# renders the SVG once at 1024 px (with a transparent background) and `sips` downsamples it.
# Both give the same artwork; rsvg-convert is a little sharper at 16 and 32 px.
#
# Usage: scripts/make-icons.sh            (run from anywhere; rewrites the PNGs and Contents.json)
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
svg="$root/docs/brand/app-icon-1024.svg"
fullbleed="$root/docs/brand/app-icon-fullbleed-1024.svg"
out="$root/App/Resources/Assets.xcassets/AppIcon.appiconset"
layer="$root/App/Resources/AppIcon.icon/Assets/icon.png"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

[[ -f "$svg" ]] || { echo "error: $svg not found" >&2; exit 1; }
mkdir -p "$out"

if command -v rsvg-convert >/dev/null 2>&1; then
  renderer="rsvg-convert"
  render() { rsvg-convert --width "$1" --height "$1" --keep-aspect-ratio "$svg" -o "$2"; }
  render_layer() { rsvg-convert --width 1024 --height 1024 "$fullbleed" -o "$layer"; }
else
  renderer="qlmanage + sips"
  qlmanage -t -s 1024 -o "$work" "$svg" >/dev/null 2>&1
  master="$work/$(basename "$svg").png"
  [[ -f "$master" ]] || { echo "error: qlmanage didn't render $svg" >&2; exit 1; }
  render() {
    if [[ "$1" == 1024 ]]; then cp "$master" "$2"
    else sips -z "$1" "$1" "$master" --out "$2" >/dev/null; fi
  }
  render_layer() {
    qlmanage -t -s 1024 -o "$work" "$fullbleed" >/dev/null 2>&1
    cp "$work/$(basename "$fullbleed").png" "$layer"
  }
fi
echo "Rendering app icon with $renderer"

rm -f "$out"/*.png
images=()
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((size * scale))
    suffix=""; [[ $scale == 2 ]] && suffix="@2x"
    name="icon_${size}x${size}${suffix}.png"
    render "$px" "$out/$name"
    images+=("    { \"idiom\" : \"mac\", \"scale\" : \"${scale}x\", \"size\" : \"${size}x${size}\", \"filename\" : \"$name\" }")
    echo "  $name ($px px)"
  done
done

{
  echo '{'
  echo '  "images" : ['
  (IFS=$'\n'; echo "${images[*]}" | sed '$!s/$/,/')
  echo '  ],'
  echo '  "info" : { "author" : "xcode", "version" : 1 }'
  echo '}'
} > "$out/Contents.json"
echo "Wrote $out"

mkdir -p "$(dirname "$layer")"
render_layer
echo "Wrote $layer"
