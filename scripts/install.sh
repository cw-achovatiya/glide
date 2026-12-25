#!/bin/sh
# Installs, updates, rolls back or removes Glide:
#   curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
#   curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh -s -- --check
# The repository is public, so no GitHub account is needed. Run it with --help for the options.
# A download made this way is not marked for Gatekeeper, so Apple's check does not run. The zip is
# checked against the release's checksum list. That list is checked against the project's signature only
# when an OpenSSL that knows Ed25519 is installed, such as Homebrew's; macOS's own does not.
#
# Test mode (used only by scripts/test-install.sh): GLIDE_INSTALL_TEST=1 skips the codesign checks and
# accepts GLIDE_UPDATE_PUBKEY, GLIDE_FIRST_SIGNED, GLIDE_POLICY_DIR and GLIDE_SYSTEM_APPS, but only while GLIDE_API_BASE
# points at http://127.0.0.1:<port>. Without that local address they are ignored, so they cannot
# weaken a real install.
set -eu

repo=cw-achovatiya/glide
api=https://api.github.com/repos/$repo
downloads=https://github.com/$repo/releases/download
proto='--proto =https --proto-redir =https'
bundle_id=dev.glide.app
sys_apps=/Applications
policy_system='/Library/Application Support/Glide'
# Base64 Ed25519 public key (the contents of updates.pub). Empty until the first signed release exists.
update_key=O53JWh9LOGWcUAPBlDiHQMAI63BPlTFepi1oWS4cS2w=
# Every release from this one on is signed, so a missing signature file is an error.
first_signed=2.0.64

# A second copy of the newest zip, tried first because GitHub's download server is very slow on some networks.
# What it serves must match the signed checksum, like GitHub's.
mirror=https://pub-6e258892b0a846c29ebe7f519738e16c.r2.dev

test_mode=0
case ${GLIDE_API_BASE:-} in
  http://127.0.0.1:*)
    api=$GLIDE_API_BASE
    downloads=$GLIDE_API_BASE/download
    mirror=${GLIDE_MIRROR:-}
    proto='--proto =http,https --proto-redir =http,https'
    if [ "${GLIDE_INSTALL_TEST:-}" = 1 ]; then
      test_mode=1
      update_key=${GLIDE_UPDATE_PUBKEY:-}
      first_signed=${GLIDE_FIRST_SIGNED:-9999}
      sys_apps=${GLIDE_SYSTEM_APPS:-$sys_apps}
      policy_system=${GLIDE_POLICY_DIR:-$policy_system}
    fi
    ;;
esac

quiet=0 json=0 check=0 force=0 uninstall=0 purge=0 launch=1 cleanup_other=0 list=0 rollback=0
want='' target='' action='' status='' latest='' current='' damaged=0 foreign=0 other=''
policy_pin='' policy_auto='' policy_used=0
work='' apps='' app='' lock='' locked=0 was_running=0 logfile=''

usage() {
  cat <<'EOF'
Usage: install.sh [options]

Installs the newest Glide, or updates an installed one. Does nothing if it is already current.
Running the same command again is the update path.

  --check            Show installed and latest version, leftovers and duplicates; change nothing.
  --list             Show the latest 10 releases, marking the installed and the latest one.
  --version X.Y.Z    Install that release instead of the newest one. A downgrade also needs --force.
  --force            Reinstall even when the version is the same or newer; ignore a policy file.
  --rollback         Go back to the copy kept from before the last update.
  --uninstall        Quit Glide and remove the app. Your data stays.
  --purge            With --uninstall: also remove ~/.glide, ~/Library/Application Support/Glide,
                     ~/Library/Logs/Glide, Glide's settings, its permissions in macOS and the keys it
                     saved in your Keychain, after you confirm with y.
  --cleanup          Also remove a second copy of Glide (in /Applications or ~/Applications).
  --dir FOLDER       Install into FOLDER (default: the existing copy, else /Applications, else ~/Applications).
  --json             Print one JSON result on stdout (--check, --list, install); text goes to stderr.
  --quiet            Print only errors and the final line.
  --no-launch        Do not open Glide afterwards.
  --help             This text.

Policy: /Library/Application Support/Glide/policy.json (or the same folder in your home) may hold
  {"pin":"2.0.63"}  install only that version, or  {"autoUpdate":false}  install only when nothing is
  installed. --force ignores it.

The log of every run is ~/Library/Logs/Glide/install.log.

Exit codes:
  0 done or already current     1 failed                      2 wrong usage
  3 network or release missing  4 checksum or signature wrong 5 unsupported macOS or processor
  6 no disk space or no access  7 another install is running  8 the app there belongs to someone else
  10 (--check) update available 11 (--check) not installed
EOF
}

paint() {
  if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then printf '\033[%sm%s\033[0m\n' "$1" "$2" >&2; else printf '%s\n' "$2" >&2; fi
}

