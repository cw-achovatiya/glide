# Saved tasks with steps

Status: proposed, waiting for approval. Nothing below is built, except the 50,000 character limit (uncommitted).

## Why

A saved task today is only words sent to the AI. Fixed work, such as opening a project folder or starting a
server, costs tokens and can go differently each time. Daily work should run the fixed parts directly on the Mac
and use the AI only where judgement is needed.

## What other products do

| Product | Behaviour we take from it |
|---|---|
| Apple Shortcuts | A shortcut is an ordered list of actions. Running scripts is off until the user allows it. |
| Raycast Script Commands | Plain scripts run without AI, show the last line of output, show an error on a non-zero exit, and can ask for confirmation. |
| Zapier, n8n | Fixed steps for predictable work, an AI step for judgement, approval before anything that cannot be undone, few retries and then a loud failure. |
| Claude Cowork scheduled tasks | A saved prompt, run on demand or on a schedule. Its documentation warns against unattended sending and purchases. |

The Zapier and n8n points come mostly from vendor blogs and forum posts, not reference documentation.

## Goals

- One task mixes steps that run directly with steps the AI does.
- A task with no AI step uses no tokens and works offline.
- The user can describe a task in words and have the AI draft the steps.
- Existing saved tasks keep working.

## Not goals

- Branching, loops or passing variables between steps.
- Scheduling in the first release.
- Sharing or importing tasks. Importing would let someone else's commands run on this Mac.

## Approaches

| | Approach | For | Against |
|---|---|---|---|
| A | A commands box, then a prompt box | Small change | Fixed order, one AI step, poor error messages |
| **B** | **Ordered list of typed steps (recommended)** | Matches the products above, clear failures, can grow | Bigger editor |
| C | The AI writes one script, Glide replays it | No tokens after the first run | Breaks silently, hard to review |

An earlier chat suggestion was A. The research changed the recommendation to B.

## Design

### Step types

| Step | Runs | Tokens |
|---|---|---|
| Open | An app, folder, file or web address, through `NativeExecutor` so today's refusals and cards apply. `open` gets a timeout, which it lacks today | None |
| Command | A shell command in a chosen folder. "Wait for it" (default, 5 minute timeout) or "Keep running in Terminal" (servers) | None |
| Ask Glide | A prompt, up to 50,000 characters, handled as a typed request is today | Yes |

Example:

```
Start my day
 1  Command   npm run dev       in ~/Projects/web     keep running in Terminal
 2  Open      ~/Projects
 3  Ask Glide Read today's calendar and summarise it
```

### Running

- Steps run in order. A failed step stops the task and shows its name and the last lines of output.
- One card shows the current step. Stop ends the running command and skips the rest.
- Commands run off the main thread with `/bin/zsh -c` and `Providers.loginEnvironment`, so tools such as `npm`
  are found. Tools set up only in `.zshrc` (for example nvm) need checking on a real Mac.
- Stop kills the command's process group, as `Codex.Cancel` does. It cannot stop a command already handed to
  Terminal.
- A task started while another is running is refused with a message.
- Only a finished AI task continues to the next step. A failed, stopped or given-up one ends the task.
- An Ask Glide step receives the output of earlier commands (last 4,000 characters), marked as data from
  Glide and not from the user, so it can never grant a permission.
- The next step after Ask Glide starts only when the AI task finishes successfully.

### Safety

- Only the user adds or changes commands. A draft made by the AI runs nothing until the user reads it and saves.
- **The saved file is not trusted.** With file access on, the AI can write to `~/.glide`. Glide signs every step
  of every type (type, text, folder, run mode, task id, position) with a key kept in the Keychain. A missing or
  wrong signature means the step does not run until the user approves it again. Any Keychain error also means it
  does not run. The key is made and read
  with Apple's `security` tool, because macOS would ask for the Keychain password after every update of an ad-hoc
  signed app. So a program that can already run commands can read the key.
- Limits of signing: with terminal access on, the AI can already run commands, and it can edit files such as
  `package.json` that a signed command uses. The editor says so.
- The safety gate receives only the saved words. Command output goes to the AI separately, never inside the text
  that grants permissions. The hands-free and spoken marks stay on every Ask Glide step.
- A command may be a script of up to 50,000 characters; the dangerous-command scan reads it in overlapping
  pieces so all of it is checked. Hidden characters are refused. Cards indent a script's later lines and name long
  runs of spaces, so a command cannot look like another step.
- A file that fails to load is never overwritten. Today the next save would replace it.
- There is no cap on steps or saved tasks. A step over its length limit cannot be approved.
- Accepted limit: a signature has no version, so a step list the user signed earlier and later removed or edited
  can be written back and still be trusted.
- Taken from `hark`: command output goes to a file, not a pipe; a timeout asks the command to stop and kills it
  2 seconds later; each step has its own time limit and an "Ask before running" switch.
- Commands matching the existing dangerous-command rules (`rm -rf`, `sudo` and similar) ask on every run.
- Started hands-free, a task with a command asks for a click first.
- The command text is shown in full in the editor and on every confirmation card.
- A command inherits Glide's macOS permissions. The editor says so next to the command box.

### Editor

Saved tasks become a list with Run, Edit and Delete. Edit opens a sheet: name, then the steps (add, remove,
reorder), with a left-aligned scrolling text area for long prompts. "Describe it, and Glide drafts the steps"
fills the same sheet. Today a task can only be added or removed, so Edit is new.

### Old tasks

`{name, request}` loads as one Ask Glide step. The old file is copied to `saved-tasks.v1.json` before the first
write. The new file also keeps `request`, so an older Glide still reads the Ask Glide words.

## Build order

Each phase is usable alone and gets its own tests, hang and crash review, and commit.

| Phase | Content | Main files | Proof |
|---|---|---|---|
| 1 | Step model, loading old tasks, signatures | `SavedTasks.swift` | Old file loads; an edited command is refused |
| 2 | Runner for Open and Command: order, stop, timeout, output | new `TaskRunner.swift`, `App.swift` | Failure stops the task; Stop kills the child processes; large output does not hang |
| 3 | Ask Glide step and hand-over of output | `App.swift`, `Agent.swift` | Command output grants nothing |
| 4 | Editor and menu | `Settings.swift`, `MenuPanel.swift` | Screenshots of empty, long and many-step tasks |
| 5 | Glide makes the task itself: asking for an automation by voice or chat, or describing it in the editor, gives it a tool that proposes name and steps; a card shows every step and only a yes saves it | `App.swift`, `Tools.swift`, `MCPServer.swift` | A proposal cannot run or be saved without the yes; a hands-free yes does not count |
| Later | Schedule ("every weekday at 9") | | Separate design: sleep, missed runs, unattended approval |

## Open decisions

| Question | Proposed |
|---|---|
| Approach | B, with the safety rules above |
| A task with commands started by holding the talk key | Runs without a click; only hands-free asks |
| "Keep running" commands open in | Terminal (needs the macOS Automation permission) |
