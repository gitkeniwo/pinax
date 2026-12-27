#!/bin/bash
# Builds the Release app with pinax-sync inside, in Contents/Helpers, so that
# the app installs and updates the tool itself.
#
#     Scripts/build-with-sync.sh <output folder>     # -> <folder>/PinaxApp.app
#
# Environment:
#   PINAX_SYNC_REPO      a checkout of the tool's repository. Required.
#   PINAX_SYNC_SCRATCH   SwiftPM scratch path for the tool.
#   PINAX_DERIVED_DATA   the app's derived data. Default .build/with-sync.
set -euo pipefail

repo="${PINAX_SYNC_REPO:?set it to a checkout of the repository of pinax-sync}"
[ $# -eq 1 ] || { echo "usage: Scripts/build-with-sync.sh <output folder>" >&2; exit 64; }
repo="$(cd "$repo" && pwd)"
mkdir -p "$1"
out="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."

derived="${PINAX_DERIVED_DATA:-$PWD/.build/with-sync}"
built="$(mktemp -d)"
trap 'rm -rf "$built"' EXIT
identifier=tech.gitkeniwo.pinax-sync

signed_as() { codesign -dvv "$1" 2>&1 | grep -E '^(Identifier|TeamIdentifier|CDHash)='; }

"$repo/Scripts/build-sync.sh" "$built"
# An unsigned tool would replace a signed one, and the Keychain would not know it.
codesign --verify --strict "$built/pinax-sync"
[[ "$(codesign -dvv "$built/pinax-sync" 2>&1)" =~ TeamIdentifier=[A-Z0-9]{10} ]] \
  || { echo "error: pinax-sync is not signed with a development identity" >&2; exit 1; }

xcodebuild -quiet -project PinaxApp/PinaxApp.xcodeproj -scheme PinaxApp -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" build
app="$out/PinaxApp.app"
rm -rf "$app"
ditto "$derived/Build/Products/Release/PinaxApp.app" "$app"

# The tool goes in as signed. Then the app is signed again, by whoever signed
# it, to seal it. Never --deep, which would sign the tool too.
mkdir -p "$app/Contents/Helpers"
cp "$built/pinax-sync" "$app/Contents/Helpers/pinax-sync"
identity="$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
codesign --force --sign "${identity:--}" --preserve-metadata=identifier,entitlements,flags "$app"

codesign --verify --strict --deep --verbose=2 "$app"
[ "$(signed_as "$built/pinax-sync")" = "$(signed_as "$app/Contents/Helpers/pinax-sync")" ] \
  || { echo "error: the tool's signature changed" >&2; exit 1; }
cmp "$built/pinax-sync" "$app/Contents/Helpers/pinax-sync"
signed_as "$app/Contents/Helpers/pinax-sync"
[[ "$(codesign -d -r- "$app/Contents/Helpers/pinax-sync" 2>&1)" == *"identifier \"$identifier\""* ]]
echo "Built $app with pinax-sync build $("$built/pinax-sync" --version)"
