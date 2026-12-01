#!/usr/bin/env bash
# Builds the release assets from a clean checkout, for Apple silicon only:
#   dist/release/usagebar-<version>-macos-arm64.tar.gz (+ .sha256)
# The version is CFBundleShortVersionString in Info.plist. Archives hold
# only usagebar.app, owned by root:wheel, with no extended attributes or
# AppleDouble files. Upload both files to the GitHub release vX.Y.Z.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
if [[ -n "$(git status --porcelain)" ]]; then
  echo "the working tree has changes; release assets are built from committed source only" >&2
  exit 1
fi
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
out="$root/dist/release"
rm -rf "$out"
mkdir -p "$out"
stage="$root/.build/release-arm64"
rm -rf "$stage"
OUT="$stage" ./build.sh
binary="$stage/usagebar.app/Contents/MacOS/usagebar"
[[ "$(lipo -archs "$binary")" == arm64 ]] || { echo "$binary is not arm64" >&2; exit 1; }
if strings -a "$binary" | grep -q -e /Users/ -e "$HOME" -e USAGEBAR_TEST; then
  echo "$binary contains a home path or a test hook" >&2
  exit 1
fi
asset="usagebar-$version-macos-arm64.tar.gz"
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel --no-xattrs --no-mac-metadata \
  -czf "$out/$asset" -C "$stage" usagebar.app
(cd "$out" && shasum -a 256 "$asset" > "$asset.sha256")
ls -l "$out"
cat "$out"/*.sha256
