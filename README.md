<div align="center">

<img src="docs/images/icon.png" width="112" height="112" alt="Glide app icon">

# Glide

**Ask your Mac to do something, and watch it happen.**

A menu bar assistant for macOS that hears your request, looks at your screen, then clicks and types for you.

[![Latest release](https://img.shields.io/github/v/release/cw-achovatiya/glide)](https://github.com/cw-achovatiya/glide/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-required-555555)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

[Install](#install) · [Use](#use) · [Safety](#safety) · [Privacy](#what-leaves-your-mac) · [Help](#troubleshooting)

<img src="docs/images/pill-working.png" width="500" alt="Glide's status bar while it works, with Pause and Stop buttons">

</div>

## Install

Open **Terminal**, paste this line and press Return:

```sh
curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh
```

No GitHub account is needed. The installer checks the download, installs Glide, opens it and tells you what is left to do. Run the same line again to update.

**You need**

- macOS 14 or later on Apple Silicon
- [Claude Code](https://claude.com/claude-code), installed and signed in

**Then** allow the four permissions Glide asks for in **Settings > Permissions**:

| Permission | Used for |
|---|---|
| Screen Recording | Seeing your screen |
| Accessibility | Clicking and typing |
| Microphone | Hearing you |
| Speech Recognition | Turning speech into text |

<details>
<summary><b>Installer options</b></summary>

Add options after `sh -s --`, for example `... | sh -s -- --check`.

| Option | What it does |
|---|---|
| `--check` | Shows the installed and latest versions; changes nothing |
| `--list` | Lists the latest 10 releases |
| `--version X.Y.Z` | Installs that release (a downgrade also needs `--force`) |
| `--force` | Reinstalls, and ignores a policy file |
| `--rollback` | Returns to the version from before the last update |
| `--uninstall` | Removes the app; add `--purge` to remove your data too |
| `--cleanup` | Removes a second copy of Glide |
| `--dir FOLDER` | Installs into FOLDER |
| `--json`, `--quiet`, `--no-launch`, `--help` | For scripts and help |

Exit codes: 0 done, 1 failed, 2 wrong usage, 3 network, 4 checksum or signature, 5 unsupported Mac, 6 disk or access, 7 another install running, 8 the app there is not Glide, 10 update available, 11 not installed. Log: `~/Library/Logs/Glide/install.log`.

</details>

<details>
<summary><b>Install without Terminal</b></summary>

1. Download the zip from the [latest release](https://github.com/cw-achovatiya/glide/releases/latest), unzip it and move **Glide** to **Applications**.
2. Open Glide. When macOS says it could not verify it, click **Done**, not Move to Bin.
3. Open **System Settings > Privacy & Security** and click **Open Anyway**.

</details>

> [!NOTE]
> Glide is not notarised by Apple, so the one-line install skips Apple's malware check. Install it only if you trust this project. You can [read the script](scripts/install.sh) first.

## Use

| You do | Glide does |
|---|---|
| Hold **⌥Space** and speak, or tap it and type | Carries out your request on screen |
| Hold **right ⌥** and speak | Types exactly what you say |
| Turn on **Hands-free** | Acts when you speak to it. Talk over it to stop its voice |
| Press **Esc** | Pauses. Press again to stop |
| Say "scroll slowly" | Scrolls at reading pace |
| Say "the app above Claude" | Brings that window to the front |
| Turn on **Don't interrupt** (⌃⌥D) | Keeps working while you use the Mac |
| Save a task in **Settings > General** | Runs it again by name |

To turn hands-free off, press the stop button on the Listening pill, or say "that's all Glide".

<p align="center">
  <img src="docs/images/pill-listening.png" width="140" alt="The Listening pill with its stop button">
</p>

<table>
<tr>
<td width="50%" align="center" valign="top"><img src="docs/images/menu.png" width="320" alt="Glide's menu: Assistant, Voice typing, Hands-free, Chat and settings"><br><sub>Everything is in the menu bar</sub></td>
<td width="50%" align="center" valign="top"><img src="docs/images/chat.png" width="320" alt="Chat showing a finished weather search and an email reply in progress"><br><sub>Follow along, and add to a task while it runs</sub></td>
</tr>
</table>

**Try:** "Open Chrome and search for the weather in Springfield" or "Reply to the last email saying I'll join at four".

## Safety

<p align="center">
  <img src="docs/images/confirm.png" width="420" alt="Glide asking before it sends, with Not now and Do it buttons">
</p>

- **It asks first.** Glide always asks before paying or ordering. It sends, posts or deletes without asking only when your typed or push-to-talk request says so. Speech heard hands-free never permits these.
- **You can tighten it.** **Ask me before every send or post** asks every time.
- **Ultra free mode** is off by default. It asks only before paying, ordering and deleting for good, so overheard speech can then send and post.
- **Some things are always refused:** typing into password fields, and the dangerous shell commands Glide recognises.
- **Apps it must never touch.** Glide will not click, read or photograph the apps you list.
- **Off until you turn them on:** terminal commands, file editing and self-improvement. Web search and helper agents start on.

These are in **Settings > General > Safety** and **Settings > AI**.

## How it works

```mermaid
flowchart TD
    A(["You ask by voice or text"]) --> S{"Simple command?<br/>open, scroll, press a key"}
    S -->|yes| F["Glide does it at once<br/>no AI, no screenshot"]
    S -->|no| B["Glide sends your request<br/>and the current screen to the AI"]
    B --> C["The AI picks the next step"]
    C --> R{"Needs your yes?<br/>send, post, pay, delete"}
    R -->|no| D["Glide clicks and types"]
    R -->|yes| Q["Glide asks you"]
    Q -->|you agree| D
    Q -->|you say no| C
    D --> G["The AI checks what changed"]
    G -->|more to do| C
    G -->|finished| E(["Glide replies"])
    F --> E
```

With hands-free on, the AI first decides whether your words were meant for Glide. A few harmless commands, such as scrolling, skip that check. Tasks Glide has done the same way before can also run without the AI.

Glide uses Claude through Claude Code by default. **Settings > AI** can switch to Antigravity, your ChatGPT plan through Codex (beta) or a custom Anthropic-compatible server.

## What leaves your Mac

| Data | Where it goes |
|---|---|
| Your request, screen pictures, and the text and controls of the app in front | The AI you picked, while a task runs |
| Pictures you attach or areas you mark | The same AI |
| Hands-free phrases, including ones not meant for Glide | The same AI, as text |
| Push-to-talk audio | Stays on your Mac if macOS can recognise your language there; otherwise Apple |
| Web searches and page fetches | The web, when **Search the web** is on |
| Update checks and downloads | GitHub; speech models come from their publishers |

Password field contents are never listed. History is kept on your Mac in `~/.glide`. Recordings are in `~/Library/Application Support/Glide/audio-backup`: understood audio is deleted right away (or as set in Settings), and audio that was not understood is kept for 24 hours.

## Troubleshooting

| Problem | What to do |
|---|---|
| Hands-free hears nothing | Update to 2.0.65 or later, then check **System Settings > Sound > Input** |
| "Couldn't reach the AI" | Check your internet, then run `claude auth status` |
| macOS could not verify Glide | **System Settings > Privacy & Security > Open Anyway** |
| The install stops while downloading | Check your connection and run the line again |

Glide updates itself and only installs releases signed by this project. Still stuck? See [Support](SUPPORT.md), or use **Report a problem** in the menu.

## Uninstall

Turn off **Open Glide when I log in**, then run:

```sh
curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh -s -- --uninstall --purge
```

## Build from source

Needs Swift 6.

```sh
./build.sh
```

This builds Glide, replaces `/Applications/Glide.app` and opens it. See [Contributing](CONTRIBUTING.md) and [Releasing](docs/RELEASING.md).

## More

[Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [Support](SUPPORT.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [MIT licence](LICENSE)
