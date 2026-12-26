#!/bin/bash
# Build the vendored LGPL libmtp with bounded USB cancellation cleanup.
# Full upstream source and our patch are shipped in Vendor/ for reproducibility.
set -euo pipefail
cd "$(dirname "$0")/.."
PROJECT_ROOT="$PWD"
export PATH="/opt/homebrew/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=14.0

SOURCE_ARCHIVE="$PROJECT_ROOT/Vendor/sources/libmtp-1.1.23.tar.gz"
EXPECTED_SHA=74a2b6e8cb4a0304e95b995496ea3ac644c29371649b892b856e22f12a0bdeed
ACTUAL_SHA="$(shasum -a 256 "$SOURCE_ARCHIVE" | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    echo "libmtp source archive checksum mismatch" >&2
    exit 1
fi
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/android-file-transfer-revamped-libmtp.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

tar -xzf "$SOURCE_ARCHIVE" -C "$BUILD_DIR"
cd "$BUILD_DIR/libmtp-1.1.23"
patch -p1 < "$PROJECT_ROOT/Vendor/patches/libmtp-bounded-cancellation.patch"
./configure --disable-static --disable-mtpz --disable-doxygen
make -C src -j4

# Compile the actual patched native functions with simulated USB responses.
# Dead stripping excludes unrelated libmtp entry points from this test binary.
clang -O2 -ffunction-sections -Wno-deprecated-declarations -I. -Isrc \
    $(pkg-config --cflags libusb-1.0) \
    "$PROJECT_ROOT/scripts/tests/libmtp-cancellation.c" \
    -Wl,-dead_strip $(pkg-config --libs libusb-1.0) -o "$BUILD_DIR/cancellation-test"
"$BUILD_DIR/cancellation-test"

DESTINATION="$PROJECT_ROOT/Vendor/libmtp.9.dylib"
if [ -f "$DESTINATION" ]; then chmod u+w "$DESTINATION"; fi
cp src/.libs/libmtp.9.dylib "$DESTINATION"
chmod +w "$DESTINATION"
USB_DEPENDENCY="$(otool -L "$DESTINATION" | awk '/libusb-1.0.*dylib/ {print $1; exit}')"
install_name_tool -id '@rpath/libmtp.9.dylib' "$DESTINATION"
install_name_tool -change "$USB_DEPENDENCY" '@rpath/libusb-1.0.0.dylib' "$DESTINATION"
codesign --force --sign - "$DESTINATION"
echo "Built libmtp 1.1.23 with bounded cancellation."
