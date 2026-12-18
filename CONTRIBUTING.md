# Contributing to Glide

Thanks for helping. Glide clicks and types on a real Mac, so a hang or a crash stops someone's work. Most of the rules below exist to prevent that.

## Before you start

- For a bug, open an issue with the steps and, if you can, a report from `~/.glide/reports` (menu > Report a problem). Read it first: it can hold names of your apps and devices.
- For a new feature, open an issue first so we can agree on it before you write code.
- For a security problem, do not open an issue. See [SECURITY.md](SECURITY.md).

## Set up

You need macOS 14 or later, Swift 6 (Xcode or the Command Line Tools) and [Claude Code](https://claude.com/claude-code), installed and signed in.

```sh
git clone https://github.com/cw-achovatiya/glide.git
cd glide
./build.sh
```

`./build.sh` builds Glide, replaces `/Applications/Glide.app` and opens it. macOS asks for Screen Recording, Accessibility, Microphone and Speech Recognition the first time.

## Run the tests

With Xcode:

```sh
swift test
```

With only the Command Line Tools, `swift test` cannot find the test frameworks, so pass their location:

```sh
D=/Library/Developer/CommandLineTools/Library/Developer
swift test -Xswiftc -F -Xswiftc $D/Frameworks -Xlinker -F -Xlinker $D/Frameworks \
  -Xlinker -rpath -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/usr/lib
```

## Rules for code

- Create Accessibility roots only through `AXAccess`. Querying Glide's own process from a background thread deadlocks the app.
- Never block the main thread, and never wait on the main thread while holding a lock.
- Give every Accessibility query, subprocess and network call a timeout.
- Every action that sends, posts, pays or deletes goes through `SafetyGate`. Never add a path around it.
- Think about every screen state: a Glide window in front or under the pointer, a card open, several displays, an app that does not answer.

## Before you open a pull request

1. Read your whole diff for: the thread each new call runs on, lock order, force unwraps and force casts, array indexes from stale data, loops or waits with no limit, and any path around `SafetyGate`.
2. Run the full tests. They must pass.
3. A bug fix comes with a test that fails without the fix.
4. Run the change in the installed app with `./build.sh`, then check `~/.glide/reports` for a new freeze or crash report.
5. In the pull request, say plainly what you did not try in the real app.

Keep a pull request to one change. Write commit messages that say what changed, for example "Stop retrying a recogniser that cannot run", not "Fix bug".

## Releases

You do not need to bump anything. Every push to `work` is tested and released by GitHub Actions. `VERSION` holds major.minor and the patch number is the commit count. Add a line under "Unreleased" in [CHANGELOG.md](CHANGELOG.md) for anything a user would notice.

## Conduct

By taking part you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
