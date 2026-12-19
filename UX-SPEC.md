# Glide: first-run guide, in-app help, and fixes for confusing spots

Status: proposal, research and design only. Nothing in the repo was changed.
Builds on FINDINGS.md "UX decisions (19 Dec)": one conversation is one session, opening Chat only opens Chat, Complex mode is removed, a new user gets a short guide, and the wording is the same everywhere.

## 1. What the research says (and what Glide takes from it)

| Source | Practice | What Glide does with it |
|---|---|---|
| Apple HIG, Privacy and Onboarding (quoted via Eclectic Light, Nov 2026) | When an app cannot work without a permission, ask for it during onboarding and say why first. Ask for everything else at the moment a feature needs it. Keep onboarding short, skippable, and taught by doing. | Ask for the 3 permissions Glide must have in the guide, one at a time, each with one line of why. Ask for the rest later, only if the feature that needs it is used. |
| Wispr Flow setup guide | Permissions, then "press your shortcut", then a practice dictation in a test field ("hold the shortcut, speak, release"). | Same order: permissions, then the key, then a real first task, then a practice field for voice typing. |
| Raycast dictation | One walkthrough screen: grant, choose the hotkey, try it in a practice field. | The voice typing step has its own practice field inside the guide window. |
| Superwhisper | Asks for Microphone and Accessibility at first launch, and if one is skipped, says where to turn it on later. | Every step has "Set up later". Anything skipped shows in the menu as "Finish setup". |
| OpenClaw permission docs, MacRumors (Sequoia) | Accessibility and Screen Recording are tracked separately, so check each one. Screen Recording can need a relaunch before it works, and macOS asks again about it every month. | Check each permission live. If Screen Recording is on in System Settings but Glide still can't see the screen, offer a "Reopen Glide" button. Warn the user once that macOS will ask again later. |
| Wispr Flow "re-verify after updating" | Updates can leave a permission switched on but not working. | Keep Glide's existing Reset button (Settings.swift:944), but show it only when it helps (see C8). |

The same rules apply to empty states, errors and settings:
- **Empty states teach.** Show two or three example tasks the user can click, not just a sentence.
- **Errors say what happened and give a button that fixes it.** Never tell the user to type commands themselves.
- **Settings use one word for each thing.** Nothing in Settings refers to a mode that no longer exists.

## 2. First-run guide

### Shape
- **Window.** A new `GuideWindow`, built the same way as `SettingsWindow` (Settings.swift:967): an `NSWindow` holding an `NSHostingView`, with `makeTranslucent`, centered, 560 x 460 and not resizable.
- **Content.** One SwiftUI `GuideView` whose step lives in `@State`. It reuses `Keycap`, `ThemedSwitch`, `theme.ink`/`onInk`, the circle icon from the chat empty state (Chat.swift:149), `ClaudeStatusRow`, `Permission.all`, and the 1-second `TimelineView` polling (Settings.swift:928).
- **Layout of every step.** A progress row at the top (5 dots, "Step 2 of 5"). Below it: an icon, a title, one or two lines of body text, and the step's own control. The footer has "Set up later" (plain button, left) and a primary button (solid fill, right). The footer keeps its height and its buttons on every step. A step that is not done shows its primary button disabled with the reason; it never hides the button.
- **When it opens.** On launch, if `Prefs.guideDone == false`. This replaces `if !Permission.allGranted { showSettings(.permissions) }` at App.swift:558. Users who already have every required permission and are signed in skip straight to step 3 the first time, and the guide is marked done if they close it.
- **Reopening Glide.** If the guide is not done, reopening Glide from the Dock or Finder shows the guide (App.swift:583) instead of Settings > General.
- **Saved progress.** `Prefs.guideStep` saves the current step, so quitting mid-guide resumes where the user left off.

### Step 1: Welcome
- Title: **Glide does things on your Mac for you**
- Body: Hold a key, say what you want, and Glide clicks and types for you. Setup takes about two minutes.
- Primary: **Get started**. Secondary: **Set up later**.

### Step 2: Allow access (one card per permission, in order)
Only the three permissions Glide must have are asked for here: Accessibility, Screen Recording and Microphone. Speech Recognition and Dictation are asked for later, only if the built-in speech model is used (see C6).

