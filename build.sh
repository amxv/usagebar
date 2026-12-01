#!/usr/bin/env bash
# Builds usagebar.app with plain swiftc (no Xcode project, no SwiftPM),
# optimized for size, stripped and ad-hoc signed.
#   ./build.sh            release build -> dist/usagebar.app
#   ./build.sh --test     test build -> .build/test/usagebar.app (bundle id
#                         xyz.ashray.usagebar.test, loopback test hooks on;
#                         only for Tests/credential-paths.sh, never ship it)
# ARCH=x86_64 cross-builds for Intel; OUT=<dir> changes the output dir.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
arch="${ARCH:-$(uname -m)}"
flags=()
if [[ "${1:-}" == "--test" ]]; then
  out="${OUT:-$root/.build/test}"
  flags=(-D USAGEBAR_TESTS)
else
  out="${OUT:-$root/dist}"
fi
app="$out/usagebar.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$root/Info.plist" "$app/Contents/Info.plist"
if [[ ${#flags[@]} -gt 0 ]]; then
  plutil -replace CFBundleIdentifier -string xyz.ashray.usagebar.test "$app/Contents/Info.plist"
fi
swiftc -Osize -wmo -target "$arch-apple-macos13.0" ${flags[@]+"${flags[@]}"} \
  -Xlinker -dead_strip -Xlinker -x \
  "$root"/Sources/*.swift -o "$app/Contents/MacOS/usagebar"
strip -x "$app/Contents/MacOS/usagebar"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "built $app ($(stat -f %z "$app/Contents/MacOS/usagebar") bytes)"
