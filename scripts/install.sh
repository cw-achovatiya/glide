#!/bin/sh
# Installs the newest released Glide:
#   gh release download --repo cw-achovatiya/glide --pattern install.sh --output - | sh
# The repository is private, so this needs a GitHub account with access: gh signed in, or its token in GH_TOKEN.
# A download made this way is not marked for Gatekeeper, so Apple's check does not run. The zip is
# checked against the release's checksum and its own signature instead.
set -eu

api=https://api.github.com/repos/cw-achovatiya/glide

fail() {
  echo "Glide was not installed: $1" >&2
  exit 1
}

# gh's sign-in first, then GH_TOKEN.
github_token() {
  for gh in /opt/homebrew/bin/gh /usr/local/bin/gh "$HOME/.local/bin/gh" "$(command -v gh || true)"; do
    if [ -n "$gh" ] && [ -x "$gh" ] && "$gh" auth token --hostname github.com </dev/null 2>/dev/null; then return 0; fi
  done
  printf '%s\n' "${GH_TOKEN:-}"
}

# The token reaches curl on stdin, never its command line. curl drops it on a redirect to another host,
# so the storage host that serves the files never sees it.
get() {
  printf 'Authorization: Bearer %s\n' "$token" |
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-time 600 --retry 2 \
      --header @- --header "Accept: $1" --header 'X-GitHub-Api-Version: 2022-11-28' "$2" --output "$3"
}

# The API address of the newest release's file named $1.
asset() {
  count=$(plutil -extract assets raw -o - "$work/release.json") || return 1
  i=0
  while [ "$i" -lt "$count" ]; do
    if [ "$(plutil -extract "assets.$i.name" raw -o - "$work/release.json")" = "$1" ]; then
      plutil -extract "assets.$i.url" raw -o - "$work/release.json"
      return 0
    fi
    i=$((i + 1))
  done
  return 1
}

fetch() {
  url=$(asset "$1") || return 1
  case $url in
    "$api"/releases/assets/*) ;;
    *) return 1 ;;
  esac
  get application/octet-stream "$url" "$2"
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
  token=$(github_token)
  case $token in
    "" | *[!A-Za-z0-9_]*) fail "it needs a GitHub account with access to Glide. Sign in with 'gh auth login', or set GH_TOKEN." ;;
  esac
  get application/vnd.github+json "$api/releases/latest" "$work/release.json" ||
    fail "GitHub refused the download. Check that your GitHub account has access to Glide."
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
  (cd "$work" && head -n 1 SHA256SUMS.txt | shasum -a 256 -c - >/dev/null) || fail "the download does not match its checksum."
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
