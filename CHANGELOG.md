# Changelog

Notable changes to Glide. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions are `major.minor.patch`, where the patch is the commit count, so each release on the [Releases page](../../releases) also lists every commit.

## [Unreleased]

Next version: 2.0.

### Changed

- Releases are built and published automatically on every push to `work`, with a SHA-256 checksum.
- The app carries the licences of the open source code it uses.
- The README is rewritten, with screenshots and a diagram.

### Added

- MIT licence.
- `scripts/install.sh`, a one-line installer, and correct steps for opening a downloaded copy.
- Contributing, security, support and conduct guides, issue and pull request templates, and tests on pull requests.
- `scripts/fetch-latest.sh`, which keeps the newest release zip on your Mac.

## [1.56] - 2026-12-18

### Added

- Glide, a voice and computer-use assistant for macOS.
- Support for Antigravity and custom Anthropic-compatible endpoints as providers.
- Work across any number of displays.
- Hands-free listening, push-to-talk and voice typing on a hold-to-dictate key, with downloadable speech models (Whisper Small, Whisper Large Turbo, Parakeet v3) and a Voice engine picker in Settings.
- Spoken answers to voice requests, with the Mac voice or a downloadable Kokoro voice, short spoken replies with Skip and Stop, and interrupting Glide while it talks.
- Complex mode for long jobs: a stronger model, file access, progress updates and a chat docked beside the work.
- Menu bar panel built from tiles, a session chat window with voice mode, and redesigned Settings with a colour theme picker.
- On/off switches for the assistant and voice typing, Control+Option+G to toggle Glide, and a choice of key for each menu action.
- Everyday commands without a model call, including opening any installed app, new tab and reload, plus replay of navigation requests that have gone the same way twice.
- Simple requests routed to a cheaper model, on by default.
- Token use shown in millions with estimated dollars, and the model recorded per call.
- Labelled Pause and Stop on the bar, pause with one Esc, resume by button or voice, and a draggable bar that remembers its place, at the top or bottom of the screen.
- Keyboard and spoken Yes and No for confirmation cards.
- Health check, plain-language errors for Claude Code problems, missing permissions shown in the menu, and a log of what the microphone and speech-to-text did.
- Report a problem in the menu, and a report saved when Glide freezes or crashes.
- Universal build that runs on Apple silicon and Intel Macs.

### Changed

- Click by element instead of by pixels, send only what changed on screen, and start acting while the user is still speaking.
- Use the sign-in from Claude Code's settings file, so an API key set there works in Glide.
- Pause while the user is using the Mac instead of stopping the task, and wait for a still mouse before borrowing the cursor.
- Start each new stretch of work in a fresh session with a short recap.
- Sort speech during a task into correction, next request or status question, and wait for half sentences.
- Stop a task that has run too long and ask how to go on.
- Treat a wait as a ceiling and continue as soon as the screen is ready, and cut duplicate waits after actions.
- Send screenshots at 1024 px instead of 1280, and skip a frame only when it is byte for byte identical.
- Answer greetings and conversational questions instead of ignoring them.
- Restyle the menu, Settings and Chat with glass panels that follow the theme.

### Fixed

- Microphone left silent by Apple echo cancellation, and a microphone that delivers no sound is restarted.
- Hands-free recovering through device changes and sleep, and layout-aware shortcuts.
- Settings and Chat windows opening blank.
- Chat input cutting off wrapped text, and the answer card's scrollbar and markdown.
- Crash starting hands-free with Antigravity.
- Task tracking for mid-task messages, stale confirmations, requests during a stop, and clipboard loss when typing.
- Dictation, push-to-talk and hands-free overlapping, and a lost key release leaving Glide listening.
- Retrying a speech recogniser that cannot run.

[Unreleased]: https://github.com/cw-achovatiya/glide/compare/v1.56...HEAD
[1.56]: https://github.com/cw-achovatiya/glide/releases/tag/v1.56
