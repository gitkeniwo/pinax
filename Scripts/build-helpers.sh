#!/bin/bash
# Builds the external encoders Pinax ships, mozjpeg's `cjpeg` and `oxipng`,
# as arm64 + x86_64 binaries that link nothing but system libraries.
#
#     Scripts/build-helpers.sh <out-dir>
#
# <out-dir> receives `cjpeg`, `oxipng` and `licenses/`. A later run does
# nothing while this script is unchanged; remove <out-dir> to force a rebuild.
#
# Needs cmake, nasm (for the x86_64 SIMD code), cargo and rustup.

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: Scripts/build-helpers.sh <out-dir>" >&2; exit 64; }

MOZJPEG_VERSION=4.1.5
MOZJPEG_SHA256=9fcbb7171f6ac383f5b391175d6fb3acde5e64c4c4727274eade84ed0998fcc1
OXIPNG_VERSION=10.2.1
OXIPNG_SHA256=460ccfcdcc9c3877b9f7fae1dfd4f2a3f93d3b2a2af3e3b62ca32b163f923cca
# The oldest macOS the app runs on.
export MACOSX_DEPLOYMENT_TARGET=14.0

step() { printf '\n==> %s\n' "$*"; }

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
STAMP="$(shasum -a 256 "$0" | cut -d' ' -f1)"
if [ -x "$OUT/cjpeg" ] && [ -x "$OUT/oxipng" ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ]; then
  echo "helpers in $OUT are up to date"
  exit 0
fi

for tool in cmake nasm cargo rustup; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found" >&2; exit 1; }
done
rustup target add aarch64-apple-darwin x86_64-apple-darwin

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pinax-helpers.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# fetch <url> <sha256> <name>: downloads, checks and unpacks into $WORK/<name>.
fetch() {
  curl --fail --silent --show-error --location --retry 3 -o "$WORK/$3.tar.gz" "$1"
  echo "$2  $WORK/$3.tar.gz" | shasum -a 256 -c - >/dev/null
  mkdir "$WORK/$3"
  tar -xzf "$WORK/$3.tar.gz" -C "$WORK/$3" --strip-components 1
}

step "mozjpeg $MOZJPEG_VERSION"
fetch "https://github.com/mozilla/mozjpeg/archive/refs/tags/v$MOZJPEG_VERSION.tar.gz" "$MOZJPEG_SHA256" mozjpeg
for arch in arm64 x86_64; do
  processor="$arch"
  [ "$arch" = arm64 ] && processor=aarch64
  # PNG input is off so that nothing links against libpng.
  cmake -S "$WORK/mozjpeg" -B "$WORK/mozjpeg-$arch" -Wno-dev \
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$processor" \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DENABLE_SHARED=0 -DENABLE_STATIC=1 \
    -DPNG_SUPPORTED=0 -DWITH_TURBOJPEG=0 >/dev/null
  cmake --build "$WORK/mozjpeg-$arch" --target cjpeg-static --parallel "$(sysctl -n hw.ncpu)" >/dev/null
done
lipo -create "$WORK/mozjpeg-arm64/cjpeg-static" "$WORK/mozjpeg-x86_64/cjpeg-static" -output "$WORK/cjpeg"

step "oxipng $OXIPNG_VERSION"
fetch "https://github.com/oxipng/oxipng/archive/refs/tags/v$OXIPNG_VERSION.tar.gz" "$OXIPNG_SHA256" oxipng
for arch in aarch64 x86_64; do
  cargo build --quiet --release --locked --manifest-path "$WORK/oxipng/Cargo.toml" \
    --target "$arch-apple-darwin" --target-dir "$WORK/oxipng-target"
done
lipo -create \
  "$WORK/oxipng-target/aarch64-apple-darwin/release/oxipng" \
  "$WORK/oxipng-target/x86_64-apple-darwin/release/oxipng" -output "$WORK/oxipng.bin"

step "Licenses"
LICENSES="$WORK/licenses"
mkdir -p "$LICENSES"
cp "$WORK/mozjpeg/LICENSE.md" "$LICENSES/mozjpeg-LICENSE.md"
cp "$WORK/mozjpeg/README.ijg" "$LICENSES/mozjpeg-README.ijg"
cp "$WORK/oxipng/LICENSE" "$LICENSES/oxipng-LICENSE"
# The crates linked into oxipng carry their own licenses.
cargo metadata --format-version 1 --locked --manifest-path "$WORK/oxipng/Cargo.toml" \
  --filter-platform aarch64-apple-darwin > "$WORK/metadata.json"
python3 -I - "$WORK/metadata.json" > "$LICENSES/oxipng-dependencies.txt" <<'PYTHON'
import json, os, sys

metadata = json.load(open(sys.argv[1]))
packages = {p["id"]: p for p in metadata["packages"]}
nodes = {n["id"]: n for n in metadata["resolve"]["nodes"]}
root = metadata["resolve"]["root"]
linked, queue = set(), [root]
while queue:
    for dep in nodes[queue.pop()]["deps"]:
        normal = any(k["kind"] is None for k in dep["dep_kinds"])
        if normal and dep["pkg"] not in linked:
            linked.add(dep["pkg"])
            queue.append(dep["pkg"])
for package in sorted((packages[i] for i in linked), key=lambda p: p["name"]):
    folder = os.path.dirname(package["manifest_path"])
    print(f"=== {package['name']} {package['version']} ({package['license']}) ===\n")
    # Subfolders too: some crates vendor a C library with its own license.
    for parent, subfolders, names in os.walk(folder):
        subfolders.sort()
        for name in sorted(names):
            if name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE")):
                path = os.path.join(parent, name)
                print(open(path, encoding="utf-8", errors="replace").read().strip() + "\n")
PYTHON
cat > "$LICENSES/README" <<NOTICE
Pinax ships two separate programs that it runs to encode images:

  cjpeg   from mozjpeg $MOZJPEG_VERSION  https://github.com/mozilla/mozjpeg
  oxipng  $OXIPNG_VERSION                https://github.com/oxipng/oxipng

This software is based in part on the work of the Independent JPEG Group.
Their licenses are in the files next to this one.
NOTICE

rm -rf "$OUT/licenses"
cp -R "$LICENSES" "$OUT/licenses"
cp "$WORK/cjpeg" "$OUT/cjpeg"
cp "$WORK/oxipng.bin" "$OUT/oxipng"
strip -x "$OUT/cjpeg" "$OUT/oxipng"
# lipo and strip leave the signature invalid; arm64 needs one to run.
codesign --force --sign - "$OUT/cjpeg" "$OUT/oxipng"

step "Checking"
for tool in cjpeg oxipng; do
  archs="$(lipo -archs "$OUT/$tool")"
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || { echo "error: $tool is built for $archs" >&2; exit 1; }
  foreign="$(otool -arch all -L "$OUT/$tool" | grep '^	' | grep -v -e '/usr/lib/' -e '/System/Library/' || true)"
  [ -z "$foreign" ] || { echo "error: $tool links outside the system:" >&2; echo "$foreign" >&2; exit 1; }
done
"$OUT/cjpeg" -version
"$OUT/oxipng" --version
printf '%s\n' "$STAMP" > "$OUT/stamp"
