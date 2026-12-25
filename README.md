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

- macOS 14 or later on a Mac with an Apple chip (M1 or later)
- An AI you already use: a Claude plan through [Claude Code](https://claude.com/claude-code), a ChatGPT plan through Codex, Antigravity, an API key, or a server of your own
- An administrator's password for this Mac, to switch on the first two permissions below

**Then** follow the setup guide that opens. It starts with something you can try right away, helps you connect your AI, and asks for these permissions:

| Permission | Used for | Needed |
|---|---|---|
| Accessibility | Clicking and typing | Yes |
| Screen Recording (**Screen & System Audio Recording** on macOS 15 and later) | Seeing your screen | Yes |
| Microphone | Hearing you | Only to talk to Glide |
| Speech Recognition | Turning speech into text | Only to talk to Glide with Apple's speech recognition |

A Mac managed by a school or company may not let you open Glide or switch these on. Ask the person who manages it.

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
| `--uninstall` | Removes the app; add `--purge` to also remove your data, settings, saved keys and permissions |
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
| Save a task in **Settings > Saved tasks** | Runs it again by name, or from the "/" list in Chat |
| Press **⌘N** in Chat | Starts a new chat and keeps the old one in Past chats |
| Add a picture, PDF, Word or text file, or the window you were using, in Chat | Reads it with your message |

To turn hands-free off, press the stop button on the Listening pill, or say "that's all Glide".

<p align="center">
  <img src="docs/images/pill-listening.png" width="184" alt="The Listening pill with its stop button">
</p>

<table align="center">
<tr>
<td width="50%" align="center" valign="top"><img src="docs/images/menu.png" width="320" alt="Glide's menu: Assistant, Voice typing, Hands-free, Chat and settings"><br><sub>Everything is in the menu bar</sub></td>
<td width="50%" align="center" valign="top"><img src="docs/images/chat.png" width="320" alt="Chat showing a finished weather search and an email reply in progress"><br><sub>Follow along, and add to a task while it runs</sub></td>
</tr>
</table>

**Try:** "Search the web for the weather in Springfield" or "Reply to the last email saying I'll join at four".

## Safety

<p align="center">
  <img src="docs/images/confirm.png" width="420" alt="Glide asking before it sends, with Not now and Do it buttons">
</p>

You choose when Glide asks first, in **Settings > Safety**:

| Choice | What it does |
|---|---|
| **Careful** | Asks before every send or post, even when you told it to. Also asks before paying |
| **Balanced** (from the start) | Does what you told it to. Asks before paying, and before a send, post or delete you didn't ask for |
| **Relaxed** | Sends and posts without asking, also for speech it overhears hands-free. Still asks before paying, and before a delete you didn't ask for |

- **How it knows.** Glide recognises a pay, send, post or delete button by its label or the text around it. For a button without a label it relies on the AI to ask.
- **Hands-free is stricter.** With Careful or Balanced, overheard speech never permits a send, post, payment or delete by itself: Glide asks.
- **Refused with all three:** typing into password fields, and the dangerous commands Glide recognises. The keys that lock the Mac, log you out or force apps to quit, and macOS password and permission boxes, are left to you.
- **Unrestricted**, under **Advanced**, lifts most of this, also for passwords and dangerous commands. It is off, and asks you to confirm before it turns on.
- **Terminal commands** you allow in **Settings > AI** are checked by Claude Code, not by this choice.
- **Apps it must never touch.** Glide will not click, read or photograph the apps you list. Password managers are on the list from the start.
- **Off until you turn them on:** terminal commands, file editing and self-improvement. Web search and helper agents start on.

These are in **Settings > Safety** and **Settings > AI**.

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

Pick the AI in **Settings > AI**: your Claude plan through Claude Code, a Claude API key, Amazon Bedrock, Antigravity, your ChatGPT plan through Codex (beta), or a server that speaks Claude's protocol, such as OpenRouter, Ollama or LM Studio. Glide looks for these programs when the setup guide reaches its AI step, and after that only when you ask it to.

<p align="center">
  <img src="docs/images/settings-ai.png" width="520" alt="Settings, AI page: the list of connections and the Check this Mac button">
</p>

## What leaves your Mac

| Data | Where it goes |
|---|---|
| Your request, screen pictures, and the text and controls of the app in front | The AI you picked, while a task runs |
| Pictures you attach or areas you mark | The same AI |
| Hands-free phrases, including ones not meant for Glide | The same AI, as text |
| Push-to-talk audio | Stays on your Mac if macOS can recognise your language there; otherwise Apple |
| Web searches and page fetches | The web, when **Search the web** is on |
| Update checks and downloads | GitHub; speech models come from their publishers |
| The one-line install | GitHub for the version and checksum; the app itself comes from the project's copy on Cloudflare first, then GitHub |

Password field contents are never listed. History is kept on your Mac in `~/.glide`. Recordings are in `~/Library/Application Support/Glide/audio-backup`: understood audio is deleted right away (or as set in Settings), and audio that was not understood is kept for 24 hours.

## Troubleshooting

| Problem | What to do |
|---|---|
| Hands-free hears nothing | Check **System Settings > Sound > Input** |
| Glide can't reach the AI | Check your internet, then open your AI in **Settings > AI** and check it again |
| macOS could not verify Glide | **System Settings > Privacy & Security > Open Anyway** |
| The install stops while downloading | Check your connection and run the line again |

Glide updates itself and only installs releases signed by this project. Still stuck? See [Support](SUPPORT.md), or use **Report a problem** in the menu.

## Uninstall

Turn off **Open Glide when I log in**, then run:

```sh
curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh -s -- --uninstall --purge
```

This asks once, then also removes your history, settings, the keys Glide saved in your Keychain and its permissions. Leave out `--purge` to keep them.

## Build from source

Needs Swift 6.

```sh
./build.sh
```

This builds Glide, replaces `/Applications/Glide.app` and opens it. With a Developer ID certificate, set `GLIDE_SIGN_IDENTITY` to its name to sign with it, and `GLIDE_NOTARY_PROFILE` to a saved `notarytool` profile to have a packaged build (`GLIDE_PACKAGE=dist`) notarised by Apple. Without them the app is signed locally. See [Contributing](CONTRIBUTING.md) and [Releasing](docs/RELEASING.md).

## More

[Changelog](CHANGELOG.md) · [Security](SECURITY.md) · [Support](SUPPORT.md) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [MIT licence](LICENSE)
