#!/usr/bin/env bash
# Builds usagebar.app with plain swiftc (no Xcode project, no SwiftPM),
# optimized for size and stripped.
#   ./build.sh            build -> dist/usagebar.app
#   ./build.sh --test     test build -> .build/test/usagebar.app (bundle id
#                         xyz.ashray.usagebar.test, loopback test hooks on;
#                         only for Tests/credential-paths.sh, never ship it)
# Apple silicon (arm64) only. OUT=<dir> changes the output dir.
# With MACOS_SIGNING_KEY (a PEM file) it signs with the release certificate in
# signing/, so macOS sees every release as the same app. Without it the build
# is ad-hoc signed and for local development only.
set -euo pipefail
root="$(cd "$(dirname "$0")" && pwd)"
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
swiftc -swift-version 6 -Osize -wmo -target arm64-apple-macos13.0 ${flags[@]+"${flags[@]}"} \
  -Xlinker -dead_strip -Xlinker -x \
  "$root"/Sources/*.swift -o "$app/Contents/MacOS/usagebar"
strip -x "$app/Contents/MacOS/usagebar"

if [[ -n "${MACOS_SIGNING_KEY:-}" ]]; then
  # rcodesign signs with a key file, so no keychain or Apple account is involved.
  tool=0.29.0
  tool_sha256=d98372d5524226ccf9dc0eda03d4e4f5826182dabb2fc3f2bd303ed9113a748d
  tools="$HOME/Library/Caches/apple-codesign-$tool"
  rcodesign="$tools/apple-codesign-$tool-macos-universal/rcodesign"
  if [[ ! -x "$rcodesign" ]]; then
    download="$(mktemp -d)"
    trap 'rm -rf "$download"' EXIT
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$download/tool.tar.gz" \
      "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F$tool/apple-codesign-$tool-macos-universal.tar.gz"
    echo "$tool_sha256  $download/tool.tar.gz" | shasum -a 256 -c - >/dev/null
    mkdir -p "$tools"
    tar -xzf "$download/tool.tar.gz" -C "$tools"
  fi
  certificate="$root/signing/release.pem"
  "$rcodesign" sign --pem-file "$MACOS_SIGNING_KEY" --pem-file "$certificate" "$app" >/dev/null 2>&1 ||
    { echo "rcodesign could not sign $app" >&2; exit 1; }
  leaf="$(/usr/bin/openssl x509 -in "$certificate" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')"
  codesign --verify --strict -R="identifier \"xyz.ashray.usagebar\" and certificate leaf = H\"$leaf\"" "$app"
  signed="release certificate"
else
  codesign --force --sign - "$app"
  signed="ad-hoc, for development only"
fi
codesign --verify --strict "$app"
echo "built $app ($(stat -f %z "$app/Contents/MacOS/usagebar") bytes, $signed)"
