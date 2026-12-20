#!/bin/sh
# Signs a packaged release's SHA256SUMS.txt for Glide's in-app updater, then checks the signature with updates.pub.
#   scripts/sign-release.sh [FOLDER]    FOLDER defaults to dist, as made by GLIDE_PACKAGE="$PWD/dist" ./build.sh
# The private key is read from the file named in GLIDE_UPDATE_KEY (default ~/.glide-release/updates.key).
set -eu
dist=${1:-}
case $dist in
  "") ;;
  /*) ;;
  *) dist="$PWD/$dist" ;;
esac
cd "$(dirname "$0")/.."
dist=${dist:-dist}
key=${GLIDE_UPDATE_KEY:-$HOME/.glide-release/updates.key}
sums="$dist/SHA256SUMS.txt"
fail() {
  echo "$1" >&2
  exit 1
}
[ -f updates.pub ] || fail "updates.pub is missing. Make the key pair once with: swift scripts/update-key.swift generate"
[ -f "$sums" ] || fail "$sums is missing. Package the release first: GLIDE_PACKAGE=\"\$PWD/$dist\" ./build.sh"
[ -f "$key" ] && [ ! -L "$key" ] || fail "No private key file at $key. Set GLIDE_UPDATE_KEY to its path."
[ "$(stat -f %u "$key")" = "$(id -u)" ] || fail "$key belongs to another user. Refusing to use it."
head -n 1 "$sums" | grep -Eq '^[0-9a-f]{64}  Glide-[0-9.]+-macos-(universal|arm64|x86_64)\.zip$' ||
  fail "The first line of $sums must name the zip; the updater reads only that line. Package with build.sh."
case $(stat -f %Lp "$key") in
  *00) ;;
  *) fail "$key can be read by other users. Run: chmod 600 \"$key\"" ;;
esac
tmp="$sums.sig.tmp"
trap 'rm -f "$tmp"' EXIT INT TERM HUP
UPDATE_SIGNING_KEY_FILE="$key" swift scripts/update-key.swift sign "$sums" >"$tmp"
swift scripts/update-key.swift verify "$sums" "$tmp" updates.pub >/dev/null ||
  fail "The new signature does not match updates.pub. The key and updates.pub are not a pair; nothing was signed."
mv "$tmp" "$sums.sig"
echo "Signed $sums.sig. Upload it with the zip, the dmg and SHA256SUMS.txt."
