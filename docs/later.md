# Work left for later

Written 25 Dec 2026. Planned for after 30 Dec, when the shared Claude weekly limit resets.

Full research and findings are outside the repo, in `~/Desktop/Personal/glide-handoff/`
(`HANDOFF.md` and `audit/`). Findings come from reading code; check each one before fixing it.

## Before the next release

- Fix the remaining high-severity findings (`audit/round4/`, `audit/round5/`).
- Screenshot check of the new screens in light and dark.
- Install with `./build.sh`, try it on a real Mac, check `~/.glide/reports`, and look for memory leaks.
- Test a real API key and a real Bedrock account.
- Check that Claude Code obeys the rule that keeps it out of `~/.glide`.
- Notarise the app (needs an Apple Developer account).

## Later

- **Quiet tasks:** a second AI session for research, drafts and file work that cannot control the
  screen, with a Tasks list showing progress, result and Stop. One at a time. It asks before one task
  uses both private files and the web.
- **Background window work:** first only look at a covered window. Then press and fill in it, off by
  default until tested on real apps, never taking the screen without asking.
  Plan: `audit/noca-full-report.md`.
- **Smaller findings:** `audit/round4/verified-*.md` has checked fixes with tests. Eight areas of
  round 4 are not verified yet (app, desktop, elements, safety, speech, voice, tasks, setup), and
  `audit/round5/` is not verified.
- **Decisions for the owner:** items marked "needs the user's decision" in the verified files.
- **Final review:** five reviewers (hangs, memory leaks, safety, lost behaviour, crashes).