# Human text goes to stdout, or to stderr when stdout carries the JSON result.
out() { if [ "$json" = 1 ]; then printf '%s\n' "$*" >&2; else printf '%s\n' "$*"; fi; }
say() { [ "$quiet" = 1 ] || out "$*"; }

# Progress lines for a person watching; scripts and logs get only results.
step() { if [ -t 2 ] && { [ "$json" = 1 ] || [ -t 1 ]; }; then say "$*"; fi; }

log() {
  [ -n "$logfile" ] || return 0
  printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >>"$logfile" 2>/dev/null || true
}

start_log() {
  logfile=$HOME/Library/Logs/Glide/install.log
  if ! mkdir -p "$HOME/Library/Logs/Glide" 2>/dev/null; then logfile=; return 0; fi
  size=$(wc -c 2>/dev/null <"$logfile" || echo 0)
  if [ "${size:-0}" -gt 1048576 ]; then
    tail -c 524288 "$logfile" >"$logfile.tmp" 2>/dev/null && mv "$logfile.tmp" "$logfile" 2>/dev/null || true
  fi
}

# die CODE MESSAGE [WHAT TO DO]
die() {
  code=$1 msg=$2 hint=${3:-}
  printf 'Glide: %s\n' "$msg" >&2
  [ -z "$hint" ] || printf 'What to do: %s\n' "$hint" >&2
  [ -z "$logfile" ] || printf 'Details: %s\n' "$logfile" >&2
  log "error $code: $msg"
  status=failed
  exit "$code"
}

jstr() { if [ -z "$1" ]; then printf null; else printf '"%s"' "$1"; fi; }

emit_json() {
  after=
  if [ -n "$app" ] && [ -e "$app" ]; then after=$(installed_version "$app"); fi
  if [ -z "$status" ]; then
    case $1 in 0) status=ok ;; 10) status=update-available ;; 11) status=not-installed ;; *) status=failed ;; esac
  fi
  printf '{"action":%s,"installed_before":%s,"installed_after":%s,"latest":%s,"status":%s,"exit_code":%s' \
    "$(jstr "$action")" "$(jstr "$current")" "$(jstr "$after")" "$(jstr "$latest")" "$(jstr "$status")" "$1"
  [ -z "${versions_json:-}" ] || printf ',"versions":[%s]' "$versions_json"
  printf '}\n'
}

# Prints lt, eq, gt or unknown for two dotted numeric versions; a missing part counts as 0.
compare() {
  a=${1#v} b=${2#v}
  for v in "$a" "$b"; do
    case $v in
      '' | .* | *. | *..* | *[!0-9.]*) echo unknown; return 0 ;;
    esac
  done
  while [ -n "$a" ] || [ -n "$b" ]; do
    x=${a%%.*} y=${b%%.*}
    case $a in *.*) a=${a#*.} ;; *) a= ;; esac
    case $b in *.*) b=${b#*.} ;; *) b= ;; esac
    x=${x:-0} y=${y:-0}
    while :; do case $x in 0?*) x=${x#0} ;; *) break ;; esac; done
    while :; do case $y in 0?*) y=${y#0} ;; *) break ;; esac; done
    if [ "${#x}" -ne "${#y}" ]; then
      if [ "${#x}" -lt "${#y}" ]; then echo lt; else echo gt; fi
      return 0
    fi
    if [ "$x" != "$y" ]; then
      if [ "$x" \< "$y" ]; then echo lt; else echo gt; fi
      return 0
    fi
  done
  echo eq
}

installed_version() {
  defaults read "$1/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || true
}

is_running() { pgrep -f "$1/Contents/MacOS/Glide" >/dev/null 2>&1; }

# Fills $apps and $app with the folder that holds, or should hold, Glide.app; $other is a second copy, if any.
pick_folder() {
  other=
  if [ -n "$target" ]; then apps=$target
  elif [ -n "${GLIDE_APPS:-}" ]; then apps=${GLIDE_APPS}
  else
    a=$sys_apps b=$HOME/Applications
    if [ -e "$a/Glide.app" ] && [ -e "$b/Glide.app" ]; then
      if is_running "$b/Glide.app" && ! is_running "$a/Glide.app"; then apps=$b other=$a/Glide.app; else apps=$a other=$b/Glide.app; fi
    elif [ -e "$a/Glide.app" ]; then apps=$a
    elif [ -e "$b/Glide.app" ]; then apps=$b
    elif [ -w "$a" ]; then apps=$a
    else apps=$b
    fi
  fi
  app=$apps/Glide.app
}

scan_dirs() {
  if [ -n "$target" ]; then echo "$target"
  elif [ -n "${GLIDE_APPS:-}" ]; then echo "$GLIDE_APPS"
  else echo "$sys_apps"; echo "$HOME/Applications"
  fi
}

