#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for lib in Vendor/*.dylib; do
  target="$work/${lib##*/}"
  cp "$lib" "$target"
  chmod u+w "$target"
  codesign --force --sign - "$target"
done
clang -Wall -I CLibMTP/src -I CLibMTP/include -I Vendor/include \
  scripts/tests/transfer-safety.c "$work/libmtp.9.dylib" -Wl,-rpath,"$work" -o "$work/check"
(cd "$work" && ./check)
