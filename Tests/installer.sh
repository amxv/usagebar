#!/usr/bin/env bash
# Drives docs/public/install.sh in a throwaway home with a throwaway
# certificate: update from an ad-hoc release (before 0.1.3), a second update,
# and refused downloads. Never touches the installed app, the Keychain or
# GitHub, and never opens the app.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL $*" >&2; exit 1; }
ok() { echo "ok   $*"; }

# A copy of the source with a certificate of its own.
source="$tmp/source"
mkdir -p "$source/docs/public" "$source/signing" "$tmp/home"
cp -R "$root/build.sh" "$root/Info.plist" "$root/Sources" "$source/"
/usr/bin/openssl req -new -x509 -newkey rsa:2048 -nodes -days 2 -subj '/CN=usagebar test' -keyout "$tmp/key.pem" \
  -out "$source/signing/release.pem" -addext extendedKeyUsage=critical,codeSigning \
  -addext keyUsage=critical,digitalSignature 2>/dev/null
leaf="$(/usr/bin/openssl x509 -in "$source/signing/release.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')"
sed "s/^certificate='.*'$/certificate='$leaf'/" "$root/docs/public/install.sh" >"$source/docs/public/install.sh"

pack() { # VERSION [ad-hoc]
  plutil -replace CFBundleShortVersionString -string "$1" "$source/Info.plist"
  MACOS_SIGNING_KEY="$([[ "${2:-}" == ad-hoc ]] || echo "$tmp/key.pem")" OUT="$tmp/$1" "$source/build.sh" >/dev/null
  tar -czf "$tmp/$1/usagebar-$1-macos-arm64.tar.gz" -C "$tmp/$1" usagebar.app
  (cd "$tmp/$1" && shasum -a 256 "usagebar-$1-macos-arm64.tar.gz" >"usagebar-$1-macos-arm64.tar.gz.sha256")
}
install() {
  HOME="$tmp/home" USAGEBAR_INSTALL_DIR='' USAGEBAR_NO_LAUNCH=1 USAGEBAR_VERSION="$1" \
    USAGEBAR_DOWNLOAD_URL="file://$tmp/$1" bash "$source/docs/public/install.sh" 2>&1
}
app="$tmp/home/Applications/usagebar.app"
version() { plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist"; }
refused() { # VERSION MESSAGE
  local said
  said="$(install "$1")" && fail "$1 was installed"
  [[ "$said" == *"$2"* && "$(version)" == 9.0.1 ]] || fail "$1: $said"
}

pack 0.1.2 ad-hoc; pack 9.0.0; pack 9.0.1; pack 9.0.2 ad-hoc
mkdir -p "$tmp/home/Applications"
cp -R "$tmp/0.1.2/usagebar.app" "$app"
install 9.0.0 >/dev/null && [[ "$(version)" == 9.0.0 ]] || fail "update from an ad-hoc release"
ok "updates an ad-hoc release"
install 9.0.1 >/dev/null && [[ "$(version)" == 9.0.1 ]] || fail "second update"
[[ "$(ls -A "$tmp/home/Applications")" == usagebar.app ]] || fail "left something behind"
ok "updates again and leaves nothing behind"
refused 9.0.2 "not signed with usagebar's release certificate"
ok "refuses an app without the certificate"
echo "0  x" >"$tmp/9.0.0/usagebar-9.0.0-macos-arm64.tar.gz.sha256"
refused 9.0.0 "checksum mismatch"
ok "refuses a wrong checksum"
rm -rf "$app"
install 9.0.1 >/dev/null && [[ "$(version)" == 9.0.1 ]] || fail "fresh install"
ok "installs from scratch"
echo "installer: all passed"