# Sets $current, $damaged and $foreign for the app at $app.
app_state() {
  current= damaged=0 foreign=0
  [ -e "$app" ] || return 0
  id=$(defaults read "$app/Contents/Info.plist" CFBundleIdentifier 2>/dev/null || true)
  if [ -z "$id" ]; then damaged=1
  elif [ "$id" != "$bundle_id" ]; then foreign=1
  else
    current=$(installed_version "$app")
    [ -n "$current" ] || damaged=1
    if [ "$test_mode" = 0 ] && ! codesign --verify "$app" >/dev/null 2>&1; then damaged=1; fi
  fi
}

restore() {
  if [ "$locked" = 1 ] && [ -n "$apps" ] && [ ! -e "$apps/Glide.app" ] && [ -e "$apps/Glide.app.old" ]; then mv "$apps/Glide.app.old" "$apps/Glide.app"; fi
}

cleanup() {
  rc=$?
  set +e
  restore
  [ -z "$work" ] || rm -rf "$work"
  if [ "$locked" = 1 ]; then
    [ -z "$apps" ] || rm -rf "$apps/Glide.app.new"
    rm -rf "$lock"
  fi
  log "end $action status=${status:-?} exit=$rc"
  if [ "$json" = 1 ] && [ -n "$action" ]; then emit_json "$rc"; fi
}

setup() {
  trap cleanup EXIT
  trap 'exit 1' INT TERM HUP
  tmp=${TMPDIR:-/tmp}
  # Work folders of earlier runs that were killed outright.
  find "$tmp" -maxdepth 1 -type d -name 'glide-install-work.*' -mtime +0 -exec rm -rf {} + 2>/dev/null || true
  work=$(mktemp -d "$tmp/glide-install-work.XXXXXX")
}

take_lock() {
  lock=${TMPDIR:-/tmp}/glide-install.lock.$(id -u)
  tries=0
  while ! mkdir "$lock" 2>/dev/null; do
    pid=$(cat "$lock/pid" 2>/dev/null || true)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      die 7 "another install is already running (process $pid)." "Wait for it to finish, then run this again."
    fi
    tries=$((tries + 1))
    [ "$tries" -lt 3 ] || die 7 "could not take the install lock $lock." "Delete that folder if no install is running."
    log "removed a stale lock"
    rm -rf "$lock"
  done
  locked=1
  echo $$ >"$lock/pid"
}

# Restores a set-aside copy or deletes leftovers of an interrupted run, in every folder Glide may live in.
tidy() {
  while IFS= read -r d; do
    if [ ! -e "$d/Glide.app" ] && [ -e "$d/Glide.app.old" ]; then
      mv "$d/Glide.app.old" "$d/Glide.app" && say "Restored Glide in $d (an earlier run was interrupted)." && log "restored $d/Glide.app.old"
    fi
    for x in "$d/Glide.app.old" "$d/Glide.app.new"; do
      if [ -e "$x" ]; then { rm -rf "$x" && say "Removed leftover $x" && log "removed $x"; } || true; fi
    done
  done <<EOF
$(scan_dirs)
EOF
}

duplicate() {
  [ -n "$other" ] || return 0
  if [ ! -w "$(dirname "$other")" ]; then
    say "An older copy of Glide stays in $(dirname "$other"). An administrator of this Mac can remove it."
    return 0
  fi
  if [ "$cleanup_other" = 0 ]; then
    say "Another copy of Glide is in $(dirname "$other"). It was left alone; add --cleanup to remove it."
    return 0
  fi
  oid=$(defaults read "$other/Contents/Info.plist" CFBundleIdentifier 2>/dev/null || true)
  if [ "$oid" != "$bundle_id" ]; then say "The copy in $(dirname "$other") is not Glide, so it was left alone."; return 0; fi
  if is_running "$other"; then say "The copy in $(dirname "$other") is running, so it was left alone."; return 0; fi
  case $other in "$HOME/Downloads"/*) return 0 ;; esac
  rm -rf "$other"
  say "Removed the other copy: $other"
  log "removed duplicate $other"
}

get() {
  # shellcheck disable=SC2086
  curl --fail "${3:---silent}" --show-error --location $proto --retry 3 --retry-all-errors \
    --connect-timeout 15 --speed-limit 1000 --speed-time 60 --max-time 3600 "$1" --output "$2"
}

matches_checksum() { (cd "$work" && head -n 1 SHA256SUMS.txt | shasum -a 256 -c - >/dev/null 2>&1); }

# The mirror's copy of $zip, if it has a good one. No retries: GitHub is the fallback.
from_mirror() {
  [ -n "$mirror" ] || return 1
  # shellcheck disable=SC2086
  curl --fail "$1" --location $proto --connect-timeout 10 --speed-limit 1000 --speed-time 20 --max-time 3600 \
    "$mirror/$zip" --output "$work/$zip" && matches_checksum
}

# Sets $tag to the newest release's tag. The API first; when GitHub's rate limit is hit, the redirect of /releases/latest.
resolve_latest() {
  # shellcheck disable=SC2086
  code=$(curl --silent --location $proto --retry 3 --retry-all-errors --connect-timeout 15 --max-time 60 \
    --header 'Accept: application/vnd.github+json' --header 'X-GitHub-Api-Version: 2022-11-28' \
    --dump-header "$work/headers" --output "$work/release.json" --write-out '%{http_code}' "$api/releases/latest") || code=000
  tag=
  if [ "$code" = 200 ]; then
    tag=$(plutil -extract tag_name raw -o - "$work/release.json" 2>/dev/null || true)
  elif { [ "$code" = 403 ] || [ "$code" = 429 ]; } && grep -qi '^x-ratelimit-remaining: *0' "$work/headers" 2>/dev/null; then
    echo "Glide: GitHub's request limit for your network is used up for now; using the download page instead." >&2
    log "rate limited"
  fi
  if [ -z "$tag" ] && [ "$test_mode" = 0 ]; then
    loc=$(curl --silent --connect-timeout 15 --max-time 60 --retry 3 --retry-all-errors --output /dev/null \
      --write-out '%{redirect_url}' "https://github.com/$repo/releases/latest" || true)
    case $loc in */releases/tag/*) tag=${loc##*/} ;; esac
  fi
  [ -n "$tag" ] || return 1
  case ${tag#v} in '' | *[!0-9.]*) return 1 ;; esac
}

