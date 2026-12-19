#!/bin/sh
# Keeps the newest released Glide zip in ~/Glide-latest. Downloads only; it installs nothing.
# `fetch-latest.sh --schedule` runs it at login and every hour from then on.
# The repository is private, so this needs a GitHub account with access: gh signed in, or its token in GH_TOKEN.
set -eu
api=https://api.github.com/repos/cw-achovatiya/glide
folder="$HOME/Glide-latest"

if [ "${1:-}" = "--schedule" ]; then
  # A copy outside the project: background jobs may not read the Desktop.
  home="$HOME/Library/Application Support/Glide-latest"
  plist="$HOME/Library/LaunchAgents/dev.glide.fetch-latest.plist"
  mkdir -p "$home" "$(dirname "$plist")"
  cp "$0" "$home/fetch-latest.sh"
  rm -f "$plist"
  /usr/libexec/PlistBuddy \
    -c "Add :Label string dev.glide.fetch-latest" \
    -c "Add :ProgramArguments array" \
    -c "Add :ProgramArguments:0 string /bin/sh" \
    -c "Add :ProgramArguments:1 string '$home/fetch-latest.sh'" \
    -c "Add :RunAtLoad bool true" \
    -c "Add :StartInterval integer 3600" \
    -c "Add :StandardErrorPath string '$home/fetch.log'" \
    "$plist" >/dev/null
  launchctl bootout "gui/$(id -u)/dev.glide.fetch-latest" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Scheduled. The newest build is kept in $folder"
  exit 0
fi

# gh's sign-in first, then GH_TOKEN. A scheduled run has no shell PATH, so the usual places are tried first.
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
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --max-time 300 --retry 2 \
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
  url=$(asset "$1") || { echo "The release has no $1" >&2; exit 1; }
  case $url in
    "$api"/releases/assets/*) ;;
    *) echo "Unexpected address for $1" >&2; exit 1 ;;
  esac
  get application/octet-stream "$url" "$2"
}

mkdir -p "$folder"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
token=$(github_token)
case $token in
  "" | *[!A-Za-z0-9_]*) echo "No GitHub sign-in with access to Glide. Run 'gh auth login', or set GH_TOKEN." >&2; exit 1 ;;
esac
get application/vnd.github+json "$api/releases/latest" "$work/release.json"
fetch SHA256SUMS.txt "$work/SHA256SUMS.txt"
zip=$(awk 'NR == 1 { print $2 }' "$work/SHA256SUMS.txt")
# The name comes from the network and becomes a path, so only a release name is accepted.
case $zip in
  */*) echo "Unexpected file name in SHA256SUMS.txt" >&2; exit 1 ;;
  Glide-*.zip) ;;
  *) echo "Unexpected file name in SHA256SUMS.txt" >&2; exit 1 ;;
esac
[ -f "$folder/$zip" ] && exit 0
fetch "$zip" "$work/$zip"
(cd "$work" && head -n 1 SHA256SUMS.txt | shasum -a 256 -c - >/dev/null)
rm -f "$folder"/Glide-*.zip
mv "$work/$zip" "$work/SHA256SUMS.txt" "$folder/"
echo "Fetched $zip"
