# Changelog

Notable changes to Glide. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions are `major.minor.patch`, where the patch is the commit count, so each release on the [Releases page](../../releases) also lists every commit.

## [Unreleased]

Next version: 2.0.

### Fixed

- A message box whose name contains "search", such as a #research channel, no longer sends without asking.
- "You must not send it" and similar wording no longer counts as permission to send or delete.
- The Passwords menu bar panel and other password manager helpers are protected too.
- A shortcut that changed nothing no longer blocks typing until the next click, and a small drag that worked, such as a slider's, is not repeated.
- More kinds of keys and passwords are removed from logs and reports.
- A click or drag is refused when the display changed since Glide looked, and a drag can't answer a macOS security question.
- A switched-off display stays off when the last one Glide may use is unplugged.
- A spoken yes approves only the question that was on screen when you began to say it, and VoiceOver reads the whole question.
- Nothing is read aloud or heard on a locked Mac, and "Pause for an hour" ends on time after sleep.
- A task that already sent, paid or deleted something is not run a second time by another model.
- A key typed for one server is not sent to another, and a server that only answers with a web page is no longer reported as working.
- Claude Code can't read or edit Glide's own private folder.
- A busy server is no longer reported as your usage limit, and a slow network is no longer blamed on a proxy.
- With the ChatGPT plan Glide can operate apps again: Codex's code-mode host stays on, so calls to Glide's tools no longer fail with "code-mode host is disabled".
- `--uninstall --purge` removes every key Glide saved in the Keychain, also the Claude API and Bedrock ones, and Glide's permissions in macOS. It says what it could not remove.
- A failed update says why: no connection, no free space, a failed safety check, or a copy that could not be replaced.
- Health check: a Mac without a microphone is no longer reported as a broken one, a proxy the AI can't use is named, and technical details are only in the copied report.
- Only the 10 newest problem reports are kept.
- Shortcuts follow your keyboard layout, also for keys such as comma, minus and plus. When the layout has no single key for one, Glide uses the menu or a click instead of pressing the wrong key.
- When an app doesn't confirm a click or a menu command, Glide checks the screen before it calls it done or tries again. It waits longer for slow pages.
- Buttons that send, pay, post or delete are recognised in more languages, also a plain "Yes" in a box that asks about one.
- Apps are found by the name your Mac shows, such as Rechner for Calculator.
- A slow scroll that ends by itself, a speech model that is too slow and an update of a saved task that couldn't be saved now say so.
- Voice messages say what went wrong and what to do, without technical text. Voice typing with a Bluetooth headset no longer lowers its sound for a short tap of the key.
- Glide reaches the AI through the web proxy set in System Settings, and says when a proxy is of a kind it can't use. When it can't find your AI, **Copy details** in Settings > AI shows where it looked.
- If macOS doesn't hand over a saved key, Glide says that instead of calling the key wrong.
- Hands-free works with the ChatGPT plan: it no longer starts Codex with Claude's command line. A CLI that fails now shows its `error:` line, not its closing hint.

### Changed

- The setup guide starts with a request you can try at once, then connects your AI, then asks for permissions. The microphone is optional. It picks your AI by itself when only one is ready.
- For new installs only: hands-free listens for the name Glide, speech starts in your Mac's own language, and voice typing uses Right Command on keyboards that need Option to type @ or brackets. Everyone else keeps what they had.
- On displays wider than 2048 points the AI gets a larger picture, which uses more of your plan.
- The question before a send names the app: "Send this in Mail?"
- The setup guide says that pictures of your screen go to the AI you picked, and to which company.
- Releases run on Macs with an Apple chip only.
- `build.sh` signs with a Developer ID, and has Apple notarise a packaged build, when `GLIDE_SIGN_IDENTITY` and `GLIDE_NOTARY_PROFILE` are set. Nothing changes without them.
- Releases are built and published to this public repository with a SHA-256 checksum and a signature. Downloading and updating need no GitHub account.
- The app carries the licences of the open source code it uses.
- The README is rewritten, with screenshots and a diagram.
- Complex mode is gone: every task gets its progress updates and can be guided as it works. File access is its own setting, kept on for anyone who used Complex mode.
- One conversation for everything: push-to-talk, hands-free and typed requests all show in the same chat. Opening Chat only shows it, docked at the side.
- The chat has a model picker; changing the model starts fresh with a short summary of the chat.
- Long tasks are no longer cut off: time and step limits count from Glide's last progress update, not from the start, and a task that stops part way keeps its steps for "continue".
- A follow-up like "go ahead" stays with the model that knows the task, and a dropped connection is retried once.
- Faster: the answer shows at once instead of after a short finishing animation, the listening waveform stops redrawing while quiet, helper commands return sooner, keys that cannot type or send skip a focus check, and hands-free waits 0.8 s instead of 1.1 s after ordinary speech (requests that send something still wait longer).
- Hands-free no longer loses speech: a stuck recognition retry can no longer block later requests, audio is kept until the request is handled (ignored, waiting and failed speech too), your words are kept when you talk over Glide, and push-to-talk and hands-free no longer delete each other's recordings.
- Talking over Glide stops it within a fraction of a second and it listens again, using the Mac's echo cancellation on speakers. "Glide hears itself" mode clears after two minutes. Not yet tested on every Mac.

