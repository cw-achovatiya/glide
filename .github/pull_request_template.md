## What and why

<!-- What this changes and why. Link the issue, for example "Closes #12". -->

## How it was tested

- [ ] Full `swift test` passes (see CONTRIBUTING.md for the Command Line Tools flags)
- [ ] A bug fix has a test that fails without the fix
- [ ] Ran in the installed app with `./build.sh`, and `~/.glide/reports` has no new freeze or crash report

Not tried in the real app:

## Hang and crash check

- [ ] I read the whole diff for the thread of each new call, lock order, force unwraps and casts, stale array indexes, and loops or waits with no limit
- [ ] Every new Accessibility query, subprocess and network call has a timeout
- [ ] Nothing goes around `SafetyGate`
- [ ] User-visible changes are added under "Unreleased" in CHANGELOG.md
