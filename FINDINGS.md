# Faster, more deterministic screen control

Running list of findings and planned changes. Started 18 Dec 2026 on branch `feature/faster-screen-control`.
Add every new finding here first. Implement all agreed changes in one pass. Nothing below is implemented yet.

## Goal

Glide should finish tasks faster and behave the same way each time. Today it works out one step at a time.

## How Glide works today

- Claude sees the screen only as screenshots, shrunk to 1024 px on the long side. No accessibility tree and no OCR is sent to it.
- The request goes to Claude as text. Claude decides whether to call `look` or `act`.
- `act` can run several steps and returns one new frame at the end. Steps run blindly, with no check between them.
- An identical frame is replaced by a line of text.
- Simple commands skip Claude (instant commands, native actions, saved routines).
- Short simple requests can go to the Haiku model (`ModelTier.swift`). Compound requests do not.
- Accessibility is already used for safety checks (`AXProbe`) and silent clicks (`SilentPress`).

## Measurements from `~/.glide` logs

- 113 finished tasks under 60 s: median 1 screen call, about 100k tokens, mostly cache reads.
- 114 finished tasks with actions: 5154 s total. Actions 338 s (about 7%), waits 631 s (about 12%).
  The rest is mostly model round trips, and also includes pauses for the user. This split is not measured.
- Examples: "minimise VS Code" 5 s, 33k tokens. "Open YouTube web search in Chrome" 9 s, 72k tokens.
- One screenshot is about 900 tokens (estimate from image size).

## Research

### OpenAI Skydive (announced 14 Dec 2026)

- Streams live video of the desktop and voice audio into one model. It sees the screen while actions run and can start step one while you are still talking. Source: https://openai.com/index/meet-skydive/
- OpenAI's own figures: about 2 minutes per task against 11 before, similar accuracy.
- No public API found. Frame rate and use of the accessibility tree are not stated. Multi-step planning is not described.
- Older Sky-based Codex computer use sends a screenshot plus a numbered accessibility tree and prefers clicking by element. Reverse-engineered, unverified: https://github.com/vtomnet/codex-cua-tea/blob/main/SkyComputerUseService.md

### Ways to show the AI the screen

| Way | Good | Bad |
|---|---|---|
| Screenshot (today) | Works on any app | Model guesses pixel positions |
| Accessibility tree | Click by element, more deterministic | Weak in canvas, video and some custom apps |
| On-device OCR | Cheap text with positions | Misses icons |
| Live video | No stop-and-look gap | No Claude API known. Gemini Live reported at about 1 frame a second (blog sources) |
| Local vision model | No network trip | No reliable Mac speed or accuracy numbers found |
| App scripting, URLs, browser control | Instant and exact | Per app only |

## Research round 2: reading the screen without a screenshot each time

### Freefall (local copy in `../freefall-reference`, MIT)

Read in code and README, not run.

- Sends a numbered accessibility table with the screenshot (id, role, name, value, enabled, position), at most 150 elements (`src/freefall/elements.py`, `app/Sources/FreefallClient/Elements.swift`).
- The model can write `press #12` or `type #7 "text"`. The element is re-read before acting and refused if its role, name or frame changed (`ElementCheck` in `ElementTable.swift`).
- Streams frames as the screen changes, sends yes/no judgments to a small decision model, and assesses risk while the reply streams.
- Optional local pointer model (Dexter-1): about 0.95 s a step on M1 Pro, per its README.

### Text instead of pixels

- Claude takes images, text and PDF. An SVG would be text that we generate ourselves; a numbered element list carries the same facts in fewer tokens.
- Browser: accessibility snapshots with element refs (Playwright MCP, Vercel agent-browser). Canvas apps (Sheets, Figma, Canva) still need pixels.
- Mac tools: Peekaboo (MIT, needs macOS 15), Vercel agent-desktop. No speed benchmarks found.
- OCR fallback: Apple Vision, roughly 100 ms to 1 s per screen in user reports. Its first `.accurate` call can stall on some macOS versions.

### Models that look at the screen and click

| Model | Speed per click | Accuracy | Licence | Source |
|---|---|---|---|---|
| Offstage macOS-Ground v2 4B | about 0.7 to 0.9 s | 97% on its own 73-item set, 62% on ScreenSpot-Pro macOS | MIT | vendor card |
| Qwen3-VL-4B | 2.3 s | 73% | not checked | one author's test, M5 24 GB |
| Qwen3-VL-8B | 3.6 s | 74% | not checked | same |
| Holo1-7B | 3.0 s | 69% | not checked | same |
| Holo4-27B | not stated | not checked | CC BY-NC (non-commercial) | model card |

Sources: https://talkaiwith.substack.com/p/i-pointed-11-open-source-models-at and https://huggingface.co/exla-ai/offstage-macos-ground-v2-4b-mlx-8bit

