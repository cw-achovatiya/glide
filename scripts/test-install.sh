#!/bin/sh
# Tests scripts/install.sh against a local fake release server. No network, no real app and no
# real home folder is touched: everything lives in one temporary folder.
#   sh scripts/test-install.sh
set -u

here=$(cd "$(dirname "$0")" && pwd)
installer=$here/install.sh
T=$(mktemp -d)
server=
passed=0 failed=0

cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

mkdir -p "$T/srv/repos/cw-achovatiya/glide/releases" "$T/srv/repos/cw-achovatiya/glide/download" "$T/tmp" "$T/home" "$T/shim"
port=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$T/srv" >/dev/null 2>&1 &
server=$!
api=http://127.0.0.1:$port/repos/cw-achovatiya/glide

release() {
  v=$1
  d=$T/srv/repos/cw-achovatiya/glide/download/v$v
  mkdir -p "$d" "$T/build/$v/Glide.app/Contents/MacOS"
  cat >"$T/build/$v/Glide.app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>$v</string>
<key>CFBundleIdentifier</key><string>dev.glide.app</string>
</dict></plist>
EOF
  echo "fake $v" >"$T/build/$v/Glide.app/Contents/MacOS/Glide"
  ditto -c -k --keepParent "$T/build/$v/Glide.app" "$d/Glide-$v-macos-universal.zip"
  (cd "$d" && shasum -a 256 "Glide-$v-macos-universal.zip" >SHA256SUMS.txt)
  mkdir -p "$T/srv/repos/cw-achovatiya/glide/releases/tags"
  printf '{"tag_name":"v%s","name":"Glide %s","body":"line1\\nline2\\u001b[31mred\\nline3\\nline4\\nline5\\nline6\\nline7\\nline8\\nline9\\nline10\\nline11\\nline12"}\n' \
    "$v" "$v" >"$T/srv/repos/cw-achovatiya/glide/releases/tags/v$v"
}

set_latest() { printf '{"tag_name":"v%s"}\n' "$1" >"$T/srv/repos/cw-achovatiya/glide/releases/latest"; }

place() { # folder version: an installed fake app
  mkdir -p "$1"
  ditto "$T/build/$2/Glide.app" "$1/Glide.app"
}

version_in() { defaults read "$1/Glide.app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo none; }

mkdir -p "$T/nopol" "$T/sys"
run() {
  out=$(GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 GLIDE_SYSTEM_APPS=$T/sys GLIDE_POLICY_DIR=${POL:-$T/nopol} TMPDIR=$T/tmp HOME=$T/home sh "$installer" "$@" 2>&1)
  rc=$?
}
run_json() {
  jout=$(GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 GLIDE_SYSTEM_APPS=$T/sys GLIDE_POLICY_DIR=${POL:-$T/nopol} TMPDIR=$T/tmp HOME=$T/home sh "$installer" --json "$@" 2>/dev/null)
  rc=$?
}

ok() {
  if [ "$2" = "$3" ]; then
    passed=$((passed + 1)); echo "  ok    $1"
  else
    failed=$((failed + 1)); echo "  FAIL  $1: expected '$3', got '$2'"
    echo "$out" | sed 's/^/        | /'
  fi
}

has() {
  case $out in
    *"$2"*) passed=$((passed + 1)); echo "  ok    $1" ;;
    *) failed=$((failed + 1)); echo "  FAIL  $1: output lacks '$2'"; echo "$out" | sed 's/^/        | /' ;;
  esac
}

release 1.0.0; release 2.0.9; release 2.0.10; release 3.0.0
set_latest 2.0.10
printf '[{"tag_name":"v3.0.0"},{"tag_name":"v2.0.10"},{"tag_name":"v2.0.9"},{"tag_name":"v1.0.0"}]\n' >"$T/srv/repos/cw-achovatiya/glide/releases/index.html"
prev=$T/home/Library/Application\ Support/Glide/previous

