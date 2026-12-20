<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="Glide app icon">

# Glide

**Ask your Mac to do something, and watch it happen.**

[![Latest release](https://img.shields.io/github/v/release/cw-achovatiya/glide)](https://github.com/cw-achovatiya/glide/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

[Download](#download) · [What it can do](#what-it-can-do) · [Privacy](#what-leaves-your-mac) · [Build from source](#build-and-install)

</div>

---

Glide is a menu bar app for macOS that does things on your Mac when you ask. Hold ⌥Space to talk or tap it to type (you can change the shortcut). Glide looks at your screen, then clicks and types for you. It uses Claude, through the Claude Code command line tool, to decide what to do. Press Esc twice to stop it.

<p align="center">
  <img src="docs/images/pill-working.png" width="500" alt="Glide's status bar while it works: 'Opening the message', with Pause and Stop buttons">
</p>

## Download

Releases are published on this repository's [Releases page](https://github.com/cw-achovatiya/glide/releases).

No GitHub account is needed. Open **Terminal**, paste this line and press Return:

```sh
curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
```

It installs the latest release, checks it against its checksum, and opens Glide. It shows each step and a download bar, and ends by telling you what is left to do, such as installing or signing in to Claude Code. Run it again any time: it does nothing if you are up to date, updates an older copy (quitting Glide first and reopening it after), and leaves a newer development build alone. Add options after `sh -s --`, for example `... | sh -s -- --check`:

| Option | What it does |
|---|---|
| `--check` | Shows installed and latest version, leftovers and a second copy; changes nothing. Exit 0 current, 10 update available, 11 not installed |
| `--list` | The latest 10 releases, marking the installed and the latest one |
| `--version X.Y.Z` | Installs that release. A downgrade also needs `--force` |
| `--force` | Reinstalls even if the version is the same or newer, and ignores a policy file |
| `--rollback` | Goes back to the copy kept from before the last update (one copy, in `~/Library/Application Support/Glide/previous`) |
| `--uninstall` | Quits Glide and removes the app. Your data stays; add `--purge` to remove it too, after you confirm with y |
| `--cleanup` | Also removes a second copy of Glide (in `/Applications` and `~/Applications`) |
| `--dir FOLDER` | Installs into FOLDER instead of Applications |
| `--json` | One JSON result on stdout (`action`, `installed_before`, `installed_after`, `latest`, `status`, `exit_code`); text goes to stderr |
| `--quiet`, `--no-launch`, `--help` | Less output, do not open Glide, list the options |

Running the same line again is the update path. It also tidies up after an interrupted run (restores or removes `Glide.app.old` and `Glide.app.new`), reinstalls a damaged copy, and refuses (exit 8) to overwrite an app that is not Glide. Every run is logged in `~/Library/Logs/Glide/install.log`.

A company can set a policy in `/Library/Application Support/Glide/policy.json` (or the same folder in the home folder): `{"pin":"2.0.63"}` installs only that version, `{"autoUpdate":false}` installs only when nothing is installed. `--force` overrides it. Notarisation, a pkg installer and MDM packaging need an Apple Developer account and are not part of this.

Exit codes: 0 done, 1 failed, 2 wrong usage, 3 network or release not found, 4 checksum or signature wrong, 5 unsupported macOS or processor, 6 no disk space or no access, 7 another install running, 8 the app there is not Glide, 10 update available, 11 not installed. After that Glide updates itself: it installs a new version only if it carries the project's signature, and reopens while you are not using it. Then install [Claude Code](https://claude.com/claude-code) and sign in, if you have not already.

Glide is not notarised by Apple. Installing this way skips Apple's malware check, so install it only if you trust this project. [Read the script](scripts/install.sh) first if you like.

### Or download it yourself

1. Get the zip from the [latest release](https://github.com/cw-achovatiya/glide/releases/latest), unzip it and move **Glide** to **Applications**.
2. Open Glide. macOS says it could not verify it. Click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to Glide.

Each release has `SHA256SUMS.txt`, so you can check the zip, and `SHA256SUMS.txt.sig`, its signature.

### Or let Claude Code set it up

If you already use [Claude Code](https://claude.com/claude-code), paste this into it. It installs Glide with you and waits whenever you need to act.

```text
Set up Glide on this Mac for me. It is an open source app that lets me control my Mac by voice. Go step by step and wait for me when I need to act.

1. Check that I have macOS 14 or later.
2. Read the install script with: curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh. Tell me in a few lines what the install will do. Do not run anything until I say yes.
3. Run: curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
4. Check that Claude Code is installed and signed in (claude auth status). Never ask me for a key or password in this chat.
5. Walk me through the macOS permissions Glide asks for, one at a time. I will allow each one myself.
6. macOS may say it could not verify Glide. Tell me to click Done, then open System Settings > Privacy & Security and click Open Anyway.
7. Leave Settings > General > Safety > Ultra free mode off.
8. Finish with a test: I hold the talk key and say "Open Notes".
```

### Requirements

- macOS 14 or later
- [Claude Code](https://claude.com/claude-code), installed and signed in. Glide looks for `claude` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and `~/.claude/local`
- Swift 6, only if you build it yourself

## What it can do

| You do | What happens |
|---|---|
| Hold **⌥Space** and speak | Glide hears your request and does it on screen |
| Tap **⌥Space** and type | Same, without talking |
| Hold **right ⌥** and speak | Voice typing: Glide types what you say and nothing else. Double-tap to keep it on. The key can be changed |
| Press **Esc** | Pauses Glide. Press Esc again to stop |
| Turn on **Hands-free** (Settings > Voice) | Just talk. Glide acts when you speak to it and ignores the rest. Say "that's all Glide", or press the stop button on the "Listening" pill, to turn it off |
| Talk while Glide is speaking | It stops and listens to you (hands-free) |
| Say "scroll slowly", then "faster", "slower" or "stop" | Glide scrolls at reading pace |
| Say "go to the window on the left" or "the app above Claude" | Glide brings that window to the front |
| Open **Chat** from the menu bar | The whole conversation, spoken or typed, at the side of your screen. Pick the model at the top, add to a task while it works |
| Turn on **Don't interrupt** (menu bar, **⌃⌥D**, or say "don't interrupt") | While a task runs, your clicks, keys and scrolls no longer pause it, and hands-free hears only "stop" and "you can be interrupted". Esc still pauses and stops, Glide still asks before sending, paying or deleting. It turns off when the task ends; the menu bar icon shows a moon while it is on |
| Save a task (Settings > General > Saved tasks) | Give a request a name, then run it from the menu bar or say "run" and its name. Glide does it fresh each time, with the same checks as when you type it |

Things you could ask:

- "Open Chrome and search for the weather in Surat"
- "Reply to the last email saying I'll join at four"
- "Find 25 leads for our product on LinkedIn and skip anyone already in leads.csv in my Downloads" (turn on Settings > AI > Read and save files)

Glide can also answer out loud when you ask by voice (Settings > Voice > Answer out loud). Add standing instructions in Settings > General > Always keep in mind, for example "my browser is Chrome". Names and Hinglish words Glide mishears go in Settings > Voice > Words to know; every speech model listens for them. While a task runs, the Mac and its display stay awake, except while Glide waits for your answer or is paused, and they can sleep again as soon as it ends.

<p align="center">
  <img src="docs/images/chat.png" width="280" alt="Chat: Glide opens Chrome, searches and replies with the weather, then starts on an email reply">
  &nbsp;&nbsp;
  <img src="docs/images/chat-long.png" width="266" alt="A long job: Glide reports progress while it works">
</p>
<p align="center"><sub>Sample conversations. Left: a quick task. Right: a long job, with progress as it goes.</sub></p>

## How it works

```mermaid
flowchart LR
    A["You ask<br/>(voice or text)"] --> B["Glide looks at<br/>your screen"]
    B --> C["Claude decides<br/>the next step"]
    C --> D["Glide clicks<br/>and types"]
    D -->|"not done yet"| B
    D -->|"done"| E["Glide replies"]
```

Glide sends your request, a picture of the screen and a list of what is on it to Claude through Claude Code. Claude picks the next step. Glide does it, looks again, and repeats until the task is done. Settings can also switch to Antigravity, your ChatGPT plan through the Codex CLI (beta) or a custom Anthropic-compatible server.

## Permissions

On first launch Glide opens Settings > Permissions, which also shows whether Claude Code is installed and signed in.

| Permission | What it is for |
|---|---|
| Screen Recording | Seeing your screen |
| Accessibility | Clicking and typing |
| Microphone | Hearing you |
| Speech Recognition | Turning what you say into text |

## What Glide is allowed to do

On a new install:

- **Off:** running terminal commands and editing files (Settings > AI).
- **Off:** learning from your tasks and letting Glide change its own code (Settings > Learning).
- **On:** web search and helper agents.

**Questions before risky steps.** Glide asks before it pays or orders. It sends, posts or deletes without asking only when your typed or push-to-talk request says so; speech heard hands-free never permits it. Turn on **Ask me before every send or post** (Settings > General > Safety) to be asked every time. **Ultra free mode**, off by default, asks only before paying or ordering and deleting for good, so overheard hands-free speech can then send and post. Typing into password fields and the dangerous shell commands Glide recognises are always refused.

**Apps Glide must never touch** (Settings > General > Safety): Glide checks this list before every step and before it reads anything. It will not click, type, scroll or open anything in these apps, it does not read their window titles or element lists, and their windows are left out of the screen pictures it takes, the area you mark and the pointer ring, so the AI never sees them. Screen pictures come from ScreenCaptureKit with these apps excluded; if one comes on screen after capture started, capture restarts without it, and if it cannot be left out no picture is taken. If one is in front, every step that would land in it is refused. Voice typing still types what you say into them. With terminal commands turned on, the AI is told to leave them alone but a command cannot be checked the same way.

## What leaves your Mac

- **Your requests and pictures of your screen** go to the AI you picked (by default Anthropic, through Claude Code; otherwise Google, OpenAI or your server) while Glide works on a task. So does anything its tools read for that task, including files if you turned that on.
- **Pictures you add to a message** (attached, pasted, dropped, or an area you mark on screen) are sent with it, shrunk to at most 1568 pixels on the long side, to whichever AI you picked: Anthropic, Antigravity (Google) or your custom server. A marked area is a picture of that part of your screen, with Glide's own windows left out. When you begin speaking a request with words like "this" or "here", the frame also gets a ring where your pointer was, and the AI is told its position.
- **A list of what is on screen in the app in front**: the names, roles and positions of its buttons, fields, links and text, and the values in its fields, read through Accessibility, plus text read from the screen picture when an app lists little. It goes with the pictures above and can include text that never shows in a picture, such as a field's full contents. Password fields are listed without their contents. `defaults write dev.glide.app elementControl -bool false` turns this off.
- **Web searches and page fetches** happen if "Search the web" is on.
- **Push-to-talk audio** is turned into text on your Mac when macOS supports that for your language. When it does not, the audio is sent to Apple. Settings > Voice says which applies.
- **Hands-free** only starts if your language can be recognised on your Mac. Every phrase it hears, including ones not meant for Glide, is sent to the AI you picked as text so it can decide whether you were talking to it.
- **Updates and downloads:** update checks and the installer contact GitHub. Speech and voice models you choose to download come from their publishers.
- **Learning from your tasks**, if you turn it on, sends the activity log and current lessons to Claude once a day. If "Let it fix its own code" is also on, Claude is given a copy of this project to work on a fix.

## Where data is stored

Everything Glide keeps itself is in `~/.glide`:

| File | Contents |
|---|---|
| `journal.jsonl` | Your last 500 requests, the steps taken, errors and the start of each reply. Text Glide typed is recorded only as a character count |
| `usage.jsonl` | Token counts |
| `chat.json`, `attachments/` | The current chat, and the pictures added to its messages. New chat or Delete activity removes the pictures |
| `lessons.md`, `playbook.md` | What Glide has learned about doing tasks |
| `saved-tasks.json` | Your saved tasks: each name and its words |
| `improve/`, `improve.log` | Learning history, its log, and backups of code it replaced |
| `system-prompt.txt`, `gate-prompt.txt` | The instructions last given to Claude, including your "Always keep in mind" text |
| `mcp-*.json`, `busy` | Temporary files used while Glide runs |
| `reports/` | Problem reports, written when Glide freezes or crashes, or from the menu's Report a problem. App stacks, the voice log, macOS crash reports and audio and display device names. Nothing is sent by itself |

Recordings of what you say are in `~/Library/Application Support/Glide/audio-backup`, so nothing is lost if it is not understood. Audio that was understood is deleted right away (or after the time set in Settings); audio that was not is kept for 24 hours. The folder is capped at 200 MB. The same Application Support folder holds downloaded models and the previous version, and logs are in `~/Library/Logs/Glide`.

Your settings are in the macOS defaults domain `dev.glide.app`.

## Deleting it

- Requests, attached pictures and token counts: Settings > Activity > Delete activity.
- Everything: quit Glide, then

```sh
rm -rf ~/.glide ~/Library/Application\ Support/Glide ~/Library/Logs/Glide /Applications/Glide.app
defaults delete dev.glide.app
```

If you turned on "Open Glide when I log in", turn it off first. You can remove Glide's permissions in System Settings > Privacy & Security.

## Build and install

```sh
./build.sh
```

This builds Glide, quits a running copy, replaces `/Applications/Glide.app` and opens it. Keep this folder where it is: the optional learning feature runs `improve.py` from here.

## Releases

Releases are run by hand: build from a clean clone of the tag with `GLIDE_PACKAGE=dist ./build.sh`, sign with `./scripts/sign-release.sh dist`, then publish with `gh release create`. The Release workflow in GitHub Actions does the same, when started by hand. Versions are `major.minor.patch`: `VERSION` holds the first two, and the patch is the commit count. Each release has the zip, `SHA256SUMS.txt` and its signature `SHA256SUMS.txt.sig`.

To keep the newest zip in `~/Glide-latest` on your Mac (it needs gh signed in), run once:

```sh
./scripts/fetch-latest.sh --schedule
```

### The update key

Glide's in-app updater installs only releases whose `SHA256SUMS.txt` is signed with the project's Ed25519 key. Make the key pair once:

```sh
swift scripts/update-key.swift generate
cp ~/.glide-release/updates.pub updates.pub
```

`~/.glide-release/updates.key` is the private half. Keep it only on your Mac (it is `chmod 600`), back it up somewhere safe, and never commit it. If it is lost, copies already installed cannot update themselves any more; they need the install line again. `updates.pub` is public and goes in the repository: `build.sh` puts it in the app's Info.plist. A build without it has updates switched off (Settings shows "Updates are off in this copy."). For the Release workflow, store the private key's text as the `UPDATE_SIGNING_KEY` secret.

### Publishing

To publish without waiting for GitHub, from a clean checkout so uncommitted edits are not shipped. Push the commit first:

```sh
git push
GLIDE_PACKAGE="$PWD/dist" ./build.sh        # zip, dmg and SHA256SUMS.txt in dist
./scripts/sign-release.sh dist              # SHA256SUMS.txt.sig, checked against updates.pub
cp scripts/install.sh dist/install.sh
gh release create "v$(cat VERSION).$(git rev-list --count HEAD)" dist/* --target "$(git rev-parse HEAD)" --generate-notes
```

Upload `SHA256SUMS.txt.sig` with the rest: the updater refuses a release without it. `sign-release.sh` reads the key from `GLIDE_UPDATE_KEY` (default `~/.glide-release/updates.key`) and refuses a key file other users can read.

### How Glide updates itself

With Settings > General > Update automatically on (the default), Glide:

1. Checks at most once every 6 hours, plus a random delay of up to 30 minutes, and only while no task, dictation or conversation is going on. No GitHub account is needed; a signed-in `gh` or a saved token is used only if GitHub's anonymous rate limit is reached, and then the release page's download links are used.
2. Downloads `SHA256SUMS.txt` and its signature, checks the signature, and only then downloads the zip, which must match its checksum, be newer than the running version, and carry the same app identifier and code signature.
3. Installs it while you are not using Glide, keeps the replaced version in `~/Library/Application Support/Glide/previous` (only one), and reopens.
4. If the new version does not run for 60 seconds or quit normally, the next launch puts the previous version back and skips the bad one.

A new major version (the first number) waits for you to click Install in Settings. Every step is written to `~/Library/Logs/Glide/update.log` (kept under 1 MB). An organisation can set rules in `/Library/Application Support/Glide/policy.json`, or a user in `~/Library/Application Support/Glide/policy.json`: `{"autoUpdate": false}` stops automatic checks, and `{"pin": "2.0.400"}` installs only that version. A policy file that cannot be read, has an unknown key, or is a symlink stops all installs, including by hand.

## More

- [Contributing](CONTRIBUTING.md): how to report a bug, suggest a change or send a pull request
- [Security](SECURITY.md): how to report a security problem privately
- [Changelog](CHANGELOG.md): what changed in each version
- [Third-party notices](THIRD_PARTY_NOTICES.md): open source code Glide uses

## Licence

[MIT](LICENSE)
