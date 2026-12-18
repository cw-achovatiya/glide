# Glide rules

Glide drives the user's Mac. A hang or crash stops their work, so every change is checked for both before it is called done.

## Threads and Accessibility

- Create Accessibility roots only through `AXAccess`. A query on Glide's own process from a background thread deadlocks the app (freeze of 18 Dec 2026).
- Think about every screen state: a Glide window in front or under the pointer, a card open, several displays, an app that does not answer.
- Never block the main thread, and never wait on the main thread while holding a lock.
- Every Accessibility query, subprocess and network call has a timeout.

## Before calling a change done, and before any commit

1. Read the whole diff for: thread of every new call, lock order, force unwrap or force cast, array index from stale data, unbounded loop or wait, a path around `SafetyGate`.
2. Have a separate agent review the diff for hangs, crashes and edge cases. Fix or report each finding.
3. Run the full tests (Command Line Tools need the framework flags):
   `D=/Library/Developer/CommandLineTools/Library/Developer; swift test -Xswiftc -F -Xswiftc $D/Frameworks -Xlinker -F -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/usr/lib`
4. A fix gets a test that fails without it.
5. Run it in the installed app (`./build.sh`), then check `~/.glide/reports` for a new freeze or crash report.
6. Say plainly what was not run on the real app.
