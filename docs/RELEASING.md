# Releasing Glide

Versions are `major.minor.patch`: `VERSION` holds the first two, and the patch is the commit count.

## Publish

Push the commit first, then build from a clean checkout so uncommitted edits are not shipped:

```sh
git push
GLIDE_PACKAGE="$PWD/dist" ./build.sh        # zip, dmg and SHA256SUMS.txt in dist
./scripts/sign-release.sh dist              # SHA256SUMS.txt.sig, checked against updates.pub
cp scripts/install.sh dist/install.sh
gh release create "v$(cat VERSION).$(git rev-list --count HEAD)" dist/* --target "$(git rev-parse HEAD)" --generate-notes
```

Upload `SHA256SUMS.txt.sig` with the rest: the updater refuses a release without it. The Release workflow in GitHub Actions does the same when started by hand.

Then copy the zip to the mirror the installer tries first, since GitHub's download server is very slow on some networks. This needs `npx wrangler login` with access to the company Cloudflare account:

```sh
zip=$(awk 'NR == 1 { print $2 }' dist/SHA256SUMS.txt)
npx wrangler r2 object put "glide-downloads/$zip" --file "dist/$zip" --content-type application/zip --remote
```

Until then, installs of the new version download from GitHub. In-app updates always do.

To keep the newest zip in `~/Glide-latest` on your Mac (needs `gh` signed in), run `./scripts/fetch-latest.sh --schedule` once.

## Signing with a Developer ID

Optional. Without it the app is signed ad hoc, and people who download it by hand must allow it in System Settings > Privacy & Security. With it, `build.sh` uses two variables:

- `GLIDE_SIGN_IDENTITY`: the name of a "Developer ID Application" certificate in the keychain, such as `Developer ID Application: Example Ltd (TEAM123456)`.
- `GLIDE_NOTARY_PROFILE`: a profile saved with `xcrun notarytool store-credentials`. With it, Apple also notarises the zip and dmg of a packaged build. It needs `GLIDE_SIGN_IDENTITY`.

The Release workflow does both when these secrets are set, and signs ad hoc when they are not: `DEVELOPER_ID_CERTIFICATE` (the .p12 file in base64), `DEVELOPER_ID_PASSWORD` (its password), `GLIDE_SIGN_IDENTITY`, `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID` and `NOTARY_PASSWORD` (an app-specific password).

## The update key

Make the key pair once:

```sh
swift scripts/update-key.swift generate
cp ~/.glide-release/updates.pub updates.pub
```

`~/.glide-release/updates.key` is the private half. Keep it only on your Mac (`chmod 600`), back it up somewhere safe, and never commit it. If it is lost, installed copies cannot update themselves; they need the install line again. `updates.pub` goes in the repository and `build.sh` puts it in the app. A build without it has updates switched off.

`sign-release.sh` reads the key from `GLIDE_UPDATE_KEY` (default `~/.glide-release/updates.key`). For the Release workflow, store its text as the `UPDATE_SIGNING_KEY` secret.

## How Glide updates itself

With **Settings > General > Update automatically** on (the default), Glide:

1. Checks at most once every 6 hours, plus up to 30 minutes, while nothing else is going on. No GitHub account is needed; a signed-in `gh` or saved token is used only if GitHub's anonymous limit is reached.
2. Checks the signature of `SHA256SUMS.txt`, then downloads the zip. It must match its checksum, be newer, and carry the same app identifier and code signature.
3. Installs while you are not using Glide, keeps the previous version and reopens.
4. Puts the previous version back if the new one does not run for 60 seconds or quit normally.

A new major version waits for you to click Install. The log is `~/Library/Logs/Glide/update.log`.

## Company policy

`/Library/Application Support/Glide/policy.json` (or the same path in the home folder) accepts `{"autoUpdate": false}` to stop automatic checks and `{"pin": "2.0.65"}` to allow only that version. A policy file that cannot be read, has an unknown key or is a symlink stops all installs.