read_policy() {
  policy_pin= policy_auto=
  for f in "$HOME/Library/Application Support/Glide/policy.json" "$policy_system/policy.json"; do
    [ -f "$f" ] || continue
    if ! plutil -convert json -o /dev/null "$f" >/dev/null 2>&1; then log "ignored unreadable policy $f"; continue; fi
    p=$(plutil -extract pin raw -o - "$f" 2>/dev/null || true)
    case $p in '' | .* | *. | *..* | *[!0-9.]*) ;; *) policy_pin=$p ;; esac
    a=$(plutil -extract autoUpdate raw -o - "$f" 2>/dev/null || true)
    case $a in false) policy_auto=false ;; true) policy_auto= ;; esac
  done
  if [ "$force" = 1 ]; then policy_pin= policy_auto=; fi
}

# Checks SHA256SUMS.txt against SHA256SUMS.txt.sig with the project's Ed25519 key.
verify_signature() {
  if ! get "$base/SHA256SUMS.txt.sig" "$work/SHA256SUMS.txt.sig" 2>/dev/null; then
    [ "$(compare "$latest" "$first_signed")" = lt ] ||
      die 4 "the release's signature file could not be downloaded. Nothing was installed." "Check your connection and try again; if it keeps happening, report it."
    echo "Glide: this release has no signature file, so only its checksum was checked." >&2
    return 0
  fi
  if [ -z "$update_key" ]; then
    echo "Glide: the project's signing key is not published in this installer yet, so the signature was not checked." >&2
    return 0
  fi
  ssl=
  for c in openssl /opt/homebrew/bin/openssl /usr/local/bin/openssl; do
    if "$c" pkeyutl -help 2>&1 | grep -q rawin; then ssl=$c; break; fi
  done
  if [ -z "$ssl" ]; then
    echo "Glide: the download is checked against the release's checksum. This Mac has no OpenSSL that can also check who signed it." >&2
    return 0
  fi
  decode() { base64 -D 2>/dev/null || base64 -d; }
  { printf '\060\052\060\005\006\003\053\145\160\003\041\000'; printf '%s' "$update_key" | decode; } >"$work/key.der"
  decode <"$work/SHA256SUMS.txt.sig" >"$work/sig.bin" 2>/dev/null || die 4 "the release's signature file is not valid." "Try again later; if it keeps happening, report it."
  "$ssl" pkeyutl -verify -rawin -pubin -keyform DER -inkey "$work/key.der" -in "$work/SHA256SUMS.txt" -sigfile "$work/sig.bin" >/dev/null 2>&1 ||
    die 4 "the release's signature does not match. Nothing was installed." "Do not use this download; report it to the project."
  say "Signature checked."
}

kb_free() { df -k "$1" 2>/dev/null | awk 'NR == 2 { print $4 }'; }

need_space() {
  free=$(kb_free "$1")
  [ -n "$free" ] || return 0
  [ "$free" -ge "$need_kb" ] || die 6 "not enough free disk space in $1: about $((need_kb / 1024)) MB needed, $((free / 1024)) MB free." "Free some space, then run this again."
}

quit_app() {
  was_running=0
  is_running "$1" || return 0
  was_running=1
  say "Quitting Glide."
  osascript -e 'with timeout of 10 seconds' -e "tell application id \"$bundle_id\" to quit" -e 'end timeout' >/dev/null 2>&1 || true
  i=0
  while is_running "$1" && [ "$i" -lt 10 ]; do sleep 1; i=$((i + 1)); done
  ! is_running "$1" || die 1 "Glide did not quit." "Quit it from its menu bar icon, then run this again. If it does not respond, press Command+Option+Esc, choose Glide and click Force Quit first."
}

