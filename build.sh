#!/bin/sh
# Build Glide and install it to /Applications.
set -eu
cd "$(dirname "$0")"
count=$(git rev-list --count HEAD 2>/dev/null || echo 1)
# With GLIDE_PACKAGE=<folder> the app is zipped into that folder, with its checksum, instead of installed.
package=${GLIDE_PACKAGE:-}
# VERSION holds major.minor; the commit count is the patch number.
version="$(cat VERSION).$count"
# Everything that ends up in the app. A release build takes over a minute even with nothing to do.
fingerprint() {
  {
    echo "$PWD $count"
    swift --version 2>&1
    cat updates.pub 2>/dev/null || true
    find Package.swift Package.resolved build.sh VERSION THIRD_PARTY_NOTICES.md Sources Resources -type f ! -name .DS_Store | LC_ALL=C sort |
      while IFS= read -r file; do echo "$file"; shasum <"$file"; done
  } | shasum | cut -c1-40
}
stamp=$(fingerprint)
installed=$(/usr/libexec/PlistBuddy -c "Print :GlideBuildStamp" /Applications/Glide.app/Contents/Info.plist 2>/dev/null || true)
if [ -z "$package" ] && [ "$stamp" = "$installed" ] && codesign --verify /Applications/Glide.app 2>/dev/null; then
  open /Applications/Glide.app
  echo "Nothing changed. Glide is already installed."
  exit 0
fi
# Universal so the zip also runs on Intel Macs; host-only if this toolchain cannot.
if swift build -c release --arch arm64 --arch x86_64; then
  products=".build/apple/Products/Release"
else
  echo "Note: universal build failed, building for this Mac's architecture only."
  swift build -c release
  products=".build/release"
fi
# Assembled inside .build so Spotlight never shows a second copy.
app=".build/Glide.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Glide" "$app/Contents/MacOS/Glide"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
# Resource bundles of the Swift packages Glide uses.
for bundle in "$products"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$app/Contents/Resources/"
done
# Their licences ask to travel with every copy.
mkdir -p "$app/Contents/Resources/Licenses"
cp THIRD_PARTY_NOTICES.md "$app/Contents/Resources/Licenses/"
for dependency in .build/checkouts/*; do
  for licence in "$dependency"/LICENSE* "$dependency"/NOTICE*; do
    [ -f "$licence" ] && cp "$licence" "$app/Contents/Resources/Licenses/$(basename "$dependency")-$(basename "$licence")"
  done
done
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>dev.glide.app</string>
  <key>CFBundleName</key><string>Glide</string>
  <key>CFBundleExecutable</key><string>Glide</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Glide starts your saved commands in Terminal.</string>
  <key>NSMicrophoneUsageDescription</key><string>Glide listens while you hold Option+Space.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Glide turns what you say into a request.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
</dict></plist>
PLIST
# Where the daily self-improvement finds this project. A downloaded copy has no project.
[ -n "$package" ] || /usr/libexec/PlistBuddy -c "Add :GlideSource string $PWD" "$app/Contents/Info.plist"
# The in-app updater accepts only releases signed by this key's private half; without the file it stays off.
if [ -f updates.pub ]; then
  key=$(tr -d ' \n\r\t' <updates.pub)
  if [ "${#key}" != 44 ] || [ -n "$(printf %s "$key" | tr -d 'A-Za-z0-9+/=')" ] ||
    [ "$(printf %s "$key" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" != 32 ]; then
    echo "updates.pub must hold a base64 Ed25519 public key." >&2
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Add :GlideUpdateKey string $key" "$app/Contents/Info.plist"
fi
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $count" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $version" "$app/Contents/Info.plist"
# Left out when a source file changed during the build, so the next run builds again.
[ "$(fingerprint)" != "$stamp" ] || /usr/libexec/PlistBuddy -c "Add :GlideBuildStamp string $stamp" "$app/Contents/Info.plist"
# A requirement on the identifier, not the binary hash, so macOS keeps Glide's permissions across rebuilds.
codesign --force --sign - -r='designated => identifier "dev.glide.app"' "$app"
if [ -n "$package" ]; then
  case $(lipo -archs "$app/Contents/MacOS/Glide") in
    *" "*) arch=universal ;;
    *) arch=$(lipo -archs "$app/Contents/MacOS/Glide") ;;
  esac
  zip="Glide-$version-macos-$arch.zip"
  mkdir -p "$package"
  # Only our own earlier zips, so a release never picks up an old one.
  rm -f "$package"/Glide-*.zip "$package"/Glide-*.dmg
  # Without these the zip carries macOS "._" files that show up as junk elsewhere.
  ditto -c -k --norsrc --noextattr --keepParent "$app" "$package/$zip"
  # The disk image shows the app beside a shortcut to Applications, to drag it across.
  dmg="${zip%.zip}.dmg"
  image=$(mktemp -d)
  ditto --norsrc --noextattr "$app" "$image/Glide.app"
  ln -s /Applications "$image/Applications"
  hdiutil create -quiet -volname Glide -srcfolder "$image" -format UDZO "$package/$dmg"
  rm -rf "$image"
  # The zip stays first: the installer and the fetch script read that line.
  (cd "$package" && shasum -a 256 "$zip" "$dmg" >SHA256SUMS.txt)
  rm -rf "$app"
  echo "Packaged $package/$zip and $dmg"
  exit 0
fi
if pgrep -x Glide >/dev/null; then
  osascript -e 'tell application id "dev.glide.app" to quit' || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Glide >/dev/null || break; sleep 1; done
  if pgrep -x Glide >/dev/null; then
    echo "Glide did not quit, so nothing was installed. Quit it and run this again." >&2
    exit 1
  fi
fi
rm -rf /Applications/Glide.app
ditto "$app" /Applications/Glide.app
rm -rf "$app"
open /Applications/Glide.app
echo "Glide installed and running."
