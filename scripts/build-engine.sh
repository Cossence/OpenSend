#!/bin/bash
# Builds OpenMTP's MTP engine (Engine/kalam) as one universal kalam.dylib for
# Intel and Apple Silicon Macs, with libusb built from source for each.
#
# Needs: Xcode command line tools, Go, pkg-config (brew install go pkg-config).
# Output: Engine/build/kalam.dylib
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE="$ROOT/Engine/kalam"
WORK="$ROOT/Engine/build/work"
OUT="$ROOT/Engine/build"
LIBUSB_VERSION="1.0.29"
LIBUSB_SHA256="5977fc950f8d1395ccea9bd48c06b3f808fd3c2c961b44b0c2e6e29fc3a70a85"
MIN_MACOS="14.0"

command -v go >/dev/null || { echo "Go is missing: brew install go"; exit 1; }
command -v pkg-config >/dev/null || { echo "pkg-config is missing: brew install pkg-config"; exit 1; }
mkdir -p "$WORK"

# 1. libusb source (official release), verified by checksum.
TARBALL="$WORK/libusb-$LIBUSB_VERSION.tar.bz2"
if [[ ! -f "$TARBALL" ]]; then
  curl -fsSL -o "$TARBALL" \
    "https://github.com/libusb/libusb/releases/download/v$LIBUSB_VERSION/libusb-$LIBUSB_VERSION.tar.bz2"
fi
echo "$LIBUSB_SHA256  $TARBALL" | shasum -a 256 -c - >/dev/null \
  || { echo "libusb download doesn't match its checksum"; rm -f "$TARBALL"; exit 1; }

build_libusb() { # $1 = arm64 | x86_64
  local arch="$1" prefix="$WORK/libusb-$1"
  # Reuse only a build made at this path: pkg-config files hold absolute paths.
  [[ -f "$prefix/lib/libusb-1.0.a" ]] && grep -qxF "prefix=$prefix" "$prefix/lib/pkgconfig/libusb-1.0.pc" && return
  rm -rf "$WORK/src-$arch" && mkdir -p "$WORK/src-$arch"
  tar -xjf "$TARBALL" -C "$WORK/src-$arch" --strip-components 1
  (cd "$WORK/src-$arch" &&
    ./configure --quiet --prefix="$prefix" --host="$arch-apple-darwin" \
      --disable-shared --enable-static \
      CC="clang -arch $arch -mmacosx-version-min=$MIN_MACOS" &&
    make -s -j"$(sysctl -n hw.ncpu)" install >/dev/null)
}

build_engine() { # $1 = arm64 | x86_64
  local arch="$1" goarch
  [[ "$arch" == "x86_64" ]] && goarch=amd64 || goarch=arm64
  echo "Building engine for ${arch}…"
  (cd "$ENGINE" &&
    CGO_ENABLED=1 GOOS=darwin GOARCH="$goarch" \
    CC="clang -arch $arch -mmacosx-version-min=$MIN_MACOS" \
    PKG_CONFIG_PATH="$WORK/libusb-$arch/lib/pkgconfig" \
    CGO_LDFLAGS="-framework IOKit -framework CoreFoundation -framework Security -mmacosx-version-min=$MIN_MACOS" \
    go build -a -trimpath -buildmode=c-shared -ldflags "-s -w" -o "$WORK/kalam-$arch.dylib" .)
}

for arch in arm64 x86_64; do
  build_libusb "$arch"
  build_engine "$arch"
done

lipo -create "$WORK/kalam-arm64.dylib" "$WORK/kalam-x86_64.dylib" -output "$OUT/kalam.dylib"
install_name_tool -id "@rpath/kalam.dylib" "$OUT/kalam.dylib"
codesign --force --sign - "$OUT/kalam.dylib"
echo "Built $OUT/kalam.dylib"
lipo -info "$OUT/kalam.dylib"
