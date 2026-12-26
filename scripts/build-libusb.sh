#!/bin/bash
# Keep the USB dependency compatible with the project's deployment target.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
archive="Vendor/sources/libusb-1.0.30.tar.bz2"
expected=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
echo "$expected  $archive" | shasum -a 256 -c -
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xjf "$archive" -C "$work"
cd "$work/libusb-1.0.30"
export MACOSX_DEPLOYMENT_TARGET=14.0
# The current SDK exposes pipe2, which is unavailable on macOS 14.
ac_cv_func_pipe2=no ./configure --disable-static
make -C libusb -j4
library=libusb/.libs/libusb-1.0.0.dylib
install_name_tool -id '@rpath/libusb-1.0.0.dylib' "$library"
codesign --force --sign - "$library"
if [ -f "$root/Vendor/libusb-1.0.0.dylib" ]; then chmod u+w "$root/Vendor/libusb-1.0.0.dylib"; fi
cp "$library" "$root/Vendor/"
cp libusb/libusb.h "$root/Vendor/include/"
cp COPYING "$root/Vendor/libusb-COPYING"