The step has one row per permission. Each row uses the icon from `Permission`, shows a title and why, and ends in a button: **Allow** (calls `p.request`), or "Allowed" with a checkmark. The rows tick by themselves through the 1 s poll. The primary button **Continue** stays disabled until all three are allowed, with the caption "Allow all three to continue".

- Title: **Let Glide see and use your screen**
- Body: macOS asks you to allow each one. Glide only acts when you ask it to, and stops when you press Esc.
- Accessibility: "So Glide can click and type for you." After Allow: "In System Settings, switch on Glide, then come back here."
- Screen Recording: "So Glide can see what's on your screen." After it is allowed: "macOS will ask about this again every month. Choose Allow."
  - If System Settings shows it on but Glide does not see it after 10 s: **Reopen Glide** (relaunches the app and resumes at this step). It is unverified whether `CGPreflightScreenCaptureAccess` needs the relaunch on the current macOS; test this.
- Microphone: "So you can talk to Glide."

### Step 3: Connect Claude
This step reuses `ClaudeStatusRow`, which already re-checks every 4 s. The row text changes, and the bare advice text becomes buttons.

| State | Title / body | Button |
|---|---|---|
| checking | Checking your Claude account… | Disabled "Continue" with a spinner |
| ready | **Claude is connected.** Glide thinks with your Claude account. | **Continue** |
| missing | **Install Claude Code.** Glide uses it to think. It's free to install; you sign in with your Claude account. | **Open download page** (opens claude.com/claude-code) |
| signedOut | **Sign in to Claude.** A Terminal window opens. Follow the steps there, then come back. | **Sign in** (opens Terminal running `claude`, see C14) |
| outdated | **Update Claude Code.** | **Update now** (opens Terminal running `claude update`) |
| unknown | **Glide couldn't check Claude.** | **Try again**, plus a link "Use another AI" that opens Settings > AI |

If the provider is Antigravity or a custom endpoint, the step shows "Glide will use <name>" and enables **Continue**.

### Step 4: Your first task (teaching by doing)
- Title: **Hold ⌥Space and say "Open Calculator"**. The key is drawn as a `Keycap` with `Prefs.shortcutLabel`.
- Body: Let go when you're done. Prefer typing? Tap ⌥Space instead.
- Live state under the body, using the pill's existing hooks:
  - "Listening…"
  - then the heard text
  - then "Done. That's all there is to it."
- How it detects success: a new `ChatLog` turn whose outcome is `.replied`. "Open Calculator" goes through `Instant.match` (Instant.swift:94), so it works quickly and without calling the AI, which makes it reliable on first use.
- A second, optional card follows: **Now try something bigger.** Example: "Open Notes and write: buy milk". This one uses Claude, so it proves step 3 worked.
- If the key is taken by another app (`register` fails, App.swift:293): "⌥Space is used by another app. Pick a different key." Button: **Change key** (calls `changeShortcut`).
- Buttons: **Skip** and **Continue**. Continue becomes active after the first success.

### Step 5: Voice typing (optional)
- Title: **Type with your voice anywhere**
- Body: Hold right ⌥, speak, let go. Your words appear where the cursor is. The key comes from `Prefs.dictationKey.short`.
- Control: a practice `TextEditor` with the placeholder "Click here, then hold right ⌥ and talk."
- Buttons: **Skip** and **Continue**.

### Step 6: Where things are (finish)
Three rows, each an icon and one line:
- **Menu bar.** "Click the Glide icon at the top of your screen to turn things on or off." Show a small arrow image. Add the notch caveat (App.swift:581): "If you can't see it, open Glide again from Applications."
- **Chat.** "Everything Glide does shows up in Chat, whether you talked, typed or used hands-free." Button: **Open Chat**.
- **Esc.** "Press Esc to pause Glide. Press it again to stop."

Primary button: **Done**. It sets `guideDone = true` and closes the window.

### Skipping
"Set up later" closes the guide. Then:
- The orange card in the menu (MenuPanel.swift:173) becomes "Finish setup, 2 steps left", with a **Continue setup** button that reopens the guide at the first unfinished step.
- The guide never reopens by itself again.

## 3. Help after setup

The menu footer currently has Settings, Report a problem and Quit (MenuPanel.swift:159). Replace "Report a problem" with a **Help** menu: a SwiftUI `Menu` with the same footer look. Items:
1. **Show the guide again**
2. **Things to try**: opens Chat with the example list
3. **Keyboard shortcuts**: opens Settings > General, scrolled to Shortcuts
4. **Check that everything works**: opens Settings > Permissions and runs the health check
5. **Report a problem**: same action as now

