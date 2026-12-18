#!/bin/sh
# Keeps the newest released Glide zip in ~/Glide-latest. Downloads only; it installs nothing.
# `fetch-latest.sh --schedule` runs it at login and every hour from then on.
set -eu
repo=cw-achovatiya/glide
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

fetch() {
  curl --fail --silent --show-error --location --max-time 300 --retry 2 \
    "https://github.com/$repo/releases/latest/download/$1" --output "$2"
}

mkdir -p "$folder"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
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
(cd "$work" && shasum -a 256 -c SHA256SUMS.txt >/dev/null)
rm -f "$folder"/Glide-*.zip
mv "$work/$zip" "$work/SHA256SUMS.txt" "$folder/"
echo "Fetched $zip"
