<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="Glide app icon">

# Glide

**Ask your Mac to do something, and watch it happen.**

[![Latest release](https://img.shields.io/github/v/release/cw-achovatiya/glide?label=release)](https://github.com/cw-achovatiya/glide/releases/latest)
[![Release workflow](https://github.com/cw-achovatiya/glide/actions/workflows/release.yml/badge.svg)](https://github.com/cw-achovatiya/glide/actions/workflows/release.yml)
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

Open **Terminal**, paste this line and press Return:

```sh
curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
```

It downloads the latest release, checks it against its checksum, puts Glide in Applications and opens it. Then install [Claude Code](https://claude.com/claude-code) and sign in, if you have not already.

Glide is not notarised by Apple. Installing this way skips Apple's malware check, so install it only if you trust this project. [Read the script](scripts/install.sh) first if you like.

### Or download it yourself

1. Get the zip from the [latest release](https://github.com/cw-achovatiya/glide/releases/latest), unzip it and move **Glide** to **Applications**.
2. Open Glide. macOS says it could not verify it. Click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to Glide.

Each release has `SHA256SUMS.txt`, so you can check the zip.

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
| Turn on **Hands-free** (Settings > Voice) | Just talk. Glide acts when you speak to it and ignores the rest. Say "that's all Glide" to turn it off |
| Switch the chat to **Complex** | For long jobs: a stronger model, file access, and you can guide it as it works |

Things you could ask:

- "Open Chrome and search for the weather in Surat"
- "Reply to the last email saying I'll join at four"
- "Find 25 leads for our product on LinkedIn and skip anyone already in leads.csv in my Downloads" (Complex mode)

Glide can also answer out loud when you ask by voice (Settings > Voice > Answer out loud). Add standing instructions in Settings > General > Always keep in mind, for example "my browser is Chrome".

<p align="center">
  <img src="docs/images/chat.png" width="280" alt="Quick chat: Glide opens Chrome, searches and replies with the weather, then starts on an email reply">
  &nbsp;&nbsp;
  <img src="docs/images/chat-complex.png" width="266" alt="Complex mode: Glide reports progress on a longer job while it works">
</p>
<p align="center"><sub>Sample conversations. Left: a quick task. Right: a long job in Complex mode.</sub></p>

## How it works

```mermaid
flowchart LR
    A["You ask<br/>(voice or text)"] --> B["Glide looks at<br/>your screen"]
    B --> C["Claude decides<br/>the next step"]
    C --> D["Glide clicks<br/>and types"]
    D -->|"not done yet"| B
    D -->|"done"| E["Glide replies"]
```

Glide sends your request, a picture of the screen and a list of what is on it to Claude through Claude Code. Claude picks the next step. Glide does it, looks again, and repeats until the task is done. Settings > Brain can also switch to Antigravity or a custom Anthropic-compatible server.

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

- **Off:** running terminal commands and editing files (Settings > Brain).
- **Off:** learning from your tasks and letting Glide change its own code (Settings > Learning).
- **On:** web search and helper agents.

Glide is instructed to ask before it pays for anything.

## What leaves your Mac

- **Your requests and pictures of your screen** go to Anthropic through Claude Code while Glide works on a task. So does anything its tools read for that task, including files if you turned that on.
- **A list of what is on screen in the app in front**: the names, roles and positions of its buttons, fields, links and text, and the values in its fields, read through Accessibility, plus text read from the screen picture when an app lists little. It goes with the pictures above and can include text that never shows in a picture, such as a field's full contents. Password fields are listed without their contents. `defaults write dev.glide.app elementControl -bool false` turns this off.
- **Web searches and page fetches** happen if "Search the web" is on.
- **Push-to-talk audio** is turned into text on your Mac when macOS supports that for your language. When it does not, the audio is sent to Apple. Settings > Voice says which applies.
- **Hands-free** only starts if your language can be recognised on your Mac. Every phrase it hears, including ones not meant for Glide, is sent to Claude as text so it can decide whether you were talking to it.
- **Learning from your tasks**, if you turn it on, sends the activity log and current lessons to Claude once a day. If "Let it fix its own code" is also on, Claude is given a copy of this project to work on a fix.

## Where data is stored

Everything Glide keeps itself is in `~/.glide`:

| File | Contents |
|---|---|
| `journal.jsonl` | Your last 500 requests, the steps taken, errors and the start of each reply. Text Glide typed is recorded only as a character count |
| `usage.jsonl` | Token counts |
| `lessons.md`, `playbook.md` | What Glide has learned about doing tasks |
| `improve/`, `improve.log` | Learning history, its log, and backups of code it replaced |
| `system-prompt.txt`, `gate-prompt.txt` | The instructions last given to Claude, including your "Always keep in mind" text |
| `mcp-*.json`, `busy` | Temporary files used while Glide runs |
| `reports/` | Problem reports, written when Glide freezes or crashes, or from the menu's Report a problem. App stacks, the voice log, macOS crash reports and audio and display device names. Nothing is sent by itself |

Your settings are in the macOS defaults domain `dev.glide.app`.

## Deleting it

- Requests and token counts: Settings > Activity > Delete activity.
- Everything: quit Glide, then

```sh
rm -rf ~/.glide /Applications/Glide.app
defaults delete dev.glide.app
```

If you turned on "Open Glide when I log in", turn it off first. You can remove Glide's permissions in System Settings > Privacy & Security.

## Build and install

```sh
./build.sh
```

This builds Glide, quits a running copy, replaces `/Applications/Glide.app` and opens it. Keep this folder where it is: the optional learning feature runs `improve.py` from here.

## Releases

Every push to `work` is tested, built and released by GitHub Actions. If no Mac is free, a run every three hours picks it up. Versions are `major.minor.patch`: `VERSION` holds the first two, and the patch is the commit count. Each release has the zip and `SHA256SUMS.txt`.

To keep the newest zip in `~/Glide-latest` on your Mac, run once:

```sh
./scripts/fetch-latest.sh --schedule
```

To publish without waiting for GitHub, from a clean checkout so uncommitted edits are not shipped. Push the commit first:

```sh
git push
GLIDE_PACKAGE="$PWD/dist" ./build.sh
gh release create "v$(cat VERSION).$(git rev-list --count HEAD)" dist/* --target "$(git rev-parse HEAD)" --generate-notes
```

## More

- [Contributing](CONTRIBUTING.md): how to report a bug, suggest a change or send a pull request
- [Security](SECURITY.md): how to report a security problem privately
- [Changelog](CHANGELOG.md): what changed in each version
- [Third-party notices](THIRD_PARTY_NOTICES.md): open source code Glide uses

## Licence

[MIT](LICENSE)
