#!/usr/bin/env bash
# Installs usagebar from its GitHub release:
#   curl -fsSL https://usagebar.ashray.xyz/install.sh | bash
# Run it again to update. Apple silicon Macs only. Downloads the arm64 archive
# and its .sha256, stops unless the checksum matches and the app is signed with
# usagebar's own certificate, installs usagebar.app into ~/Applications and
# opens it. That certificate never changes, so macOS sees every update as the
# same app. It is not notarization; curl and tar add no quarantine mark.
# Options (environment variables):
#   USAGEBAR_VERSION=0.2.0       a specific release (0.1.3 or later) instead of the latest
#   USAGEBAR_INSTALL_DIR=<dir>   install somewhere other than ~/Applications
#   USAGEBAR_NO_LAUNCH=1         don't open it afterwards
#   USAGEBAR_DOWNLOAD_URL=<url>  fetch the release assets from here instead
#                                (a mirror or a local test server; needs USAGEBAR_VERSION)
set -euo pipefail

REPO="amxv/usagebar"
app_id=xyz.ashray.usagebar
# SHA-1 of the release certificate. scripts/provision-signing.mjs writes it here.
certificate='9fee80e976727951bfe8e26753914fcc9d53e554'
say() { printf '[usagebar] %s\n' "$*"; }
die() { printf '[usagebar] error: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || die "usagebar is a macOS app"
major="$(sw_vers -productVersion | cut -d. -f1)"
(( major >= 13 )) || die "usagebar needs macOS 13 or later"
# hw.optional.arm64 is 1 on Apple silicon, also in a shell running under Rosetta.
[[ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]] \
  || die "usagebar runs on Apple silicon Macs only; nothing was installed"

version="${USAGEBAR_VERSION:-}"
version="${version#v}"
if [[ -z "$version" ]]; then
  [[ -z "${USAGEBAR_DOWNLOAD_URL:-}" ]] || die "USAGEBAR_DOWNLOAD_URL needs USAGEBAR_VERSION"
  latest="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")" \
    || die "could not look up the latest release"
  version="${latest##*/tag/v}"
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no usable release version (got '$version')"
base="${USAGEBAR_DOWNLOAD_URL:-https://github.com/$REPO/releases/download/v$version}"
asset="usagebar-$version-macos-arm64.tar.gz"

tmp="$(mktemp -d)"
swap=''
cleanup() {
  # An interruption must not lose the installed app.
  if [[ -n "$swap" && -d "$swap/previous.app" && ! -e "$dest" ]]; then mv "$swap/previous.app" "$dest"; fi
  rm -rf "$tmp" ${swap:+"$swap"}
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
fetch() { curl -fsSL --retry 3 --connect-timeout 15 --max-time 600 -o "$2" "$1"; }
say "downloading $asset"
fetch "$base/$asset" "$tmp/$asset" || die "download failed: $base/$asset"
fetch "$base/$asset.sha256" "$tmp/$asset.sha256" || die "download failed: $base/$asset.sha256"
expected="$(awk 'NR == 1 { print $1 }' "$tmp/$asset.sha256")"
actual="$(shasum -a 256 "$tmp/$asset" | awk '{ print $1 }')"
[[ -n "$expected" && "$expected" == "$actual" ]] || die "checksum mismatch for $asset; nothing was installed"
say "checksum ok ($actual)"

mkdir "$tmp/unpacked"
tar -xzf "$tmp/$asset" -C "$tmp/unpacked"
app="$tmp/unpacked/usagebar.app"
[[ -d "$app" ]] || die "the archive has no usagebar.app"
# The checksum only shows that the download is complete. The certificate shows who built it.
verify() {
  codesign --verify --strict -R="identifier \"$app_id\" and certificate leaf = H\"$certificate\"" "$1" 2>/dev/null
}
verify "$app" || die "usagebar.app is not signed with usagebar's release certificate; nothing was installed"
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]] \
  || die "the archive does not contain usagebar $version"

dir="${USAGEBAR_INSTALL_DIR:-$HOME/Applications}"
dest="$dir/usagebar.app"
mkdir -p "$dir"
[[ ! -L "$dest" ]] || die "$dest is a symlink; nothing was installed"
if [[ -d "$dest" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist" 2>/dev/null)" == "$app_id" ]] \
    || die "$dest is another app; nothing was installed"
  # What macOS itself compares before it treats an update as the same app. Releases before 0.1.3 were
  # ad-hoc signed and have no fixed identity.
  identity="$(codesign -d -r- "$dest" 2>/dev/null | sed -n 's/^designated => //p')"
  [[ -z "$identity" ]] || codesign --verify --strict -R="$identity" "$app" 2>/dev/null \
    || die "the new usagebar.app is signed differently from the installed one; nothing was replaced"
fi
swap="$(mktemp -d "$dir/.usagebar-install.XXXXXXXX")"
ditto "$app" "$swap/usagebar.app"

# Quit only a copy running from this exact install path before replacing it.
was_running=0
for pid in $(pgrep -x usagebar || true); do
  if [[ "$(ps -o comm= -p "$pid" 2>/dev/null)" == "$dest/Contents/MacOS/usagebar" ]]; then
    was_running=1
    kill "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    ! kill -0 "$pid" 2>/dev/null || die "the running usagebar did not quit; nothing was replaced"
  fi
done

if [[ -d "$dest" ]]; then mv "$dest" "$swap/previous.app"; fi
if ! mv "$swap/usagebar.app" "$dest" || ! verify "$dest"; then
  rm -rf "$dest" # cleanup puts the previous version back
  die "could not install; the previous version was put back"
fi
say "installed usagebar $version to $dest"

if [[ "${USAGEBAR_NO_LAUNCH:-0}" != 1 ]]; then
  open "$dest"
  say "usagebar is running in the menu bar; turn on Start at Login from its menu"
elif (( was_running )); then
  say "the previous copy was quit; open $dest to start it again"
fi