echo "fresh install"
D=$T/a
run --dir "$D" --no-launch
ok "exit 0" "$rc" 0
ok "version 2.0.10 installed" "$(version_in "$D")" 2.0.10
has "final line" "Glide 2.0.10 is installed in $D"
ok "no leftovers" "$(ls -A "$D")" Glide.app

echo "same version"
touch "$D/Glide.app/marker"
run --dir "$D" --no-launch
ok "exit 0" "$rc" 0
has "says up to date" "already up to date"
ok "bundle untouched" "$([ -e "$D/Glide.app/marker" ] && echo yes)" yes

echo "--force"
run --dir "$D" --no-launch --force
ok "exit 0" "$rc" 0
ok "bundle replaced" "$([ -e "$D/Glide.app/marker" ] && echo yes || echo no)" no

echo "older -> update (2.0.9 < 2.0.10)"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
ok "exit 0" "$rc" 0
has "announces update" "Updating Glide 2.0.9 to 2.0.10"
ok "now 2.0.10" "$(version_in "$D")" 2.0.10
has "prints the release title" "Release: Glide 2.0.10"
has "truncates the notes" "  ..."
has "prints a notes line" "line10"
case $out in *line11*) failed=$((failed + 1)); echo "  FAIL  notes not truncated" ;; *) passed=$((passed + 1)); echo "  ok    line 11 cut" ;; esac
case $out in *"$(printf '\033')"*) failed=$((failed + 1)); echo "  FAIL  escape char printed" ;; *) passed=$((passed + 1)); echo "  ok    control characters stripped" ;; esac
has "prints verified checksum" "SHA-256 verified: $(awk '{print $1}' "$T/srv/repos/cw-achovatiya/glide/download/v2.0.10/SHA256SUMS.txt")"
ok "previous copy kept" "$(ls "$prev")" Glide-2.0.9.app

echo "newer than latest -> untouched"
rm -rf "$D"; place "$D" 3.0.0; touch "$D/Glide.app/marker"
run --dir "$D" --no-launch
ok "exit 0" "$rc" 0
has "says newer" "newer than the release 2.0.10"
ok "bundle untouched" "$([ -e "$D/Glide.app/marker" ] && echo yes)" yes

echo "--check"
run --check --dir "$D"
ok "newer exits 0" "$rc" 0
rm -rf "$D"; place "$D" 2.0.9
run --check --dir "$D"
ok "older exits 10" "$rc" 10
ok "check changed nothing" "$(version_in "$D")" 2.0.9
run --check --dir "$T/empty"
ok "missing exits 11" "$rc" 11
rm -rf "$D"; place "$D" 2.0.10
run --check --dir "$D"
ok "current exits 0" "$rc" 0

echo "--version"
run --dir "$D" --no-launch --version 1.0.0
ok "downgrade without --force is a no-op" "$(version_in "$D")" 2.0.10
run --dir "$D" --no-launch --version 1.0.0 --force
ok "downgrade with --force" "$(version_in "$D")" 1.0.0
run --dir "$D" --no-launch --version 2.0.9
ok "upgrade to a chosen version" "$(version_in "$D")" 2.0.9
run --dir "$D" --no-launch --version 9.9.9
ok "missing release exits 3" "$rc" 3
ok "old app kept" "$(version_in "$D")" 2.0.9

echo "checksum mismatch"
rm -rf "$D"; place "$D" 2.0.9
sums=$T/srv/repos/cw-achovatiya/glide/download/v2.0.10/SHA256SUMS.txt
good=$(cat "$sums")
printf '%s  Glide-2.0.10-macos-universal.zip\n' 0000000000000000000000000000000000000000000000000000000000000000 >"$sums"
run --dir "$D" --no-launch
ok "exit 4" "$rc" 4
has "says checksum" "does not match its checksum"
ok "old app intact" "$(version_in "$D")" 2.0.9
ok "no leftovers" "$(ls -A "$D")" Glide.app
printf '%s\n' "$good" >"$sums"

