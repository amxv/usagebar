#!/usr/bin/env bash
# Builds dist/usagebar.app with plain swiftc (no Xcode project, no SwiftPM),
# optimized for size, stripped and ad-hoc signed.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
app="$root/dist/usagebar.app"
arch="${ARCH:-$(uname -m)}"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$root/Info.plist" "$app/Contents/Info.plist"
swiftc -Osize -wmo -target "$arch-apple-macos13.0" \
  -Xlinker -dead_strip -Xlinker -x \
  "$root"/Sources/*.swift -o "$app/Contents/MacOS/usagebar"
strip -x "$app/Contents/MacOS/usagebar"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "built $app ($(stat -f %z "$app/Contents/MacOS/usagebar") bytes)"
