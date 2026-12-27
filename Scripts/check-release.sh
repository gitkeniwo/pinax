#!/bin/bash
# Checks the files of a release before they are published: that pinax-sync is
# among them and is what the app expects, how they are signed, and that they
# hold nothing of the machine or the repository they were built from.
#
#     Scripts/check-release.sh [--allow-adhoc] <version> <out-dir>
#
# <out-dir> is where Scripts/build-dist.sh and Scripts/render-tap.sh wrote.
# --allow-adhoc accepts builds without a certificate, to try this locally; CI
# refuses it.
#
# Environment:
#   PINAX_SYNC_REPO   where the tool's sources are, as owner/name or a path. Its
#                     last part must not appear in any binary. Required.
#
# Never prints a certificate's name, nor what it found of the above.

set -euo pipefail
export LC_ALL=C

ADHOC=
if [ "${1:-}" = --allow-adhoc ]; then
  [ -z "${GITHUB_ACTIONS:-}" ] || { echo "error: --allow-adhoc is not for CI" >&2; exit 64; }
  ADHOC=1
  shift
fi
[ $# -eq 2 ] || { echo "usage: Scripts/check-release.sh [--allow-adhoc] <version> <out-dir>" >&2; exit 64; }
VERSION="$1"
OUT="$2"
REPO="${PINAX_SYNC_REPO:?is needed to look for the name of the repository}"
REPO="${REPO%/}"
REPO="${REPO##*/}"
REPO="${REPO%.git}"
[ -n "$REPO" ] || { echo "error: PINAX_SYNC_REPO has no name in it" >&2; exit 64; }

FAILED=0
problem() { echo "error: $*" >&2; FAILED=1; }

APP_ZIP="$OUT/Pinax-$VERSION.zip"
CLI_ZIP="$OUT/pinax-cli-$VERSION.zip"
SYNC_ZIP="$OUT/pinax-sync-$VERSION.zip"
for zip in "$APP_ZIP" "$CLI_ZIP" "$SYNC_ZIP"; do
  [ -f "$zip" ] || problem "${zip##*/} is missing"
done
[ "$FAILED" -eq 0 ] || exit 1

# What is checked is what gets published, not what it was packed from.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ditto -x -k "$APP_ZIP" "$TMP/app"
ditto -x -k "$CLI_ZIP" "$TMP/cli"
ditto -x -k "$SYNC_ZIP" "$TMP/sync"
APP="$TMP/app/Pinax.app"
PLIST="$APP/Contents/Info.plist"
TOOL="$TMP/sync/pinax-sync"

# --- Assets --------------------------------------------------------------------
(cd "$OUT" && shasum -a 256 -c SHA256SUMS >/dev/null 2>&1) || problem "SHA256SUMS does not match the files"
for zip in "$APP_ZIP" "$CLI_ZIP" "$SYNC_ZIP"; do
  grep -qF "  ${zip##*/}" "$OUT/SHA256SUMS" || problem "SHA256SUMS does not list ${zip##*/}"
done
[ "$(ls -A "$TMP/sync")" = pinax-sync ] && [ -f "$TOOL" ] && [ ! -L "$TOOL" ] && [ -x "$TOOL" ] ||
  { problem "the pinax-sync zip must hold the tool and nothing else"; exit 1; }
[ ! -e "$APP/Contents/Helpers/pinax-sync" ] || problem "the app must not carry pinax-sync"

# --- Binaries ------------------------------------------------------------------
# check <name> <file> <identifier or empty> [<more codesign options>]
check() {
  local name="$1" file="$2" identifier="$3" signature authority archs
  shift 3
  archs=" $(lipo -archs "$file" 2>/dev/null || true) "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || problem "$name is not universal"

  codesign --verify --strict --all-architectures "$@" "$file" 2>/dev/null || problem "$name has no valid signature"
  signature="$(codesign -dvv "$file" 2>&1 || true)"
  if [ -n "$identifier" ] && ! grep -qxF "Identifier=$identifier" <<< "$signature"; then
    problem "$name is signed under another identifier"
  fi
  authority="$(sed -n 's/^Authority=//p' <<< "$signature")"
  if [ -z "$authority" ]; then
    [ -n "$ADHOC" ] || problem "$name is not signed with a certificate"
  fi
  case "$authority" in *@*) problem "the certificate of $name has an email address in its name" ;; esac
  case "$authority" in *"Apple Development"*) problem "$name is signed with a development certificate" ;; esac

  # GitHub's macOS runners build in /Users/runner.
  if { grep -aoE '/Users/[A-Za-z0-9._-]+' "$file" || true; } | grep -qvE '^/Users/(runner|Shared)$'; then
    problem "$name holds a path in someone's home folder"
  fi
  if grep -aqiF -e "$REPO" "$file"; then problem "$name holds the name of the repository of pinax-sync"; fi
}
check pinax-sync "$TOOL" tech.gitkeniwo.pinax-sync
check "the app" "$APP/Contents/MacOS/PinaxApp" ""
check "the pinax command" "$TMP/cli/bin/pinax" gitkeniwo.pinax
codesign --verify --deep --strict "$APP" 2>/dev/null || problem "the app bundle has no valid signature"
if grep -aqiF -e "$REPO" "$PLIST"; then problem "the app's Info.plist holds the name of the repository of pinax-sync"; fi

# --- What the app and Homebrew expect --------------------------------------------
told() { /usr/libexec/PlistBuddy -c "Print :PinaxSyncTool$1" "$PLIST" 2>/dev/null || true; }
SHA256="$(shasum -a 256 "$SYNC_ZIP" | cut -d' ' -f1)"
[ "$(told SHA256)" = "$SHA256" ] || problem "the app expects another pinax-sync zip"
[ "$(told URL)" = "https://github.com/gitkeniwo/pinax/releases/download/v$VERSION/${SYNC_ZIP##*/}" ] ||
  problem "the app looks for pinax-sync elsewhere"
BUILD="$("$TOOL" --version 2>/dev/null || true)"
[[ "$BUILD" =~ ^[1-9][0-9]*$ ]] || problem "pinax-sync has no build number"
[ "$(told Build)" = "$BUILD" ] || problem "the app expects another build of pinax-sync"
grep -qF "\"$SHA256\"" "$OUT/tap/Formula/pinax-sync.rb" 2>/dev/null || problem "the pinax-sync formula has another checksum"

[ "$FAILED" -eq 0 ] || exit 1
echo "The files of $VERSION passed; pinax-sync is build $BUILD."