relaunch() {
  if [ "$launch" = 1 ] && [ "$test_mode" = 0 ]; then step "Opening Glide..."; open "$1" || true; fi
}

# Glide needs an AI to answer, so a missing or signed-out Claude Code is said now, not at the first request.
next_steps() {
  [ "$test_mode" = 0 ] || return 0
  claude=
  # The same places the app looks in. PATH covers nvm, volta and npm.
  for c in "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude "$HOME/.claude/local/claude" \
    "$(command -v claude 2>/dev/null || true)"; do
    if [ -x "$c" ]; then claude=$c; break; fi
  done
  if [ -z "$claude" ]; then
    say "One more step: Glide needs an AI, such as Claude Code (https://claude.com/claude-code). Install it and sign in, or pick another AI in Glide's Settings > AI."
  else
    rc=0
    # The alarm goes on in the program perl becomes, and ends it after 10 seconds.
    { perl -e 'alarm shift; exec @ARGV' 10 "$claude" auth status </dev/null; } >/dev/null 2>&1 || rc=$?
    # 128 and up means it was ended, which says nothing about the sign-in.
    if [ "$rc" -gt 0 ] && [ "$rc" -lt 128 ]; then say "One more step: sign in to Claude Code with: claude auth login"; fi
  fi
  say "In Glide, allow each item under Settings > Permissions."
}

# Release title and the first 10 lines of its notes, as plain text.
show_notes() {
  [ "$quiet" = 0 ] || return 0
  # shellcheck disable=SC2086
  curl --fail --silent $proto --connect-timeout 15 --max-time 30 "$api/releases/tags/$tag" --output "$work/notes.json" 2>/dev/null || return 0
  name=$(plutil -extract name raw -o - "$work/notes.json" 2>/dev/null | tr -d '\000-\010\013-\037' || true)
  body=$(plutil -extract body raw -o - "$work/notes.json" 2>/dev/null | tr -d '\000-\010\013-\037' || true)
  [ -z "$name" ] || out "Release: $name"
  [ -z "$body" ] || printf '%s\n' "$body" | awk 'NR <= 10 { print "  " $0 } NR == 11 { print "  ..." }' | { if [ "$json" = 1 ]; then cat >&2; else cat; fi; }
}

# Keeps the copy that is about to be replaced as the one previous version.
keep_previous() {
  [ -e "$app" ] && [ "$damaged" = 0 ] && [ "$current" != "$latest" ] || return 0
  pdir=$HOME/Library/Application\ Support/Glide/previous
  mkdir -p "$pdir" 2>/dev/null || return 0
  size=$(du -sk "$app" 2>/dev/null | awk '{ print $1 }')
  free=$(kb_free "$pdir")
  if [ -n "$free" ] && [ -n "$size" ] && [ "$free" -lt $((size * 2)) ]; then
    say "Not enough free space to keep Glide $current for a rollback, so it was not kept."
    return 0
  fi
  rm -rf "$pdir/Glide-new.tmp"
  if ditto "$app" "$pdir/Glide-new.tmp" 2>/dev/null; then
    rm -rf "$pdir"/Glide-*.app
    mv "$pdir/Glide-new.tmp" "$pdir/Glide-$current.app"
    log "kept previous $current"
  else
    rm -rf "$pdir/Glide-new.tmp"
    say "Could not keep Glide $current for a rollback; continuing."
  fi
}

# Preferences and Keychain items. Never in test mode: they belong to the user, whatever HOME says.
# Adds what could not be removed to $left.
remove_settings() {
  [ "$test_mode" = 0 ] || return 0
  defaults delete "$bundle_id" >/dev/null 2>&1 || true
  for s in "Glide custom endpoint" "Glide Anthropic API key" "Glide Bedrock API key" "Glide GitHub access" "Glide saved tasks key"; do
    # 44 means there is none, or none left. An item can be there once per account, so it goes on until then.
    n=0 rc=0
    while [ "$n" -lt 10 ]; do
      security delete-generic-password -s "$s" >/dev/null 2>&1 || { rc=$?; break; }
      n=$((n + 1))
    done
    [ "$rc" = 0 ] || [ "$rc" = 44 ] || left="$left  the Keychain item \"$s\" (delete it in the Keychain Access app)
"
  done
}