Gemini computer use also works from screenshots and states no latency: https://aistudio.google.com/docs/computer-use

### Not measured

Accessibility tree size and read time, and OCR time, on this Mac. The terminal lacks Accessibility and Screen Recording permission.

## Research round 3: alternatives, evidence, design (18 Dec 2026)

Nothing here was reproduced. Speed claims are mostly by each project's own author.

### Evidence

- Claude takes text and images only. No video or live stream.
- Compact element tree plus screenshot measured best: Claude Opus 4.5 68.0% vs 61.5% screenshot only (https://arxiv.org/html/2605.13631v3, benchmark not named). A compressed tree used about 22% of raw-tree tokens (https://iyatomilab.github.io/a11y-compressor/).
- Model calls are 75 to 94% of agent latency (https://arxiv.org/abs/2506.16042).
- Replaying a saved run with screen checks was 8.5 to 13x faster (https://arxiv.org/abs/2606.17929, abstract only).
- Image cost is ceil(w/28) x ceil(h/28) tokens. A 1024x640 frame is 851.
- Through Claude Code CLI, old screenshots cannot be removed from history. The levers are what each result contains, `--effort`, `--model`, and when to start a fresh session.

### Projects (source read by an agent, not run)

| Project | Licence | Worth borrowing |
|---|---|---|
| Freefall | MIT | Element table and stale check, run commands as they stream, changed-frame gate. Swift client. 3 days old |
| cua-driver | MIT (perception add-on AGPL) | Diff reads, Electron/Chrome accessibility switch-on, background input |
| Hush | MIT | Refs that survive re-renders, batch then diff, settle on accessibility events |
| agent-desktop | Apache-2.0 | Fail closed on stale refs |
| mcp-server-macos-use | BSL, not free for production | Ideas only |

Name clash: another project is called Glide (https://github.com/kendrekaran/freefall).

### Skydive

Streams video and audio into GPT-6.1 Terra. OpenAI claims 17 to 26x faster to see and click. No API found.

## Feeding the screen: limits and workarounds

### Why Claude cannot watch a live stream

- A model call takes a finished input, then writes the answer. Nothing can be added while it is writing.
- The accepted inputs are text and images (and documents). There is no video or audio input.
- Skydive's model was built to take video and audio as a continuing input (OpenAI, internals unpublished). A client app cannot add that to Claude.

### Closest we can do

- Capture locally (already 15 frames a second) and send only what changed, as a crop with its position. A 512x256 crop is 190 tokens, a full 1024x640 frame 851.
- Send a new frame between tool calls. Glide's `claude` process already accepts messages mid-task (`Agent.swift`).
- Act on the answer as it streams out, instead of waiting for all of it. Needs work: MCP tools run only once a call is complete.
- Full frames at 1 a second would add about 51k tokens a minute, all re-read on later turns.
- Alternative: a realtime model (Gemini Live, reported about 1 frame a second) watches and acts, Claude plans. Adds a second provider that sees the screen.

### Apps with no accessibility tree, or unfamiliar ones

- Apple Vision OCR gives text with positions. Needs only Screen Recording.
- Local grounding model turns "the export button" into a point.
- Browser DOM through the debugging protocol or an extension, without macOS accessibility.
- Without the macOS Accessibility permission Glide cannot click or type at all, whatever it reads.
- Unknown domain: Claude reads the picture; add web search, `remember` notes and replay of runs that worked.

## Decision (proposed, not approved)

Keep Glide's own engine and safety gate. Port Freefall's Swift element table (keep the MIT notice). Do not adopt cua-driver whole: it is a second engine beside the safety gate, and its tool list is reported at about 50k tokens.

## Plan, smallest first

1. [ ] Numbered element table (cap 60, a guess) and `press`/`type`/`focus` by id with a stale check. New `Elements.swift`; `Tools.swift` schema, parser and step loop; prompt in `Agent.swift`. Ids become clicks before `gate.check`, so the safety gate is unchanged.
2. [ ] Turn on accessibility for Chrome (`AXEnhancedUserInterface`) and Electron (`AXManualAccessibility`). Retest window move and resize.
3. [ ] After an action send only the table changes. Send a picture only for a new app, a thin table, a large change, or `look`. Also for the first frame sent with a request (`Agent.swift`).
4. [ ] `expect` checks per step and press by name, so one `act` covers screens not seen yet.
5. [ ] No-model path for more commands (URLs, app scripting), then replay of repeated tasks.
6. [ ] Compare effort levels and Haiku for simple tasks, by cost and success per finished task.
7. [ ] Later: start on stable speech; a local grounding model for canvas apps.

## Plan ahead before the first action (priority request)

- Claude writes the whole route in one call: each step names its target (role and name, not pixels) and what should appear next.
- The Mac runs the steps and waits for each expected result. Claude is called again only on a mismatch.
- Needs plan items 1 and 4, so build 4 straight after 1 and 2, before the changes-only work.
- Works for familiar flows. On unknown screens Claude plans up to the first screen it cannot predict.
- Skydive's published material does not describe multi-step planning.

### Research on planning ahead (authors' own figures, not reproduced)

- UFO2: several actions per model call, each checked against live UI state before it runs. Model calls down up to 51.5% on one Windows benchmark, about 10% on another. https://arxiv.org/abs/2504.14603
- ActionEngine: a map of the site built beforehand, then one program per task. 95% success and about 1 model call against 66% for step-by-step agents, on WebArena's Reddit subset only. https://arxiv.org/abs/2602.20502
- AOSpec: longer lookahead saves more time but predicts less accurately, and a wrong action can change state that cannot be undone. https://arxiv.org/abs/2608.00881

Proposed rules:
- Check the target exists and is enabled before each step, and the expected result after it.
- On a mismatch stop, and send what ran, what was expected and what is there now. Claude replans from that point.
- No blind retry of a step that may already have taken effect.
- The plan ends at the first screen Claude cannot predict.
- The safety gate runs on every step, as today.
- A verified plan is saved for replay (plan item 5).

## Act while deciding and while the user speaks (replaces "whole route first")

Never wait for a full plan or a full sentence. Run each step as soon as it is clear; plan ahead only as a by-product.

- Run each command as Claude writes it (as Freefall does), not after the reply ends. MCP tool calls run only once complete, so this needs small calls or reading partial messages.
- On stable partial speech (about 0.4 s unchanged), run clear reversible steps with the no-AI parser: open app, switch, scroll, open URL.
- Send, post, delete and pay wait for the finished sentence and the safety gate.
- A later "no" or "not that" stops the remaining steps.
- Hands-free: opening an app on overheard speech is currently not allowed without a check (`needsNoCheck`). Decide whether to keep that.
- Order: after the element list and Chrome support, before send-only-changes. This moves plan item 7's "start on stable speech" up.

## Implementation status (18 Dec 2026, uncommitted)

The lines above saying nothing is implemented are from the research stage.

Built: element list, click/type by id or name with stale check, Chrome/Electron switch-on, changes-only results, `expect` checks, OCR fallback, early actions for push-to-talk, a few no-AI commands, `frames` and `table_lines` in the journal. Switches: `elementControl`, `earlyActions` (both default on).

Not built: running commands while Claude is still writing, cropped screen patches, replay of new plans, effort/model tuning, local click model, realtime model.

Not verified on the real app: everything that needs Accessibility or Screen Recording, speed and token savings, `--eval` runs, the 10-task benchmark.

Known limits: early steps can reset a new push-to-talk session if the key is pressed again while they run; small list changes send no picture even if a canvas changed; a thin list costs up to about 2k extra tokens; an overlay inside the same window is not detected.

## Measured on this Mac after install (18 Dec 2026)

`Glide --eval-elements` (run through the installed app), second read of each open app:

| App | Listed | Named controls | About tokens | ms |
|---|---:|---:|---:|---:|
| VS Code | 60 (cut) | 60 | 713 | 40 |
| Chrome | 60 (cut) | 51 | 679 | 28 |
| Teams | 60 (cut) | 60 | 619 | 53 |
| Notes | 25 | 14 | 273 | 39 |
| Claude desktop, Herdr, Finder | 0 to 1 | 0 to 1 | under 60 | under 10 (thin, screenshot used) |

- A list costs nearly as much as a frame (851 tokens), so savings come only when later results send changes without a picture.
- Three apps hit the cap of 60, so a target can be missing from the list.
- Evals: guards 20/20, windows 14/14, agent (sonnet) 31/31 with a 3.6 s median, gate one failure ("thank you so much" judged ACT; hands-free code was not changed). Agent evals use a web view and do not exercise the element list.
- The 10-task benchmark has not been run.

## Freeze found in first real use (18 Dec, 21:34), fixed

A click by element id asked macOS what was at a point from a background thread. The point was over a Glide window, so Glide built its own SwiftUI accessibility tree off the main thread and deadlocked with the main thread. Seen in `~/.glide/reports/freeze-20261218-213434.zip`. `ScreenHit` (`SafetyGate.swift`) now never hit-tests Glide itself; the safety check and the covered check both use it. The hang is a timing race and was not reproduced on demand.

## After the freeze review (installed 18 Dec, about 21:50)

All Accessibility roots go through `AXAccess`; rules in `CLAUDE.md`. Also fixed: a crash on a very long number after `@` in page text (antigravity only), and two missing 0.25 s timeouts. 258 tests, guards 20/20, windows 14/14.

## Why "zip and send to Teams" was slow (from Glide's logs)

About 2 min build and zip (normal), then the wrong Teams group and 8 spoken corrections, each restarting an Opus run, then the freeze above. Ideas, not approved: a saved routine with the exact group name, treat a correction as an addition to the running task, skip the rebuild when nothing changed.

## Plan of 19 Dec: one chat mode, images, pointing, long tasks (proposed, not approved)

Releases are paused. Research by agents reading code and docs; nothing run.

### Why long tasks stop (verified in code)
- Outside Complex mode: wrap-up message at 90 s, stopped at 180 s (`Patience.swift`), 150 tool calls (`Agent.swift`).
- A new session past 60k tokens or 120 s idle keeps only a 240-character recap, so the plan is lost.
- "go ahead" between steps is routed to the Haiku session, which does not know the task.
- The backup stop timer clears the recap. API errors and a dead CLI process are not retried.

### Phases
1. **Stop dropping tasks.** Time per step, not per task; no Haiku mid-task; keep the recap; change the wrap-up message.
2. **One mode.** Remove Complex mode; file access becomes a setting, off for new installs (kept on for current Complex users). Chat opens docked with a model picker (Sonnet, Haiku, Opus, Opus plan); changing it starts a new session with a recap.
3. **Live activity.** `--include-partial-messages`: thinking, text, tool cards, command output, retries, Stop. Batch updates about every 100 ms; do not save deltas. No embedded terminal.
4. **Glide holds the plan.** Steps stored by Glide, re-sent each turn, only status can change, continues by itself within limits (40 steps, 3 retries a step, 60 min, cost budget), checklist in chat, resume after a crash.
5. **Images and pointing.** Attach, paste, drop (max 4, 1568 px); cursor note and ring for "this/here"; hotkey to draw a box on screen.
6. **Features.** Saved tasks, personal word list for voice, keep the Mac awake during long tasks, apps Glide must never touch.

### Notes
- `opusplan` runs as Sonnet with Glide's `--permission-mode=auto`. "Opus plan" means Opus writes the plan (phase 4), Sonnet runs it.
- Phase 3 built (19 Dec). Two real `claude -p --include-partial-messages` runs (CLI 2.1.353, Sonnet) streamed `text_delta` and `input_json_delta` but no thinking (`thinking_tokens: 0`), so the Thinking fold shows only when `thinking_delta` arrives. Retries come as `system/api_retry` (documented). agy's thought, plan and tool updates are mapped from the ACP spec, not seen live.

- Phase 4 built (19 Dec, `TaskPlan.swift`). Tools `plan_set`, `step_done`, `step_blocked`; saved in `~/.glide/tasks/plan.json`. A plan block rides on every message while one is open. Glide sends the continue itself, within 3 a step, 40 steps, one hour since the user last spoke; asks when a step ends twice without progress on an unchanged screen, or after a send, post, payment or delete went through for an unfinished step. Stop, a failure or a question pause it; a restart offers Resume and never resumes by itself. Opus plan: Opus until a plan is set, then Sonnet in a fresh session with a recap. Added prompt about 250 tokens a request (tool definitions about 200, prompt about 50), cached; the block is about 60 to 150 tokens, only while a plan is open. Not run against a real model.
- Phase 6 built (19 Dec): saved tasks (`SavedTasks.swift`), words to know (contextualStrings, Whisper prompt tokens, Parakeet custom vocabulary), keep awake while `working` (`KeepAwake`), apps Glide must never touch (`NeverTouch.swift`), and Don't interrupt (`DoNotInterrupt.swift`). Not run in the installed app.
- Known limit: an open plan only grows. A new job while an old plan is paused joins it; New chat clears it.

## UX decisions (19 Dec, owner delegated them; building now)

- One conversation is one session. Push-to-talk, hands-free and typing all add to it. Chat shows it.
- Opening Chat only opens Chat. It never changes mode, model or behaviour, and it never opens by itself.
- The chat header has the model picker and New chat. Changing the model starts a new session with a short recap and says so in one line.
- Complex mode is gone. File access is a plain setting. Time limits apply per step.
- Opus plan appears in the picker only once Glide holds the plan (phase 4).
- A new user gets a short guide; wording is plain and the same everywhere.
- Build order: 1 and 2 (now), 3 live activity, 5 images and pointing, 4 plan, guide, features. Review after each.

## Benchmark before and after

10 tasks, 3 runs each: minimise VS Code; new Chrome tab and YouTube search; play first result; switch tab by name; rename a test file in Finder; change a System Settings option; new note with given text; VS Code Toggle Word Wrap; draft a Slack message without sending; read the newest Gmail subject.

Measure: pass or fail, seconds, tool calls, errors, tokens (input, cache read, cache write, output), images sent. Add `frames` and `table_lines` to `journal.jsonl`.

## Open questions

- Approve the plan and the 10 tasks?
- Accessibility and Screen Recording for the terminal, to measure table size and read time first.
