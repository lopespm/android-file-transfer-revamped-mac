#!/bin/bash
# Build libusb and patched libmtp into Vendor/, rewriting
# install names to @rpath so the app is self-contained (no Homebrew needed).
set -euo pipefail
cd "$(dirname "$0")/.."

export PATH="/opt/homebrew/bin:$PATH"
if ! command -v brew >/dev/null; then echo "Homebrew not found" >&2; exit 1; fi
brew list --versions libmtp libusb pkgconf >/dev/null 2>&1 || brew install libmtp libusb pkgconf

mkdir -p Vendor/include
bash scripts/build-libusb.sh
cp -L "$(brew --prefix libmtp)/include/libmtp.h" Vendor/include/libmtp.h

# Keep the cancellation fix when refreshing Homebrew dependencies.
./scripts/build-patched-libmtp.sh

echo "Vendored:"
otool -L Vendor/libmtp.9.dylib
otool -L Vendor/libusb-1.0.0.dylib