do_uninstall() {
  pick_folder
  app_state
  [ "$foreign" = 0 ] || die 8 "the app in $apps is not Glide." "Remove it yourself if you are sure."
  take_lock
  tidy
  [ ! -e "$app" ] || quit_app "$app"
  found=
  for d in "$HOME/.glide" "$HOME/Library/Application Support/Glide" "$HOME/Library/Logs/Glide"; do
    [ ! -e "$d" ] || found="$found$d|"
  done
  kept="Glide's settings, its permissions in macOS, and the keys it saved in your Keychain"
  # Asked before the app goes: macOS resets the permissions only of an app it can still find.
  erase=0
  oldifs=$IFS
  if [ "$purge" = 1 ]; then
    out "These will be deleted for good:"
    IFS='|'
    for d in $found; do out "  $d"; done
    IFS=$oldifs
    out "  $kept"
    if ( : </dev/tty ) 2>/dev/null; then
      printf 'Type y to delete them: ' >/dev/tty
      read -r answer </dev/tty || answer=
      case $answer in y | Y) erase=1 ;; esac
    else
      erase=unasked
    fi
  fi
  if [ "$erase" = 1 ] && [ "$test_mode" = 0 ]; then
    tccutil reset All "$bundle_id" >/dev/null 2>&1 || log "permissions not reset"
  fi
  if [ -e "$app" ]; then
    rm -rf "$app"
    say "Removed $app."
    say "If Glide is still listed in System Settings > General > Login Items, remove it there."
    status=removed
  else
    say "Glide is not installed in $apps."
    status=not-installed
  fi
  case $erase in
    1) ;;
    unasked)
      echo "Glide: no terminal to ask on, so your data was kept." >&2
      return 1
      ;;
    *)
      if [ "$purge" = 1 ]; then say "Your data was kept."
      elif [ -n "$found" ]; then
        say "Your Glide data was kept. Add --purge to remove it too:"
        IFS='|'
        for d in $found; do say "  $d"; done
        IFS=$oldifs
        say "  $kept"
      fi
      return 0
      ;;
  esac
  left=
  # The log is in one of these folders.
  logfile=
  IFS='|'
  for d in $found; do
    rm -rf "$d" 2>/dev/null || left="$left  $d
"
  done
  IFS=$oldifs
  remove_settings
  if [ -n "$left" ]; then
    printf 'Glide: some of your data could not be removed:\n%s' "$left" >&2
    status=failed
    return 1
  fi
  say "Your Glide data was removed."
}

