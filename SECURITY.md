# Security policy

Glide can see your screen, click, type and run commands on your Mac. A flaw in it can do real harm, so please report one privately.

## Report a vulnerability

Do not open a public issue. Use GitHub's private reporting instead:

1. Open the repository's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the problem, the steps to reproduce it, the Glide version (menu > About, or the release name) and your macOS version.

The report stays private between you and the maintainer. Once it is fixed, the fix ships in the next release and the advisory is published, with credit to you unless you ask not to be named.

## Supported versions

Only the latest release gets fixes. Glide releases on every change, so update before you report.

## How updates are checked

Glide's code requirement names only the app's identifier, which any copy can carry, so it proves nothing about who built one. An update is trusted because its checksum is in `SHA256SUMS.txt`, and that list is signed with the key whose public half, `updates.pub`, is inside the app.

## What is in scope

- **Screen capture**: Glide sharing screen pictures or on-screen text beyond what [README.md](README.md#what-leaves-your-mac) describes, or capturing when no task is running. Password field contents leaving the Mac.
- **Input control**: a click, key press or command Glide was not asked for, or one that a web page, document or message on screen can make it run (prompt injection).
- **Safety gate**: any way to send, post, pay or delete without the confirmation that `SafetyGate` asks for, or to turn on terminal commands, file editing or self-editing code when they are off in Settings.
- Data in `~/.glide` readable by other users, or a release zip that does not match its `SHA256SUMS.txt`.

## Not in scope

- Behaviour of Claude, Claude Code or Anthropic's service itself. Report those to Anthropic.
- The release build not being notarised by Apple. This is known and described in the README.
- Problems that need someone who already controls your user account.