Chat empty state (Chat.swift:147). Title: **What should Glide do?** Body: "Hold ⌥Space and talk, or type below. Everything Glide does shows up here." Below it, three example chips that send when clicked:
- "Open Calculator"
- "Find a flight to Goa next Friday in Chrome"
- "Summarise the page I'm on"

Use the same chip style as the composer, 30 pt high, truncated to one line.

Every error a user can fix gets a button next to the message. Existing `.failed` turns already have Try again (Chat.swift:367). Map each `FriendlyError` case to an action:

| Error | Button |
|---|---|
| Not signed in | **Sign in** |
| Usage limit | **Change model**. The text says when the limit resets. |
| Plan lacks the model | **Change model** |
| No internet | **Try again** |

Contextual tips appear once, as `ui.flash`, and are remembered in `Prefs.tipsShown`:
- After the first spoken task: "Tip: press Esc to pause Glide while it works."
- After the third task: "All your tasks are in Chat. Open it from the menu bar."

## 4. Points of confusion found in code, and the fix for each

C1. **MenuPanel.swift:109-128.** The "Complex mode" card has a switch plus an "Open window" button. Users can't tell which mode they are in.
Fix: remove the card. Keep the "Chat" action tile, which opens Chat only.

C2. **Chat.swift:119-128.** The Quick/Complex segmented picker is in the chat header.
Fix: replace it with a model picker that shows "Model: Sonnet", plus New chat. This is already decided.

C3. **Chat.swift:155-158.** The empty-state copy changes depending on the mode.
Fix: one empty state with example chips (see section 3).

C4. **Chat.swift:383-392.** Closing Chat in Complex mode shows the alert "Close the Complex mode window?".
Fix: delete the alert. Closing Chat never stops work. If a task is running, flash once: "Glide is still working. Open Chat from the menu bar to watch."

C5. **App.swift:1399 and App.swift:1402-1408.** Opening Chat docks it as a floating panel when Complex mode is on, and switching Complex on opens Chat by itself. This is the bug the user reported.
Fix: `showChat()` only shows the window. Docking becomes a header button, "Keep on the side", that the user chooses.

C6. **App.swift:636-638 and ComplexMode.swift:70-78.** A modal alert, "This looks like a bigger task", interrupts a request after the user has already asked.
Fix: remove it. Long tasks just work (phase 1).

C7. **Settings.swift:207-235 and :261-262, MenuPanel.swift:88/175.** All 5 permissions count as missing, so a new user sees "Glide needs 5 more things". Speech Recognition and Dictation are only used by the built-in speech model (SpeechModels.swift:8, `.apple`).
Fix: add `required: Bool` to `Permission`. Base `allGranted` on the 3 required ones. Show the other two in the list only when `store.selected == .apple`, with "Needed for the built-in voice model".

C8. **Settings.swift:230.** The Dictation "why" reads "Your Mac's speech-to-text stays off until this is on. In System Settings > Keyboard".
Fix: "Turns on your Mac's speech-to-text. Opens Keyboard settings: switch on Dictation."

C9. **Settings.swift:944-957.** **Reset** appears beside **Allow** before the user has tried anything, with a caption about Reset.
Fix: show Reset and its caption only when Allow was clicked more than 10 s ago and the permission is still not granted.

C10. **Settings.swift:923 and HealthCheck.swift:543.** The Permissions tab opens with a health check that runs by itself above the permission rows. On first run it lists many problems before the user has granted anything.
Fix: put the permission rows first and the health check below them. Don't auto-run the check until `guideDone`.

C11. **App.swift:558.** At launch, a new user lands in a 7-tab Settings window.
Fix: open the guide instead (section 2).

C12. **App.swift:583.** Reopening Glide always opens Settings > General.
Fix: if the guide is not done, open the guide; otherwise keep the current behaviour.

C13. **ClaudeStatus.swift:51-52, HealthCheck.swift:233-254, FriendlyError.swift:18.** The fix text is "Open the Terminal app, type claude, and sign in" or "...sign in with /login", which a non-technical user can't follow.
Fix: add a **Sign in** or **Update now** button that opens Terminal with the command already running. For example, write a `.command` file to `~/.glide` and `NSWorkspace.open` it; this needs no Apple Events permission. Keep the text as a fallback. The "claude.com/claude-code" text becomes a clickable `Link`.