do_list() {
  pick_folder
  app_state
  get "$api/releases?per_page=10" "$work/list.json" || die 3 "GitHub did not answer." "Check your connection and try again in a minute."
  i=0 versions_json='' first=''
  newest=''
  if resolve_latest; then newest=${tag#v}; fi
  out "Glide releases (installed: ${current:-none})"
  while [ "$i" -lt 10 ]; do
    t=$(plutil -extract "$i.tag_name" raw -o - "$work/list.json" 2>/dev/null) || break
    v=${t#v}
    i=$((i + 1))
    [ -n "$first" ] || first=$v
    [ -n "$newest" ] || newest=$first
    mark=
    [ "$v" != "$newest" ] || mark="latest"
    if [ -n "$current" ] && [ "$v" = "$current" ]; then mark="${mark:+$mark, }installed"; fi
    out "  $v${mark:+  ($mark)}"
    versions_json="${versions_json:+$versions_json,}\"$v\""
  done
  latest=$newest
  status=listed
}

do_rollback() {
  pick_folder
  app_state
  [ "$foreign" = 0 ] || die 8 "the app in $apps is not Glide." "Nothing was changed."
  pdir=$HOME/Library/Application\ Support/Glide/previous
  prev=$(ls -d "$pdir"/Glide-*.app 2>/dev/null | head -n 1 || true)
  [ -n "$prev" ] || die 1 "there is no earlier copy to go back to." "Glide keeps the version it replaced at its last update."
  [ -e "$app" ] || die 1 "Glide is not installed in $apps." "Run the installer without --rollback."
  pid=$(defaults read "$prev/Contents/Info.plist" CFBundleIdentifier 2>/dev/null || true)
  [ "$pid" = "$bundle_id" ] || die 8 "the saved copy is not Glide." "Delete $pdir and update again."
  prevver=$(installed_version "$prev")
  take_lock
  tidy
  quit_app "$app"
  rm -rf "$apps/Glide.app.new"
  ditto "$prev" "$apps/Glide.app.new" || die 6 "copying to $apps failed. Your current copy is unchanged." "Check the free disk space and that you can write to $apps."
  xattr -dr com.apple.quarantine "$apps/Glide.app.new" 2>/dev/null || true
  rm -rf "$apps/Glide.app.old"
  mv "$app" "$apps/Glide.app.old"
  mv "$apps/Glide.app.new" "$app"
  rm -rf "$pdir"/Glide-*.app
  mv "$apps/Glide.app.old" "$pdir/Glide-${current:-unknown}.app" || rm -rf "$apps/Glide.app.old"
  latest=$prevver
  status=rolled-back
  out "Rolled back Glide ${current:-(unknown version)} to $prevver in $apps"
  [ "$was_running" = 0 ] || relaunch "$app"
}

main() {
  while [ $# -gt 0 ]; do
    case $1 in
      --check) check=1 ;;
      --list) list=1 ;;
      --rollback) rollback=1 ;;
      --force) force=1 ;;
      --uninstall) uninstall=1 ;;
      --purge) purge=1 ;;
      --cleanup) cleanup_other=1 ;;
      --json) json=1 ;;
      --quiet) quiet=1 ;;
      --no-launch) launch=0 ;;
      --help | -h) usage; return 0 ;;
      --version)
        [ $# -ge 2 ] || { usage >&2; return 2; }
        want=${2#v}; shift
        case $want in '' | .* | *. | *..* | *[!0-9.]*) echo "Glide: '$want' is not a version like 2.0.63." >&2; return 2 ;; esac
        ;;
      --dir)
        [ $# -ge 2 ] || { usage >&2; return 2; }
        target=$2; shift
        ;;
      *) echo "Glide: unknown option $1" >&2; usage >&2; return 2 ;;
    esac
    shift
  done
  if [ "$purge" = 1 ] && [ "$uninstall" = 0 ]; then echo "Glide: --purge only works with --uninstall." >&2; return 2; fi

  if [ "$uninstall" = 1 ]; then action=uninstall
  elif [ "$rollback" = 1 ]; then action=rollback
  elif [ "$list" = 1 ]; then action=list
  elif [ "$check" = 1 ]; then action=check
  else action=install
  fi
  start_log
  log "start $action pid=$$"
  setup

  [ "$(uname)" = Darwin ] || die 5 "it only runs on macOS." "Use a Mac."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || die 5 "it needs macOS 14 or later." "Update macOS, then run this again."
  # A Rosetta shell reports an Intel processor on Apple Silicon.
  if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then processor=arm64; else processor=$(uname -m); fi

  read_policy
  case $action in
    uninstall) do_uninstall; return $? ;;
    rollback) do_rollback; return $? ;;
    list) do_list; return 0 ;;
  esac

  pick_folder
  app_state
  [ "$foreign" = 0 ] || die 8 "the app in $apps is not Glide (bundle id $id), so it was not touched." "Move it away or use --dir to install somewhere else."

  if [ "$check" = 0 ]; then
    mkdir -p "$apps" 2>/dev/null || true
    if [ ! -w "$apps" ] && [ -z "$target" ] && [ -z "${GLIDE_APPS:-}" ]; then
      other=
      [ ! -e "$app" ] || other=$app
      apps=$HOME/Applications
      app=$apps/Glide.app
      mkdir -p "$apps"
    fi
    [ -w "$apps" ] || die 6 "you cannot write to $apps." "Pick another folder with --dir."
    take_lock
    tidy
    app_state
    duplicate
  fi

  if [ "$policy_auto" = false ] && [ -e "$app" ] && [ "$damaged" = 0 ] && [ -z "$want" ]; then
    status=policy
    latest=$current
    if [ "$check" = 1 ]; then out "Installed: $current. Policy: automatic updates are off (the policy decided)."
    else say "Glide $current was left as is: your policy turns updates off. Use --force to override."; fi
    return 0
  fi

  if [ -n "$want" ]; then
    if [ -n "$policy_pin" ] && [ "$want" != "$policy_pin" ]; then
      status=policy
      out "Your policy pins Glide to $policy_pin, so $want was not installed. Use --force to override."
      return 0
    fi
    tag=v$want
  elif [ -n "$policy_pin" ]; then
    tag=v$policy_pin policy_used=1
  else
    step "Checking for the newest version..."
    resolve_latest || die 3 "GitHub did not answer." "Check your connection and try again in a minute."
  fi
  latest=${tag#v}
  base=$downloads/$tag
  log "installed=${current:-none} damaged=$damaged target=$latest policy_pin=${policy_pin:-none}"

  if [ "$check" = 1 ]; then
    while IFS= read -r d; do
      for x in "$d/Glide.app.old" "$d/Glide.app.new"; do [ ! -e "$x" ] || out "Leftover from an interrupted run: $x"; done
    done <<EOF
$(scan_dirs)
EOF
    [ -z "$other" ] || out "Another copy of Glide is in $(dirname "$other")."
    note=
    [ "$policy_used" = 0 ] || note=" (pinned by your policy; the policy decided)"
    if [ ! -e "$app" ]; then
      out "Glide is not installed. Latest: $latest$note"
      return 11
    fi
    if [ "$damaged" = 1 ]; then
      out "Installed: damaged copy in $apps. Latest: $latest$note"
      return 10
    fi
    out "Installed: $current. Latest: $latest$note"
    case $(compare "$current" "$latest") in
      lt | unknown) return 10 ;;
      *) return 0 ;;
    esac
  fi

  if [ ! -e "$app" ]; then
    say "Installing Glide $latest in $apps"
    status=installed
  elif [ "$damaged" = 1 ]; then
    say "The Glide in $apps is damaged. Reinstalling Glide $latest"
    status=reinstalled
  else
    case $(compare "$current" "$latest") in
      eq)
        if [ "$force" = 0 ]; then say "Glide $current is already up to date."; status=up-to-date; return 0; fi
        say "Reinstalling Glide $latest"
        status=reinstalled
        ;;
      gt)
        if [ "$force" = 0 ]; then
          if [ "$policy_used" = 1 ]; then say "Glide $current is newer than the version your policy pins ($latest), so it was left alone."
          else say "Glide $current is newer than the release $latest, so it was left alone. Use --force to replace it."; fi
          status=newer
          return 0
        fi
        say "Replacing Glide $current with $latest"
        status=updated
        ;;
      *)
        say "Updating Glide ${current:-(unknown version)} to $latest"
        status=updated
        ;;
    esac
  fi
  step "Getting release details..."
  show_notes

  get "$base/SHA256SUMS.txt" "$work/SHA256SUMS.txt" || die 3 "the release $tag could not be downloaded." "Check your connection, and the version with --list."
  zip=$(awk 'NR == 1 { print $2 }' "$work/SHA256SUMS.txt")
  # The name comes from the network and becomes a path, so only a release name is accepted.
  case $zip in
    */* | '') die 4 "the release has an unexpected file name." "Do not use this download; report it to the project." ;;
    Glide-*-macos-*.zip) ;;
    *) die 4 "the release has an unexpected file name." "Do not use this download; report it to the project." ;;
  esac
  z=${zip#Glide-}
  [ "${z%%-macos-*}" = "$latest" ] || die 4 "the release's file does not match its version." "Do not use this download; report it to the project."
  case $zip in
    *-universal.zip) ;;
    *-"$processor".zip) ;;
    *) die 5 "this release does not run on this Mac's processor." "Glide needs a Mac with an Apple chip (M1 or later)." ;;
  esac
  step "Checking the release's signature..."
  verify_signature

  # shellcheck disable=SC2086
  size=$(curl --silent --location $proto --retry 3 --retry-all-errors --connect-timeout 15 --max-time 60 --head "$base/$zip" 2>/dev/null |
    awk 'tolower($1) == "content-length:" { n = $2 + 0 } END { print n + 0 }')
  if [ "${size:-0}" -gt 0 ]; then
    need_kb=$((size * 3 / 1024))
    need_space "$work"
    need_space "$apps"
  fi

  say "Downloading $zip"
  meter=--silent
  if [ "$quiet" = 0 ] && [ -t 2 ]; then meter=--progress-bar; fi
  if ! from_mirror "$meter"; then
    [ -z "$mirror" ] || step "Downloading from GitHub instead..."
    get "$base/$zip" "$work/$zip" "$meter" || die 3 "the release could not be downloaded." "Check your connection and try again."
    matches_checksum || die 4 "the download does not match its checksum. Nothing was installed." "Try again; if it keeps happening, report it."
  fi
  sha=$(awk 'NR == 1 { print $1 }' "$work/SHA256SUMS.txt")
  say "Installed: ${current:-none}. Target: $latest. SHA-256 verified: $sha"
  say "Unpacking and installing..."
  ditto -x -k "$work/$zip" "$work/unzipped"
  [ -d "$work/unzipped/Glide.app" ] || die 4 "the download does not contain Glide.app." "Report it to the project."
  if [ "$test_mode" = 0 ]; then
    codesign --verify "$work/unzipped/Glide.app" || die 4 "the app's signature is broken. Nothing was installed." "Do not use this download; report it to the project."
  fi

  was_running=0
  # The new copy quits straight away while another one runs. Another user's Glide does not matter.
  if [ -n "$other" ] && pgrep -U "$(id -u)" -f "$other/Contents/MacOS/Glide" >/dev/null 2>&1; then quit_app "$other"; fi
  other_ran=$was_running
  if [ -e "$app" ]; then quit_app "$app"; keep_previous; fi
  [ "$other_ran" = 0 ] || was_running=1
  # The slow copy happens beside the app; the swap is two renames.
  rm -rf "$apps/Glide.app.new"
  ditto "$work/unzipped/Glide.app" "$apps/Glide.app.new" || die 6 "copying to $apps failed. Your old copy is unchanged." "Check the free disk space and that you can write to $apps."
  xattr -dr com.apple.quarantine "$apps/Glide.app.new" 2>/dev/null || true
  rm -rf "$apps/Glide.app.old"
  [ ! -e "$app" ] || mv "$app" "$apps/Glide.app.old"
  mv "$apps/Glide.app.new" "$app"
  rm -rf "$apps/Glide.app.old"

  if [ -z "${GLIDE_APPS:-}" ] && [ -z "$target" ]; then relaunch "$app"
  elif [ "$was_running" = 1 ]; then relaunch "$app"
  fi
  if [ "$quiet" = 1 ] || [ ! -t 2 ]; then out "Glide $latest is installed in $apps"; else paint 32 "Glide $latest is installed in $apps"; fi
  next_steps
}

main "$@"
