<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="Glide app icon">

# Glide

**Ask your Mac to do something, and watch it happen.**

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

New releases are paused for now while more changes land. They are published on this repository's [Releases page](https://github.com/cw-achovatiya/glide/releases).

The repository is private. Downloading and updating need a GitHub account that has access to it.

With GitHub's [gh](https://cli.github.com) tool installed and signed in (`gh auth login`), open **Terminal**, paste this line and press Return:

```sh
gh release download --repo cw-achovatiya/glide --pattern install.sh --output - | sh
```

It downloads the latest release, checks it against its checksum, puts Glide in Applications and opens it. Without gh, the script also takes a token in `GH_TOKEN`. After that Glide updates itself: it installs a new version only if it carries the project's signature, and reopens while you are not using it. It reads releases as your gh sign-in, or, without gh, with a GitHub token you paste once in Settings > General > About, where the switch is too. Then install [Claude Code](https://claude.com/claude-code) and sign in, if you have not already.

Glide is not notarised by Apple. Installing this way skips Apple's malware check, so install it only if you trust this project. [Read the script](scripts/install.sh) first if you like.

### Or download it yourself

1. Signed in to GitHub, get the zip from the [latest release](https://github.com/cw-achovatiya/glide/releases/latest), unzip it and move **Glide** to **Applications**.
2. Open Glide. macOS says it could not verify it. Click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to Glide.

Each release has `SHA256SUMS.txt`, so you can check the zip, and `SHA256SUMS.txt.sig`, its signature.

### Or let Claude Code set it up

If you already use [Claude Code](https://claude.com/claude-code), paste this into it. It installs Glide with you and waits whenever you need to act.

```text
Set up Glide on this Mac for me. It is a private, open source app that lets me control my Mac by voice. Go step by step and wait for me when I need to act.

1. Check that I have macOS 14 or later and that the gh tool is installed and signed in (gh auth status). If not, tell me how to fix it and wait.
2. Read the install script with: gh api repos/cw-achovatiya/glide/contents/scripts/install.sh?ref=work -H "Accept: application/vnd.github.raw". Tell me in a few lines what the install will do. Do not run anything until I say yes.
3. Run: gh release download --repo cw-achovatiya/glide --pattern install.sh --output - | sh
4. Check that Claude Code is installed and signed in (claude auth status). Never ask me for a key or password in this chat.
5. Walk me through the macOS permissions Glide asks for, one at a time. I will allow each one myself.
6. macOS may say it could not verify Glide. Tell me to click Done, then open System Settings > Privacy & Security and click Open Anyway.
7. Leave "ask before send, post, pay and delete" on.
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
| Turn on **Hands-free** (Settings > Voice) | Just talk. Glide acts when you speak to it and ignores the rest. Say "that's all Glide" to turn it off |
| Open **Chat** from the menu bar | The whole conversation, spoken or typed, at the side of your screen. Pick the model at the top, add to a task while it works |
| Turn on **Don't interrupt** (menu bar, **⌃⌥D**, or say "don't interrupt") | While a task runs, your clicks, keys and scrolls no longer pause it, and hands-free hears only "stop" and "you can be interrupted". Esc still pauses and stops, Glide still asks before sending, paying or deleting. It turns off when the task ends; the menu bar icon shows a moon while it is on |
| Save a task (Settings > General > Saved tasks) | Give a request a name, then run it from the menu bar or say "run" and its name. Glide does it fresh each time, with the same checks as when you type it |

Things you could ask:

- "Open Chrome and search for the weather in Surat"
- "Reply to the last email saying I'll join at four"
- "Find 25 leads for our product on LinkedIn and skip anyone already in leads.csv in my Downloads" (turn on Settings > Brain > Read and save files)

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

**Apps Glide must never touch** (Settings > General > Safety): Glide checks this list before every step and before it reads anything. It will not click, type, scroll or open anything in these apps, it does not read their window titles or element lists, and their windows are left out of the screen pictures it takes, the area you mark and the pointer ring, so the AI never sees them. Screen pictures come from ScreenCaptureKit with these apps excluded; if one comes on screen after capture started, capture restarts without it, and if it cannot be left out no picture is taken. If one is in front, every step that would land in it is refused. Voice typing still types what you say into them. With terminal commands turned on, the AI is told to leave them alone but a command cannot be checked the same way.

## What leaves your Mac

- **Your requests and pictures of your screen** go to Anthropic through Claude Code while Glide works on a task. So does anything its tools read for that task, including files if you turned that on.
- **Pictures you add to a message** (attached, pasted, dropped, or an area you mark on screen) are sent with it, shrunk to at most 1568 pixels on the long side, to whichever AI you picked: Anthropic, Antigravity (Google) or your custom server. A marked area is a picture of that part of your screen, with Glide's own windows left out. When you begin speaking a request with words like "this" or "here", the frame also gets a ring where your pointer was, and the AI is told its position.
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
| `chat.json`, `attachments/` | The current chat, and the pictures added to its messages. New chat or Delete activity removes the pictures |
| `lessons.md`, `playbook.md` | What Glide has learned about doing tasks |
| `saved-tasks.json` | Your saved tasks: each name and its words |
| `improve/`, `improve.log` | Learning history, its log, and backups of code it replaced |
| `system-prompt.txt`, `gate-prompt.txt` | The instructions last given to Claude, including your "Always keep in mind" text |
| `mcp-*.json`, `busy` | Temporary files used while Glide runs |
| `reports/` | Problem reports, written when Glide freezes or crashes, or from the menu's Report a problem. App stacks, the voice log, macOS crash reports and audio and display device names. Nothing is sent by itself |

Your settings are in the macOS defaults domain `dev.glide.app`.

## Deleting it

- Requests, attached pictures and token counts: Settings > Activity > Delete activity.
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

Releases are run by hand: the Release workflow in GitHub Actions tests, builds, signs and publishes to this repository. Versions are `major.minor.patch`: `VERSION` holds the first two, and the patch is the commit count. Each release has the zip, `SHA256SUMS.txt` and its signature `SHA256SUMS.txt.sig`.

To keep the newest zip in `~/Glide-latest` on your Mac (it needs gh signed in), run once:

```sh
./scripts/fetch-latest.sh --schedule
```

To publish without waiting for GitHub, from a clean checkout so uncommitted edits are not shipped. Push the commit first:

```sh
git push
GLIDE_PACKAGE="$PWD/dist" ./build.sh
# Needs the private signing key in UPDATE_SIGNING_KEY; Glide's updater refuses a release without this file.
swift scripts/update-key.swift sign dist/SHA256SUMS.txt >dist/SHA256SUMS.txt.sig
cp scripts/install.sh dist/install.sh
gh release create "v$(cat VERSION).$(git rev-list --count HEAD)" dist/* --target "$(git rev-parse HEAD)" --generate-notes
```

## More

- [Contributing](CONTRIBUTING.md): how to report a bug, suggest a change or send a pull request
- [Security](SECURITY.md): how to report a security problem privately
- [Changelog](CHANGELOG.md): what changed in each version
- [Third-party notices](THIRD_PARTY_NOTICES.md): open source code Glide uses

## Licence

[MIT](LICENSE)
