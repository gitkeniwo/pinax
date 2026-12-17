#!/bin/sh
# Source rules: code patterns that must (or must not) appear in specific
# files, because each guards behaviour a rendering test cannot see cheaply.
# Runs in a second; needs only POSIX sh, awk and sed.
#
#     Scripts/lint-source-rules.sh
#
# Output is `file:line: [rule-id] message` per violation; exit 1 if any.
# Comment lines (`//`) are never scanned, so a comment may name an API.
#
# Allowing a legitimate exception, with a reason, in the Swift source:
#     // lint-allow: <rule-id> <reason>        on the offending line or the line above it
#     // lint-allow-file: <rule-id> <reason>   anywhere in the file, for every line of it
# These apply to `forbid` rules only. The `only_at` rules (object DELETE and
# If-Match placement) ignore both markers on purpose: they protect users'
# stored files and have no exceptions.
#
# Adding a rule: one `forbid`, `require` or `require_in_block` call below,
# with a rule id, the file(s), and a message saying what breaks.

cd "$(dirname "$0")/.." || exit 2
fail=0

report() { printf '%s\n' "$1"; fail=1; }

# forbid <rule> <message> <fixed-string> <file>...   (pattern must not occur in code lines)
forbid() {
  rule=$1; msg=$2; pat=$3; shift 3
  for f in "$@"; do
    [ -f "$f" ] || { report "$f:1: [$rule] file not found; update Scripts/lint-source-rules.sh"; continue; }
    PAT=$pat awk -v rule="$rule" -v msg="$msg" -v file="$f" '
      BEGIN { pat = ENVIRON["PAT"] }
      { lines[NR] = $0; if (index($0, "lint-allow-file: " rule) > 0) skip = 1 }
      END {
        if (skip) exit 0
        for (i = 1; i <= NR; i++) {
          l = lines[i]
          if (l ~ /^[ \t]*\/\//) continue
          if (index(l, pat) == 0) continue
          if (index(l, "lint-allow: " rule) > 0) continue
          if (i > 1 && index(lines[i-1], "lint-allow: " rule) > 0) continue
          printf "%s:%d: [%s] %s (found `%s`)\n", file, i, rule, msg, pat
          bad = 1
        }
        exit bad
      }' "$f" || fail=1
  done
}

# count_code <fixed-string> <file>: code lines (not comments) containing it
count_code() {
  PAT=$1 awk 'BEGIN { p = ENVIRON["PAT"] } !/^[ \t]*\/\// && index($0, p) { n++ } END { print n + 0 }' "$2"
}

# require <rule> <message> <fixed-string> <file>   (at least one code line has it)
require() {
  [ -f "$4" ] || { report "$4:1: [$1] file not found; update Scripts/lint-source-rules.sh"; return; }
  [ "$(count_code "$3" "$4")" -ge 1 ] || report "$4:1: [$1] $2 (missing \`$3\`)"
}

# exactly <rule> <message> <fixed-string> <n> <file>
exactly() {
  [ -f "$5" ] || { report "$5:1: [$1] file not found; update Scripts/lint-source-rules.sh"; return; }
  got=$(count_code "$3" "$5")
  [ "$got" -eq "$4" ] || report "$5:1: [$1] $2 (expected $4 of \`$3\`, found $got)"
}

# block <file> <start-marker> <end-marker>: the code lines between two markers
block() {
  S=$2 E=$3 awk 'BEGIN { s = ENVIRON["S"]; e = ENVIRON["E"] }
    !on && index($0, s) { on = 1; next }
    on && index($0, e) { exit }
    on && !/^[ \t]*\/\// { print }' "$1"
}

GALLERY=Sources/PinaxUI/Gallery

# --- Grid hover -------------------------------------------------------------
# A per-cell hover handler made every cell re-render on pointer moves and broke
# the grid's fade-hold (measured: 5 of 5 cases). Each grid tracks the pointer
# once and names the cell under it from the cell frames (GridHoverState).
# Views with one row or header per group, no asset cells, may hover; they carry
# `lint-allow-file: grid-no-cell-hover`.
for f in "$GALLERY"/*.swift; do
  for pat in 'isHovering' 'onHover ' 'onHover(' 'onHover{' 'NSTrackingArea'; do
    forbid grid-no-cell-hover \
      "no per-cell hover state in gallery sources: a grid tracks the pointer once (onContinuousHover + GridHoverState)" \
      "$pat" "$f"
  done
done
for f in "$GALLERY"/*.swift; do
  case $f in
    "$GALLERY"/AssetGridView.swift | "$GALLERY"/OrphanView.swift) ;;
    *) forbid grid-one-pointer-tracker \
         "onContinuousHover belongs to the two grids only, each reporting to one GridHoverState" \
         'onContinuousHover' "$f" ;;
  esac
done
for f in "$GALLERY/AssetGridView.swift" "$GALLERY/OrphanView.swift"; do
  exactly grid-one-pointer-tracker "each grid has exactly one pointer tracker" 'onContinuousHover' 1 "$f"
  require grid-one-pointer-tracker "the grid owns its hover state" '@State private var hover = GridHoverState()' "$f"
  exactly grid-one-pointer-tracker "the grid passes its hover state to its cells once" 'hover: hover' 1 "$f"
  require grid-one-pointer-tracker "the tracker reports the pointer to the state" 'hover.pointer(at: point, in:' "$f"
  require grid-one-pointer-tracker "the hover clears when the pointer leaves" 'case .ended: hover.clear()' "$f"
done

# --- Replace is click-only --------------------------------------------------
# Return or a letter key must not start a replace: it overwrites the stored
# image. The popover buttons take their shortcut from the action alone
# (ImageAction.keyboardShortcut, which is nil for replace).
for f in "$GALLERY/LibrarySelectionInspector.swift" "$GALLERY/InspectorOptimizeBand.swift"; do
  forbid replace-click-only "Replace/Measure buttons take no default action or fixed shortcut" '.defaultAction' "$f"
  forbid replace-click-only "Replace/Measure buttons take no default action or fixed shortcut" '.keyboardShortcut(.return' "$f"
  forbid replace-click-only "Replace/Measure buttons take no default action or fixed shortcut" '.keyboardShortcut("' "$f"
done

# --- Credentials form -------------------------------------------------------
# The secret access key is the only masked field, the access key ID is plain
# text, and there is no reveal toggle: a leaked secret is not recoverable.
CRED=Sources/PinaxUI/Settings/BackendsSettingsPane.swift
cred=$(block "$CRED" 'private struct BackendCredentialsControls' 'struct BackendPicGoImportControls')
if [ -z "$cred" ]; then
  report "$CRED:1: [credentials-secure-field] BackendCredentialsControls block not found; update Scripts/lint-source-rules.sh"
else
  n=$(printf '%s\n' "$cred" | grep -c 'SecureField(')
  [ "$n" -eq 1 ] && printf '%s\n' "$cred" | grep -q 'SecureField("Secret access key"' ||
    report "$CRED:1: [credentials-secure-field] the credentials form needs exactly one SecureField, labelled \"Secret access key\""
  n=$(printf '%s\n' "$cred" | grep -c 'TextField(')
  [ "$n" -eq 1 ] && printf '%s\n' "$cred" | grep -q 'TextField("Access key ID"' ||
    report "$CRED:1: [credentials-secure-field] the credentials form needs exactly one plain TextField, labelled \"Access key ID\""
  ! printf '%s\n' "$cred" | grep -q 'Toggle(' ||
    report "$CRED:1: [credentials-secure-field] the credentials form must not offer a reveal Toggle"
fi

# --- Menu bar ---------------------------------------------------------------
# The panel's refresh point is the panel's own, not .onAppear; the label gets
# the live activity so the icon shows copied/failed states.
APP=PinaxApp/PinaxApp/PinaxAppApp.swift
forbid menubar-scene-wiring ".onAppear in the App scene fires at the wrong time for the menu bar panel" '.onAppear' "$APP"
require menubar-scene-wiring "the menu bar label must be given the live activity" 'activity: app.menuBarActivity' "$APP"
require menubar-scene-wiring "the menu bar panel uses the window style" '.menuBarExtraStyle(.window)' "$APP"

# Clipboard.copy must call the hook that shows the copied check on the icon.
grep -A6 'static func copy' Sources/PinaxUI/AppLifecycle/PasteboardUploads.swift | grep -q 'onCopy?()' ||
  report "Sources/PinaxUI/AppLifecycle/PasteboardUploads.swift:1: [clipboard-copy-hook] Clipboard.copy must call onCopy?() after writing, or the menu bar icon never shows the copied state"

# --- Drop zone cards under the edge blur ---------------------------------------
# The cards blur through a layer effect, which never makes an AppKit view inside
# it (enabled or not): SwiftUI draws a yellow placeholder there instead. The
# command-line build has no compiled shader, so tests cannot see it. Status
# rings are lifted out of the card (DropZoneStatusRingLift.swift); switches are
# drawn by DropZoneSwitchStyle.
DZ=Sources/PinaxUI/DropZone
for f in "$DZ/DropZoneCards.swift" "$DZ/CompressZoneCards.swift" "$DZ/ShelfCellView.swift" \
  "$DZ/DropZoneReview.swift"; do
  forbid dropzone-card-no-appkit "a status ring in a card goes through dropZoneStatusRing(_:id:)" \
    'StatusRingView(' "$f"
  forbid dropzone-card-no-appkit "a switch in a card uses DropZoneSwitchStyle" '.toggleStyle(.switch)' "$f"
done
for f in "$DZ/DropZoneView.swift" "$DZ/CompressZoneView.swift"; do
  exactly dropzone-card-no-appkit "each list's thumbnail cards draw their lifted rings" \
    '.dropZoneStatusRings()' 2 "$f"
done

# src_hits <pattern>...: "path:line" (path relative to Sources/) for every code
# line, in any Swift file under Sources/, that contains one of the fixed strings.
# Comment lines are skipped; a line is listed once however many patterns it has.
src_hits() {
  pats=$(printf '%s\n' "$@")
  find Sources -name '*.swift' | LC_ALL=C sort | while IFS= read -r f; do
    PATS=$pats awk -v file="${f#Sources/}" '
      BEGIN { n = split(ENVIRON["PATS"], p, "\n") }
      /^[ \t]*\/\// { next }
      { for (i = 1; i <= n; i++) if (index($0, p[i]) > 0) { printf "%s:%d\n", file, FNR; break } }' "$f"
  done
}

# only_at <rule> <message> <expected-file> <hits>: exactly one hit, in the expected file.
# Deliberately ignores lint-allow and lint-allow-file: these rules take no exceptions.
only_at() {
  [ -f "Sources/$3" ] || { report "Sources/$3:1: [$1] file not found; update Scripts/lint-source-rules.sh"; return; }
  if [ -z "$4" ]; then
    report "Sources/$3:1: [$1] $2 (found no use at all; if the code moved, update Scripts/lint-source-rules.sh)"
  elif [ "$(printf '%s\n' "$4" | wc -l | tr -d ' ')" -ne 1 ] || [ "${4%%:*}" != "$3" ]; then
    printf '%s\n' "$4" | while IFS= read -r h; do
      printf '%s\n' "Sources/$h: [$1] $2 (allowed only in $3)"
    done
    fail=1
  fi
}

# --- Deleting and overwriting stored objects ---------------------------------
# These rules protect users' stored files, so each use lives in one place.
# Object DELETE: the HTTP verb, the multi-delete call and the bucket calls
# appear only in S3ObjectDeleter, which is the code path that carries the
# deletion safeguards.
only_at object-delete-one-place \
  "object DELETE may be issued only by S3ObjectDeleter" \
  CatalogCore/Upload/S3ObjectDeleter.swift \
  "$(src_hits '"DELETE"' 'DeleteObjects' '?delete' 'DeleteBucket')"

# Overwrite: only CatalogOptimize passes `ifMatch:` (outside the uploaders, which
# declare it), and only S3Uploader writes the If-Match header, so an existing
# object is replaced only conditionally and only by the optimize flow.
only_at overwrite-if-match-callers \
  "only CatalogOptimize may pass ifMatch:" \
  CatalogCore/Optimize/CatalogOptimize.swift \
  "$(src_hits 'ifMatch:' | grep -Ev 'Uploader\.swift:[0-9]+$')"
only_at overwrite-if-match-header \
  "only S3Uploader may set the If-Match header" \
  CatalogCore/Upload/S3Uploader.swift \
  "$(src_hits '"If-Match"')"

if [ "$fail" -ne 0 ]; then
  echo "lint-source-rules: FAILED (see Scripts/lint-source-rules.sh for the rules and how to allow an exception)" >&2
  exit 1
fi
echo "lint-source-rules: ok"