echo "mirror"
zipname=$(awk '{print $2}' "$sums")
fake=$T/srv/repos/cw-achovatiya/glide/mirror
mkdir -p "$fake" && cp "$(dirname "$sums")/$zipname" "$fake/"
mv "$(dirname "$sums")/$zipname" "$T/held.zip"
rm -rf "$D"; place "$D" 2.0.9
GLIDE_MIRROR=$api/mirror; export GLIDE_MIRROR
run --dir "$D" --no-launch
ok "installs from the mirror alone" "$(version_in "$D")" 2.0.10
mv "$T/held.zip" "$(dirname "$sums")/$zipname"
echo wrong >"$fake/$zipname"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
ok "a bad mirror copy falls back" "$(version_in "$D")" 2.0.10
rm -rf "$fake"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
ok "a missing mirror copy falls back" "$(version_in "$D")" 2.0.10
unset GLIDE_MIRROR

echo "interrupted copy"
printf '#!/bin/sh\ncase "${*}" in *.new) echo partial >&2; exit 1 ;; esac\nexec /usr/bin/ditto "$@"\n' >"$T/shim/ditto"
chmod +x "$T/shim/ditto"
rm -rf "$D"; place "$D" 2.0.9
out=$(PATH=$T/shim:$PATH GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 TMPDIR=$T/tmp HOME=$T/home sh "$installer" --dir "$D" --no-launch 2>&1); rc=$?
ok "copy failure exits 6" "$rc" 6
ok "old app intact" "$(version_in "$D")" 2.0.9
ok "no .new left" "$(ls -A "$D")" Glide.app
rm -rf "$D"; mkdir -p "$D"; ditto "$T/build/2.0.9/Glide.app" "$D/Glide.app.old"
run --dir "$D" --no-launch
ok "set-aside copy restored, then updated" "$(version_in "$D")" 2.0.10
ok "no .old left" "$(ls -A "$D")" Glide.app

echo "signature"
ssl=
for c in openssl /opt/homebrew/bin/openssl /usr/local/bin/openssl; do
  if "$c" pkeyutl -help 2>&1 | grep -q rawin; then ssl=$c; break; fi
done
if [ -z "$ssl" ]; then
  echo "  skip  no OpenSSL with Ed25519 on this Mac"
else
  "$ssl" genpkey -algorithm ed25519 -out "$T/k.pem" 2>/dev/null
  pub=$("$ssl" pkey -in "$T/k.pem" -pubout -outform DER 2>/dev/null | tail -c 32 | base64)
  d=$T/srv/repos/cw-achovatiya/glide/download/v2.0.10
  "$ssl" pkeyutl -sign -rawin -inkey "$T/k.pem" -in "$d/SHA256SUMS.txt" -out "$T/sig.bin" 2>/dev/null
  base64 <"$T/sig.bin" >"$d/SHA256SUMS.txt.sig"
  rm -rf "$D"; place "$D" 2.0.9
  GLIDE_UPDATE_PUBKEY=$pub run --dir "$D" --no-launch
  ok "valid signature installs" "$(version_in "$D")" 2.0.10
  has "reports the check" "Signature checked"
  rm -rf "$D"; place "$D" 2.0.9
  printf 'tampered\n' >>"$d/SHA256SUMS.txt.sig.tmp"; base64 <"$T/sig.bin" | tr 'A-Za-z' 'B-ZAb-za' >"$d/SHA256SUMS.txt.sig"
  GLIDE_UPDATE_PUBKEY=$pub run --dir "$D" --no-launch
  ok "bad signature exits 4" "$rc" 4
  ok "bad signature leaves old app" "$(version_in "$D")" 2.0.9
  rm -f "$d/SHA256SUMS.txt.sig" "$d/SHA256SUMS.txt.sig.tmp"
  GLIDE_UPDATE_PUBKEY=$pub run --dir "$D" --no-launch
  ok "missing .sig only warns" "$(version_in "$D")" 2.0.10
  has "warns clearly" "has no signature file"