C14. **ClaudeStatusRow.** Advice for the missing state is plain text you can select but not click.
Fix: same as C13, a **Open download page** button.

C15. **Settings.swift:266, :846, FriendlyError.swift:22/25.** The tab is called "Brain", and copy refers to "the AI picked in Brain".
Fix: rename the tab to **AI** and update every place that names it.

C16. **Settings.swift:796-803.** The "Model for Complex mode" picker still exists.
Fix: remove it.

C17. **Settings.swift:780-787.** The "Claude model" picker in Settings duplicates the chat picker.
Fix: relabel it "Model for new chats", with the line "You can also change it in Chat. That starts a new chat."

C18. **Chat.swift:141, App.swift:1418/1438, Settings.swift:711-716, Shortcuts.swift:19, MenuPanel.swift:149.** The same action has four names: "New conversation", "Start fresh", "Start a new chat" and "New chat".
Fix: call it **New chat** everywhere. The alert becomes "Stop and start a new chat?"

C19. **Chat.swift:252 and ScreenUI.swift:804.** The input placeholder differs: Chat says "Ask Glide to do something", the bar says "What should I do?".
Fix: use "What should Glide do?" in both. Keep "Add or change something" while a task runs.

C20. **MenuPanel.swift:148.** The "Type" tile sits next to the "Voice typing" tile, so users can confuse them.
Fix: label it "Type a task".

C21. **MenuPanel.swift:130-144.** The "Voice model" row is a technical choice on the main panel.
Fix: move it to Settings > Voice only. That frees room for the "Finish setup" card. This needs the owner's approval, because it removes a control from the menu.

C22. **Shortcuts.swift:43.** Open Chat has no default shortcut, so Chat can only be found through the menu bar, which can be hidden behind the notch.
Fix: set a default of ⌃⌥C. Check it against common apps first.

C23. **Shortcuts.swift:19 and App.swift:1034.** The "Complex mode on or off" shortcut action still exists.
Fix: remove it. Its hot-key slot is positional ("New cases go last"), so keep the case and hide it from the list rather than deleting it.

C24. **Chat.swift:42.** After a restart, a task that was running shows a bare "Interrupted".
Fix: make it `.failed("Glide closed before this finished.")`, which brings the existing **Try again** button.

C25. **MenuPanel.swift:201.** When Glide is off, the note reads "Off. ⌃⌥G turns it on". That is fine, but the tiles are disabled at 40% opacity with no reason given.
Fix: set the tile help text to "Turn Glide on first".

C26. **App.swift:220.** "Turn the assistant on first" appears when hands-free is switched on while the assistant is off.
Fix: switch the assistant on automatically and flash "Assistant and hands-free are on". The user's intent is clear.

## 5. Copy rules (one word for each thing)
- **Glide**: the app. **Assistant**: does tasks. **Voice typing**: types what you say. **Hands-free**: the assistant without holding a key.
- **Chat**: the window. **New chat**: start over. **Task**: one thing you asked for.
- **AI**: the Settings tab and the provider. **Model**: Haiku, Sonnet, Opus. "Brain" and "Complex mode" are never used.
- Buttons are verbs: Allow, Sign in, Update now, Try again, Change key, Continue, Done, Set up later.
- Errors follow the pattern: what happened, what to do, and one button.

## 6. Build notes
- **No new dependencies.** New files: `Guide.swift` (window and view). New settings: `guideDone`, `guideStep`, `tipsShown`, `permissionAskedAt`.
- **Threads.** The guide polls permission state on the main thread through `TimelineView`, the same as Settings already does. `AXIsProcessTrusted`, `CGPreflight` and `AVCaptureDevice` are cheap. `ClaudeStatus.check` already runs off the main thread with a 10 s timeout.
- **Detecting the first task.** Observe `ChatLog.shared` (`@Published turns`); don't add hooks into `run`.
- **Order** (follows the FINDINGS build order): C1-C6 and C16/C23 with phase 2, then the copy fixes (C8, C15, C18, C19, C20, C24), then permissions (C7, C9, C10), then the guide and Help menu.
