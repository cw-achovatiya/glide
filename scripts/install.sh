#!/bin/sh
# Installs the newest released Glide:
#   curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
# A download made this way is not marked for Gatekeeper, so Apple's check does not run. The zip is
# checked against the release's checksum and its own signature instead.
set -eu

fail() {
  echo "Glide was not installed: $1" >&2
  exit 1
}

fetch() {
  curl --fail --silent --show-error --location --proto '=https' --max-time 600 --retry 2 \
    "https://github.com/cw-achovatiya/glide/releases/latest/download/$1" --output "$2"
}

# Everything runs from here, so a half-downloaded script does nothing.
main() {
  [ "$(uname)" = Darwin ] || fail "it only runs on macOS."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || fail "it needs macOS 14 or later."
  apps=${GLIDE_APPS:-/Applications}
  # Without an administrator account, the user's own Applications folder works too.
  if [ -z "${GLIDE_APPS:-}" ] && [ ! -w "$apps" ]; then
    apps="$HOME/Applications"
    mkdir -p "$apps"
  fi
  [ -w "$apps" ] || fail "you cannot write to $apps."
  # A Rosetta shell reports an Intel processor on Apple Silicon.
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then processor=arm64; else processor=$(uname -m); fi

  work=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 1' INT TERM HUP
  fetch SHA256SUMS.txt "$work/SHA256SUMS.txt" || fail "the release could not be downloaded."
  zip=$(awk 'NR == 1 { print $2 }' "$work/SHA256SUMS.txt")
  # The name comes from the network and becomes a path, so only a release name is accepted.
  case $zip in
    */*) fail "the release has an unexpected file name." ;;
    Glide-*.zip) ;;
    *) fail "the release has an unexpected file name." ;;
  esac
  case $zip in
    *-universal.zip) ;;
    *-"$processor".zip) ;;
    *) fail "this release does not run on this Mac's processor." ;;
  esac

  echo "Downloading $zip"
  fetch "$zip" "$work/$zip" || fail "the release could not be downloaded."
  (cd "$work" && shasum -a 256 -c SHA256SUMS.txt >/dev/null) || fail "the download does not match its checksum."
  ditto -x -k "$work/$zip" "$work/unzipped"
  codesign --verify "$work/unzipped/Glide.app" || fail "the app's signature is broken."

  # A test install into another folder leaves the running app alone.
  if [ -z "${GLIDE_APPS:-}" ] && pgrep -x Glide >/dev/null; then
    osascript -e 'tell application id "dev.glide.app" to quit' || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Glide >/dev/null || break; sleep 1; done
    pgrep -x Glide >/dev/null && fail "quit Glide, then run this again."
  fi
  # An earlier run that was cut off may have left the only good copy set aside.
  restore
  # The slow copy happens beside the app; the swap is two renames.
  rm -rf "$apps/Glide.app.new"
  ditto "$work/unzipped/Glide.app" "$apps/Glide.app.new" || fail "copying to $apps failed. Your old copy is unchanged."
  rm -rf "$apps/Glide.app.old"
  [ ! -e "$apps/Glide.app" ] || mv "$apps/Glide.app" "$apps/Glide.app.old"
  mv "$apps/Glide.app.new" "$apps/Glide.app"
  rm -rf "$apps/Glide.app.old"
  echo "Glide is installed in $apps."
  if [ -z "${GLIDE_APPS:-}" ]; then open "$apps/Glide.app"; fi
}

restore() {
  if [ ! -e "$apps/Glide.app" ] && [ -e "$apps/Glide.app.old" ]; then mv "$apps/Glide.app.old" "$apps/Glide.app"; fi
}

cleanup() {
  restore
  rm -rf "$work" "$apps/Glide.app.new"
}

main