fi
rm -rf "$D"; place "$D" 2.0.9
GLIDE_FIRST_SIGNED=2.0.10; export GLIDE_FIRST_SIGNED
run --dir "$D" --no-launch
ok "missing .sig stops a release that must have one" "$rc" 4
ok "old app intact" "$(version_in "$D")" 2.0.9
unset GLIDE_FIRST_SIGNED

echo "usage and lock"
run --bogus
ok "unknown flag exits 2" "$rc" 2
has "prints usage" "Usage: install.sh"
run --dir
ok "--dir without value exits 2" "$rc" 2
run --version abc
ok "bad version exits 2" "$rc" 2
run --purge
ok "--purge alone exits 2" "$rc" 2
run --help
ok "--help exits 0" "$rc" 0
sleep 30 &
holder=$!
mkdir "$T/tmp/glide-install.lock.$(id -u)"; echo "$holder" >"$T/tmp/glide-install.lock.$(id -u)/pid"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
ok "live lock exits 7" "$rc" 7
has "names the other install" "another install is already running"
ok "app untouched" "$(version_in "$D")" 2.0.9
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
run --dir "$D" --no-launch
ok "stale lock is cleared" "$(version_in "$D")" 2.0.10
ok "lock released" "$([ -e "$T/tmp/glide-install.lock.$(id -u)" ] && echo held || echo free)" free

echo "ignored outside test mode"
out=$(GLIDE_API_BASE=https://example.com GLIDE_INSTALL_TEST=1 sh "$installer" --check --dir "$T/empty2" 2>&1 | head -3); rc=0
case $out in *127.0.0.1*) failed=$((failed + 1)); echo "  FAIL  override leaked" ;; *) passed=$((passed + 1)); echo "  ok    non-local API base ignored" ;; esac

echo "rollback and previous copy"
rm -rf "$D" "$T/home/Library/Application Support/Glide"; place "$D" 2.0.9
set_latest 2.0.10
run --dir "$D" --no-launch
ok "2.0.9 kept after update" "$(ls "$prev")" Glide-2.0.9.app
set_latest 3.0.0
run --dir "$D" --no-launch
ok "only one previous copy, the newest" "$(ls "$prev")" Glide-2.0.10.app
run --dir "$D" --no-launch --rollback
ok "rollback exits 0" "$rc" 0
ok "rolled back to 2.0.10" "$(version_in "$D")" 2.0.10
has "prints both versions" "Rolled back Glide 3.0.0 to 2.0.10"
ok "the replaced copy is now previous" "$(ls "$prev")" Glide-3.0.0.app
rm -rf "$prev"
run --dir "$D" --no-launch --rollback
ok "no previous copy exits 1" "$rc" 1
has "says so" "no earlier copy"
ok "app untouched" "$(version_in "$D")" 2.0.10
set_latest 2.0.10

echo "--list and --json"
run --dir "$D" --list
ok "list exits 0" "$rc" 0
has "marks latest" "2.0.10  (latest, installed)"
has "shows older" "1.0.0"
run_json --dir "$D" --list
out=$jout
has "list json" '"versions":["3.0.0","2.0.10","2.0.9","1.0.0"]'
rm -rf "$D"; place "$D" 2.0.9
run_json --dir "$D" --check
ok "json check exits 10" "$rc" 10
ok "json is the only stdout" "$jout" '{"action":"check","installed_before":"2.0.9","installed_after":"2.0.9","latest":"2.0.10","status":"update-available","exit_code":10}'
run_json --dir "$D" --no-launch
ok "json install result" "$jout" '{"action":"install","installed_before":"2.0.9","installed_after":"2.0.10","latest":"2.0.10","status":"updated","exit_code":0}'
run_json --dir "$T/none" --check
out=$jout
has "json not installed" '"status":"not-installed","exit_code":11'

