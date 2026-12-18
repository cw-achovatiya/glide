# Glide

Glide is a menu bar app for macOS that does things on your Mac when you ask. Hold ⌥Space to talk or tap it to type (you can change the shortcut). Glide looks at your screen, then clicks and types for you. It uses Claude, through the Claude Code command line tool, to decide what to do. Press Esc twice to stop it.

## Requirements

- macOS 14 or later
- [Claude Code](https://claude.com/claude-code), installed and signed in. Glide looks for `claude` in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and `~/.claude/local`
- Swift 6 to build it

## Download

Get the zip from the repository's Releases page, unzip it and move Glide to Applications. The build is not notarised by Apple, so the first time right-click Glide and choose Open (or use System Settings > Privacy & Security > Open Anyway).

To publish a release, push a version tag. GitHub Actions tests, builds and attaches the zip:

```sh
git tag v2.0 && git push origin v2.0
```

## Build and install

```sh
./build.sh
```

This builds Glide, quits a running copy, replaces `/Applications/Glide.app` and opens it. Keep this folder where it is: the optional learning feature runs `improve.py` from here.

## Permissions

On first launch Glide opens Settings > Permissions, which also shows whether Claude Code is installed and signed in.

| Permission | What it is for |
|---|---|
| Screen Recording | Seeing your screen |
| Accessibility | Clicking and typing |
| Microphone | Hearing you |
| Speech Recognition | Turning what you say into text |

## What Glide is allowed to do

On a new install, running terminal commands and editing files is off (Settings > Brain), and so are learning from your tasks and letting Glide change its own code (Settings > Learning). Web search and helper agents are on. Glide is instructed to ask before it pays for anything.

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
