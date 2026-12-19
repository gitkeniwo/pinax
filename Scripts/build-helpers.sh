#!/bin/bash
# Builds the external encoders Pinax ships (`cjpeg`, `jpegoptim`, `oxipng`,
# `pngquant`, and `cwebp`) as arm64 + x86_64 binaries that link nothing but
# system libraries.
#
#     Scripts/build-helpers.sh <out-dir>
#
# <out-dir> receives `cjpeg`, `jpegoptim`, `oxipng`, `pngquant`, `cwebp` and
# `licenses/`. A later run does nothing while this script is unchanged; remove
# <out-dir> to force a rebuild.
#
# Needs cmake, nasm (for the x86_64 SIMD code), cargo and rustup.

set -euo pipefail

[ $# -eq 1 ] || { echo "usage: Scripts/build-helpers.sh <out-dir>" >&2; exit 64; }

MOZJPEG_VERSION=4.1.5
MOZJPEG_SHA256=9fcbb7171f6ac383f5b391175d6fb3acde5e64c4c4727274eade84ed0998fcc1
JPEGOPTIM_VERSION=1.5.7
JPEGOPTIM_SHA256=2a445c03ec6cd9d0b2474ae2db039ff0a54554ebcf44e69e41d86c3e821dae92
OXIPNG_VERSION=10.2.1
OXIPNG_SHA256=460ccfcdcc9c3877b9f7fae1dfd4f2a3f93d3b2a2af3e3b62ca32b163f923cca
PNGQUANT_VERSION=3.0.3
PNGQUANT_SHA256=ddd8889a9c269ba454d0c5e4f7167948d55d77c4570b23f671809fd3a68b6822
LIBIMAGEQUANT_COMMIT=6e9805761851f1a8320380b9f563961f892ec6ba
LIBIMAGEQUANT_SHA256=d0167e69f9303029bd1df3ea728fe9e7a9c4b64050c266140b119443bd2da4b7
LIBWEBP_VERSION=1.6.0
LIBWEBP_SHA256=93a852c2b3efafee3723efd4636de855b46f9fe1efddd607e1f42f60fc8f2136
# The oldest macOS the app runs on.
export MACOSX_DEPLOYMENT_TARGET=14.0

TOOLS=(cjpeg jpegoptim oxipng pngquant cwebp)

step() { printf '\n==> %s\n' "$*"; }

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
STAMP="$(shasum -a 256 "$0" | cut -d' ' -f1)"
up_to_date=true
for tool in "${TOOLS[@]}"; do
  [ -x "$OUT/$tool" ] || { up_to_date=false; break; }
done
if [ "$up_to_date" = true ] && [ "$(cat "$OUT/stamp" 2>/dev/null)" = "$STAMP" ]; then
  echo "helpers in $OUT are up to date"
  exit 0
fi

for tool in cmake nasm cargo rustup; do
  command -v "$tool" >/dev/null || { echo "error: $tool not found" >&2; exit 1; }
done
rustup target add aarch64-apple-darwin x86_64-apple-darwin

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pinax-helpers.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# fetch <url> <sha256> <dest>: downloads, checks and unpacks into <dest>.
fetch() {
  local url="$1" sha256="$2" dest="$3"
  local archive="$WORK/$(basename "$dest").tar.gz"
  curl --fail --silent --show-error --location --retry 3 -o "$archive" "$url"
  echo "$sha256  $archive" | shasum -a 256 -c - >/dev/null
  mkdir -p "$dest"
  tar -xzf "$archive" -C "$dest" --strip-components 1
}

step "mozjpeg $MOZJPEG_VERSION"
fetch "https://github.com/mozilla/mozjpeg/archive/refs/tags/v$MOZJPEG_VERSION.tar.gz" "$MOZJPEG_SHA256" "$WORK/mozjpeg"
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
  mkdir -p "$WORK/mozjpeg-inc-$arch"
  cp "$WORK/mozjpeg/jpeglib.h" "$WORK/mozjpeg/jmorecfg.h" "$WORK/mozjpeg/jerror.h" \
    "$WORK/mozjpeg-$arch/jconfig.h" "$WORK/mozjpeg-inc-$arch/"
done
lipo -create "$WORK/mozjpeg-arm64/cjpeg-static" "$WORK/mozjpeg-x86_64/cjpeg-static" -output "$WORK/cjpeg.bin"

step "jpegoptim $JPEGOPTIM_VERSION"
fetch "https://github.com/tjko/jpegoptim/archive/refs/tags/v$JPEGOPTIM_VERSION.tar.gz" "$JPEGOPTIM_SHA256" "$WORK/jpegoptim"
for arch in arm64 x86_64; do
  processor="$arch"
  [ "$arch" = arm64 ] && processor=aarch64
  cmake -S "$WORK/jpegoptim" -B "$WORK/jpegoptim-$arch" -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$processor" \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DUSE_MOZJPEG=0 -DWITH_ARITH=1 \
    -DLIBJPEG_INCLUDE_DIR="$WORK/mozjpeg-inc-$arch" \
    -DLIBJPEG_LIBRARY="$WORK/mozjpeg-$arch/libjpeg.a" \
    -DCMAKE_C_FLAGS="-DHAVE_MOZJPEG=1" >/dev/null
  cmake --build "$WORK/jpegoptim-$arch" --target jpegoptim --parallel "$(sysctl -n hw.ncpu)" >/dev/null
done
lipo -create "$WORK/jpegoptim-arm64/jpegoptim" "$WORK/jpegoptim-x86_64/jpegoptim" -output "$WORK/jpegoptim.bin"

step "oxipng $OXIPNG_VERSION"
fetch "https://github.com/oxipng/oxipng/archive/refs/tags/v$OXIPNG_VERSION.tar.gz" "$OXIPNG_SHA256" "$WORK/oxipng"
for arch in aarch64 x86_64; do
  cargo build --quiet --release --locked --manifest-path "$WORK/oxipng/Cargo.toml" \
    --target "$arch-apple-darwin" --target-dir "$WORK/oxipng-target"
done
lipo -create \
  "$WORK/oxipng-target/aarch64-apple-darwin/release/oxipng" \
  "$WORK/oxipng-target/x86_64-apple-darwin/release/oxipng" -output "$WORK/oxipng.bin"

step "pngquant $PNGQUANT_VERSION"
fetch "https://github.com/kornelski/pngquant/archive/refs/tags/$PNGQUANT_VERSION.tar.gz" "$PNGQUANT_SHA256" "$WORK/pngquant"
fetch "https://github.com/ImageOptim/libimagequant/archive/$LIBIMAGEQUANT_COMMIT.tar.gz" "$LIBIMAGEQUANT_SHA256" "$WORK/pngquant/lib"
for arch in aarch64 x86_64; do
  cargo build --quiet --release --features static --manifest-path "$WORK/pngquant/Cargo.toml" \
    --target "$arch-apple-darwin" --target-dir "$WORK/pngquant-target"
done
lipo -create \
  "$WORK/pngquant-target/aarch64-apple-darwin/release/pngquant" \
  "$WORK/pngquant-target/x86_64-apple-darwin/release/pngquant" -output "$WORK/pngquant.bin"

step "cwebp (libwebp $LIBWEBP_VERSION)"
fetch "https://github.com/webmproject/libwebp/archive/refs/tags/v$LIBWEBP_VERSION.tar.gz" "$LIBWEBP_SHA256" "$WORK/libwebp"
for arch in arm64 x86_64; do
  processor="$arch"
  [ "$arch" = arm64 ] && processor=aarch64
  # External image libraries are disabled so cwebp links only system libraries;
  # it natively reads PAM (P7 RGB/RGBA) from stdin.
  cmake -S "$WORK/libwebp" -B "$WORK/libwebp-$arch" -Wno-dev \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$processor" \
    -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DBUILD_SHARED_LIBS=OFF \
    -DWEBP_LINK_STATIC=ON \
    -DWEBP_BUILD_CWEBP=ON \
    -DWEBP_BUILD_ANIM_UTILS=OFF \
    -DWEBP_BUILD_DWEBP=OFF \
    -DWEBP_BUILD_GIF2WEBP=OFF \
    -DWEBP_BUILD_IMG2WEBP=OFF \
    -DWEBP_BUILD_VWEBP=OFF \
    -DWEBP_BUILD_WEBPINFO=OFF \
    -DWEBP_BUILD_LIBWEBPMUX=OFF \
    -DWEBP_BUILD_WEBPMUX=OFF \
    -DWEBP_BUILD_EXTRAS=OFF \
    -DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_GIF=ON \
    -DCMAKE_DISABLE_FIND_PACKAGE_OpenGL=ON >/dev/null
  cmake --build "$WORK/libwebp-$arch" --target cwebp --parallel "$(sysctl -n hw.ncpu)" >/dev/null
done
lipo -create "$WORK/libwebp-arm64/cwebp" "$WORK/libwebp-x86_64/cwebp" -output "$WORK/cwebp.bin"

step "Licenses"
LICENSES="$WORK/licenses"
mkdir -p "$LICENSES"
cp "$WORK/mozjpeg/LICENSE.md" "$LICENSES/mozjpeg-LICENSE.md"
cp "$WORK/mozjpeg/README.ijg" "$LICENSES/mozjpeg-README.ijg"
{
  cat "$WORK/jpegoptim/COPYRIGHT"
  echo
  cat "$WORK/jpegoptim/LICENSE"
} > "$LICENSES/jpegoptim-COPYING"
cp "$WORK/oxipng/LICENSE" "$LICENSES/oxipng-LICENSE"
cp "$WORK/pngquant/COPYRIGHT" "$LICENSES/pngquant-COPYRIGHT"
cp "$WORK/libwebp/COPYING" "$LICENSES/libwebp-COPYING"
cp "$WORK/libwebp/PATENTS" "$LICENSES/libwebp-PATENTS"

collect_cargo_licenses() {
  local manifest="$1" out="$2"
  cargo metadata --format-version 1 --locked --manifest-path "$manifest" \
    --filter-platform aarch64-apple-darwin > "$WORK/metadata.json"
  python3 -I - "$WORK/metadata.json" > "$out" <<'PYTHON'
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
}

# The crates linked into oxipng and pngquant carry their own licenses.
collect_cargo_licenses "$WORK/oxipng/Cargo.toml" "$LICENSES/oxipng-dependencies.txt"
collect_cargo_licenses "$WORK/pngquant/Cargo.toml" "$LICENSES/pngquant-dependencies.txt"

cat > "$LICENSES/README.txt" <<NOTICE
Pinax ships five separate programs that it runs to encode and optimize images:

  cjpeg      from mozjpeg $MOZJPEG_VERSION    https://github.com/mozilla/mozjpeg/archive/refs/tags/v$MOZJPEG_VERSION.tar.gz
  jpegoptim  $JPEGOPTIM_VERSION               https://github.com/tjko/jpegoptim/archive/refs/tags/v$JPEGOPTIM_VERSION.tar.gz
  oxipng     $OXIPNG_VERSION                  https://github.com/oxipng/oxipng/archive/refs/tags/v$OXIPNG_VERSION.tar.gz
  pngquant   $PNGQUANT_VERSION                https://github.com/kornelski/pngquant/archive/refs/tags/$PNGQUANT_VERSION.tar.gz
             (libimagequant submodule:        https://github.com/ImageOptim/libimagequant/archive/$LIBIMAGEQUANT_COMMIT.tar.gz)
  cwebp      from libwebp $LIBWEBP_VERSION    https://github.com/webmproject/libwebp/archive/refs/tags/v$LIBWEBP_VERSION.tar.gz

This software is based in part on the work of the Independent JPEG Group.
jpegoptim and pngquant are licensed under the GNU General Public License v3 (or later);
their complete corresponding source code is available at the upstream URLs above.
All licenses and third-party dependency notices are in the files next to this one.
NOTICE

rm -rf "$OUT/licenses"
cp -R "$LICENSES" "$OUT/licenses"
for tool in "${TOOLS[@]}"; do
  cp "$WORK/$tool.bin" "$OUT/$tool"
  strip -x "$OUT/$tool"
  # lipo and strip leave the signature invalid; arm64 needs one to run.
  codesign --force --sign - "$OUT/$tool"
done

step "Checking"
for tool in "${TOOLS[@]}"; do
  archs="$(lipo -archs "$OUT/$tool")"
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || { echo "error: $tool is built for $archs" >&2; exit 1; }
  foreign="$(otool -arch all -L "$OUT/$tool" | grep '^	' | grep -v -e '/usr/lib/' -e '/System/Library/' || true)"
  [ -z "$foreign" ] || { echo "error: $tool links outside the system:" >&2; echo "$foreign" >&2; exit 1; }
done
"$OUT/cjpeg" -version
"$OUT/jpegoptim" --version
"$OUT/oxipng" --version
"$OUT/pngquant" --version
"$OUT/cwebp" -version
printf '%s\n' "$STAMP" > "$OUT/stamp"