echo "policy"
mkdir -p "$T/pol"; POL=$T/pol
printf '{"pin":"2.0.9"}' >"$T/pol/policy.json"
rm -rf "$D"; place "$D" 1.0.0
run --dir "$D" --check
ok "pin: check exits 10" "$rc" 10
has "pin: policy named" "the policy decided"
run --dir "$D" --no-launch
ok "pin: installs the pinned version, not latest" "$(version_in "$D")" 2.0.9
run --dir "$D" --no-launch
has "pin: current" "already up to date"
run --dir "$D" --no-launch --version 1.0.0
has "pin: other version refused" "pins Glide to 2.0.9"
ok "pin: untouched" "$(version_in "$D")" 2.0.9
run --dir "$D" --no-launch --force --version 2.0.10
ok "pin: --force overrides" "$(version_in "$D")" 2.0.10
printf '{"autoUpdate":false}' >"$T/pol/policy.json"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
has "autoUpdate false: left alone" "turns updates off"
ok "autoUpdate false: untouched" "$(version_in "$D")" 2.0.9
run --dir "$D" --check
ok "autoUpdate false: check exits 0" "$rc" 0
rm -rf "$D"
run --dir "$D" --no-launch
ok "autoUpdate false: installs when nothing is installed" "$(version_in "$D")" 2.0.10
printf '{not json' >"$T/pol/policy.json"
rm -rf "$D"; place "$D" 2.0.9
run --dir "$D" --no-launch
ok "bad policy ignored" "$(version_in "$D")" 2.0.10
unset POL

echo "cleanup, duplicates, damaged, foreign"
S=$T/sys; U=$T/home/Applications
rm -rf "$S" "$U" "$T/home/Downloads"; mkdir -p "$S" "$U" "$T/home/Downloads"
place "$S" 2.0.10; mkdir -p "$S/Glide.app.new" "$S/Glide.app.old"
run --no-launch
ok "leftovers removed" "$(ls -A "$S")" Glide.app
has "says it removed them" "Removed leftover"
place "$U" 2.0.9; place "$T/home/Downloads" 2.0.9
run --check
has "check reports a duplicate" "Another copy of Glide is in $U"
mkdir -p "$S/Glide.app.new"
run --check
has "check reports leftovers" "Leftover from an interrupted run: $S/Glide.app.new"
ok "check removed nothing" "$([ -e "$S/Glide.app.new" ] && echo kept)" kept
rmdir "$S/Glide.app.new"
run --no-launch
has "names the other copy" "Another copy of Glide is in $U"
ok "other copy kept" "$([ -e "$U/Glide.app" ] && echo kept)" kept
run --no-launch --cleanup
has "reports removal" "Removed the other copy: $U/Glide.app"
ok "other copy gone" "$([ -e "$U/Glide.app" ] && echo kept || echo gone)" gone
ok "Downloads untouched" "$([ -e "$T/home/Downloads/Glide.app" ] && echo kept)" kept
rm -rf "$S/Glide.app"; place "$S" 2.0.9; chmod 555 "$S"
# Stand-ins: the copy in $S runs until it is told to quit.
printf '#!/bin/sh\ncase "$*" in *"%s/Glide.app"*) [ -e "%s/running" ] ;; *) exit 1 ;; esac\n' "$S" "$T" >"$T/shim/pgrep"
printf '#!/bin/sh\nrm -f "%s/running"\n' "$T" >"$T/shim/osascript"
rm -f "$T/shim/ditto"; chmod +x "$T/shim/pgrep" "$T/shim/osascript"; touch "$T/running"
oldpath=$PATH; PATH=$T/shim:$PATH
run --no-launch --cleanup
PATH=$oldpath
ok "no access to the first folder: installs in the home one" "$(version_in "$U")" 2.0.10
ok "the older running copy was quit" "$([ -e "$T/running" ] && echo running || echo quit)" quit
has "says the older copy stays" "An administrator of this Mac can remove it"
ok "older copy untouched" "$(version_in "$S")" 2.0.9
rm -f "$T/shim/pgrep" "$T/shim/osascript" "$T/running"; chmod 755 "$S"
rm -rf "$S/Glide.app" "$U/Glide.app"; place "$S" 2.0.10
rm -rf "$S/Glide.app/Contents/Info.plist"
run --no-launch
has "damaged copy reinstalled" "is damaged. Reinstalling"
ok "now healthy" "$(version_in "$S")" 2.0.10
run --no-launch
has "second run is a no-op" "already up to date"
rm -rf "$D"; place "$D" 2.0.10
sed 's/dev.glide.app/com.other.app/' "$D/Glide.app/Contents/Info.plist" >"$T/plist" && cp "$T/plist" "$D/Glide.app/Contents/Info.plist"
run --dir "$D" --no-launch --force
ok "foreign app exits 8" "$rc" 8
ok "foreign app untouched" "$(cat "$D/Glide.app/Contents/MacOS/Glide")" "fake 2.0.10"