### Added

- "When Glide asks first" is in the menu too, with the same three choices as Settings > Safety.
- Settings > Voice > Write Hindi in: Roman letters or Hindi script.
- Say yes, no or stop in the language you picked in Settings > Voice, for ten more languages.
- A message that names a Settings page has a button that opens it.
- Settings > AI connects a Claude API key, Amazon Bedrock, OpenRouter, Ollama or LM Studio as well as the plans Glide already used. It looks for programs in the setup guide and when you ask it to, and never sends a key over plain http to the internet.
- Past chats: a new chat (⌘N) keeps the old one. Replies and your own messages have copy and edit buttons, "/" lists your saved tasks, and Word files can be attached.
- Add the window in front to Chat, type the last dictation again, and change selected text by voice, each with a shortcut you can set in Settings > Shortcuts. The menu can try the last recording again or copy it.
- "Your turn": Glide asks you to type a password, a code or a captcha yourself and waits. Done says you are ready; it allows nothing else.
- A question about a control draws a ring around it, and the card stays clear of it. The card for a send shows the text it sends.
- Password managers are on the Never touch list from the start.
- Glide never presses the keys that lock the Mac, log you out or force apps to quit, and leaves macOS password and permission boxes to you. An OK button in a box about deleting or paying asks first.
- A stop button on the "Listening" pill turns hands-free off in one click.
- The repository is public, so installing needs no GitHub account: `curl -fsSL https://raw.githubusercontent.com/cw-achovatiya/glide/work/scripts/install.sh | sh` installs, updates when a newer release exists, and leaves a current install alone. It also has `--check`, `--list`, `--rollback`, `--json`, `--uninstall`, a version pin or auto-update-off policy file, an install log, and cleanup of leftovers from an interrupted run.
- Glide updates itself without a GitHub login: signed checksums, one previous copy kept with automatic rollback if the new version does not start, a policy file that can pin a version or turn updates off, a log, and a confirmation before a new major version.
- MIT licence.
- `scripts/install.sh`, a one-line installer, and correct steps for opening a downloaded copy.
- Contributing, security, support and conduct guides, issue and pull request templates, and tests on pull requests.
- `scripts/fetch-latest.sh`, which keeps the newest release zip on your Mac.
- Saved tasks: name a request in Settings > Saved tasks, then run it from the menu bar or by saying "run" and its name. The model does it fresh each time, and it is checked exactly like typing its words, so the name never permits a send, post or delete, and hands-free still permits none.
- Words to know (Settings > Voice): names and Hinglish words passed to Apple's recogniser, Whisper and Parakeet.
- The Mac and its display stay awake while a task runs, except while it waits for your answer or is paused.
- Don't interrupt: while a task runs, using the Mac no longer pauses it and hands-free hears only stop words. Esc and every safety question work as before. Switch it from the menu, by voice or with ⌃⌥D (changeable in Settings); it turns off when the task ends.
- Apps Glide must never touch (Settings > Safety): no step, no reading and no picture of them. Their windows are left out of screen capture, the marked area and the pointer ring; Glide refuses when it cannot check.
- Opening a web address you did not say now asks first and shows the full address. Typing into a password field is refused. Dangerous shell text (`rm -rf`, `sudo`, `curl | sh` and the like, also when disguised) is refused everywhere. Typing into a terminal, editor or AI app asks once per request for each app. Every confirmation card shows hidden and direction-changing characters as visible markers.
- More commands that need no model: scroll by amount with "again" and "more", key presses and phrases such as "copy" and "next tab", Notification Center, and "click" plus a label when exactly one control matches. They pass the same safety checks as the model's steps.
- Slow reading scroll by voice ("scroll slowly", "faster", "slower", "stop"). It also ends on any click or key, at the end of the page, when the front window changes and after 10 minutes. Windows by place ("go to the window on the left", "the app above Claude") only bring a window to the front.
- When Glide asks first (Settings > Safety): Careful, Balanced (the default) or Relaxed, which was called Ultra free mode. Relaxed sends and posts without asking, and still asks before paying and before a delete you didn't ask for. Unrestricted is under Advanced. What you chose before stays.
- ChatGPT plan through the Codex CLI (beta, off by default). Any Codex version starts once it reports its shell and other tools as switched off, and every step goes through Glide's safety checks.
- Each request writes timings, turns and token counts, with no words from you, to `~/.glide/metrics.jsonl`, and `scripts/benchmark/` with `docs/BENCHMARK.md` measures speed and tokens. Nothing is sent anywhere.
- A paste-into-Claude-Code setup prompt in the README.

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
