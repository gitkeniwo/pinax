#!/bin/bash
# Renders the selectable Dock icons listed in Design/AppIcon/dock-icons.json
# into PinaxApp/PinaxApp/Assets.xcassets/DockIcons/DockIcon-<id>.imageset
# (one 1024 px image each) and 128 px preview thumbnails into
# PinaxApp/PinaxApp/Assets.xcassets/DockIconPreviews/DockIconPreview-<id>.imageset.
# The entry marked "bundle" is the app's own icon and is made by
# make-app-icon.sh instead. Image sets no longer listed are removed.
#
# Needs node and rsvg-convert (brew install librsvg). Run from anywhere:
#     Scripts/make-dock-icons.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICON="$ROOT/Design/AppIcon"
DIR="$ROOT/PinaxApp/PinaxApp/Assets.xcassets/DockIcons"
PREVIEW_DIR="$ROOT/PinaxApp/PinaxApp/Assets.xcassets/DockIconPreviews"
command -v rsvg-convert >/dev/null || { echo "error: rsvg-convert not found (brew install librsvg)" >&2; exit 1; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$DIR" "$PREVIEW_DIR"
printf '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' > "$DIR/Contents.json"
printf '{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' > "$PREVIEW_DIR/Contents.json"
ids=$(node -e 'for (const i of require(process.argv[1]).icons) if (!i.bundle) console.log(i.id)' "$ICON/dock-icons.json")
for set in "$DIR"/DockIcon-*.imageset; do
  [ -e "$set" ] || continue
  id="${set##*/DockIcon-}"; id="${id%.imageset}"
  grep -qx "$id" <<<"$ids" || { rm -rf "$set"; echo "removed DockIcon-$id"; }
done
for set in "$PREVIEW_DIR"/DockIconPreview-*.imageset; do
  [ -e "$set" ] || continue
  id="${set##*/DockIconPreview-}"; id="${id%.imageset}"
  grep -qx "$id" <<<"$ids" || { rm -rf "$set"; echo "removed DockIconPreview-$id"; }
done
for id in $ids; do
  set="$DIR/DockIcon-$id.imageset"; mkdir -p "$set"
  preview_set="$PREVIEW_DIR/DockIconPreview-$id.imageset"; mkdir -p "$preview_set"
  node "$ICON/generate-svg.js" "$ICON/variants/$id.json" "$TMP/$id.svg"
  rsvg-convert -w 1024 -h 1024 "$TMP/$id.svg" -o "$set/$id.png"
  rsvg-convert -w 128 -h 128 "$TMP/$id.svg" -o "$preview_set/$id.png"
  printf '{\n  "images" : [\n    {\n      "filename" : "%s.png",\n      "idiom" : "universal",\n      "scale" : "2x"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' "$id" > "$set/Contents.json"
  printf '{\n  "images" : [\n    {\n      "filename" : "%s.png",\n      "idiom" : "universal",\n      "scale" : "2x"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n' "$id" > "$preview_set/Contents.json"
  echo "DockIcon-$id 1024px + DockIconPreview-$id 128px"
done