echo "work dir, log"
ok "no work dirs left" "$(ls "$T/tmp" | grep -c 'glide-install-work' || true)" 0
ok "log written" "$(grep -c 'start install' "$T/home/Library/Logs/Glide/install.log" | awk '{ print ($1 > 0) }')" 1
head -c 2000000 /dev/zero | tr '\0' 'x' >"$T/home/Library/Logs/Glide/install.log"
run --dir "$D" --check
ok "log trimmed to 1 MB" "$([ "$(wc -c <"$T/home/Library/Logs/Glide/install.log")" -lt 1048576 ] && echo small)" small
printf '#!/bin/sh\ncase "${*}" in -x*) sleep 3 ;; esac\nexec /usr/bin/ditto "$@"\n' >"$T/shim/ditto"
rm -rf "$D"; place "$D" 2.0.9
PATH=$T/shim:$PATH GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 TMPDIR=$T/tmp HOME=$T/home sh "$installer" --dir "$D" --no-launch >/dev/null 2>&1 &
pid=$!
sleep 1.5; kill -TERM "$pid"; wait "$pid" 2>/dev/null
ok "TERM removes the work dir" "$(ls "$T/tmp" | grep -c 'glide-install-work' || true)" 0
ok "TERM releases the lock" "$([ -e "$T/tmp/glide-install.lock.$(id -u)" ] && echo held || echo free)" free
ok "TERM leaves the old app" "$(version_in "$D")" 2.0.9
rm -f "$T/shim/ditto"

echo "--uninstall"
mkdir -p "$T/home/.glide" "$T/home/Library/Application Support/Glide" "$T/home/Library/Logs/Glide"
rm -rf "$D"; place "$D" 2.0.10
run --uninstall --dir "$D"
ok "exit 0" "$rc" 0
ok "app removed" "$([ -e "$D/Glide.app" ] && echo yes || echo no)" no
ok "data kept" "$([ -e "$T/home/.glide" ] && [ -e "$T/home/Library/Application Support/Glide" ] && [ -e "$T/home/Library/Logs/Glide" ] && echo yes)" yes
place "$D" 2.0.10
(sleep 1; printf 'n\n'; sleep 2) | GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 TMPDIR=$T/tmp HOME=$T/home script -q /dev/null sh "$installer" --uninstall --purge --dir "$D" >/dev/null 2>&1
ok "purge answered n keeps data" "$([ -e "$T/home/.glide" ] && echo yes)" yes
place "$D" 2.0.10
(sleep 1; printf 'y\n'; sleep 2) | GLIDE_API_BASE=$api GLIDE_INSTALL_TEST=1 TMPDIR=$T/tmp HOME=$T/home script -q /dev/null sh "$installer" --uninstall --purge --dir "$D" >/dev/null 2>&1
ok "app removed after n and y" "$([ -e "$D/Glide.app" ] && echo yes || echo no)" no
ok "purge answered y removes data" "$([ -e "$T/home/.glide" ] || [ -e "$T/home/Library/Application Support/Glide" ] || [ -e "$T/home/Library/Logs/Glide" ] && echo left || echo gone)" gone
ok "app removed" "$([ -e "$D/Glide.app" ] && echo yes || echo no)" no

echo
echo "passed $passed, failed $failed"
[ "$failed" = 0 ]
