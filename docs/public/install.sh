#!/usr/bin/env bash
# Installs usagebar from its GitHub release:
#   curl -fsSL https://raw.githubusercontent.com/amxv/usagebar/main/install.sh | bash
# Downloads the archive for this Mac's CPU and its .sha256, stops unless the
# checksum matches, installs usagebar.app into ~/Applications and opens it.
# Options (environment variables):
#   USAGEBAR_VERSION=0.2.0       a specific release instead of the latest
#   USAGEBAR_INSTALL_DIR=<dir>   install somewhere other than ~/Applications
#   USAGEBAR_NO_LAUNCH=1         don't open it afterwards
#   USAGEBAR_DOWNLOAD_URL=<url>  fetch the release assets from here instead
#                                (a mirror or a local test server; needs USAGEBAR_VERSION)
set -euo pipefail

REPO="amxv/usagebar"
say() { printf '[usagebar] %s\n' "$*"; }
die() { printf '[usagebar] error: %s\n' "$*" >&2; exit 1; }

[[ "$(uname -s)" == Darwin ]] || die "usagebar is a macOS app"
major="$(sw_vers -productVersion | cut -d. -f1)"
(( major >= 13 )) || die "usagebar needs macOS 13 or later"
arch="$(uname -m)"
# A shell running under Rosetta reports x86_64 on Apple silicon.
[[ "$arch" == x86_64 && "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" == 1 ]] && arch=arm64
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || die "unsupported CPU: $arch"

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
asset="usagebar-$version-macos-$arch.tar.gz"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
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
codesign --verify --strict "$app" 2>/dev/null || die "usagebar.app's signature does not verify"

dir="${USAGEBAR_INSTALL_DIR:-$HOME/Applications}"
dest="$dir/usagebar.app"
mkdir -p "$dir"

# Quit only a copy running from this exact install path before replacing it.
was_running=0
for pid in $(pgrep -x usagebar || true); do
  if [[ "$(ps -o comm= -p "$pid" 2>/dev/null)" == "$dest/Contents/MacOS/usagebar" ]]; then
    was_running=1
    kill "$pid" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
  fi
done

stage="$dir/.usagebar.app.install.$$"
rm -rf "$stage"
ditto "$app" "$stage"
rm -rf "$dest"
mv "$stage" "$dest"
say "installed usagebar $version ($arch) to $dest"

if [[ "${USAGEBAR_NO_LAUNCH:-0}" != 1 ]]; then
  open "$dest"
  say "usagebar is running in the menu bar; turn on Start at Login from its menu"
elif (( was_running )); then
  say "the previous copy was quit; open $dest to start it again"
fi
