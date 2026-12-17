#!/bin/sh
# Build Glide and install it to /Applications.
set -eu
cd "$(dirname "$0")"
# Universal so the zip also runs on Intel Macs; host-only if this toolchain cannot.
if swift build -c release --arch arm64 --arch x86_64; then
  products=".build/apple/Products/Release"
else
  echo "Note: universal build failed, building for this Mac's architecture only."
  swift build -c release
  products=".build/release"
fi
count=$(git rev-list --count HEAD 2>/dev/null || echo 1)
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
  <key>NSMicrophoneUsageDescription</key><string>Glide listens while you hold Option+Space.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Glide turns what you say into a request.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Glide reads files you mention, such as a list in Downloads.</string>
</dict></plist>
PLIST
# Where the daily self-improvement finds this project.
/usr/libexec/PlistBuddy -c "Add :GlideSource string $PWD" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleVersion string $count" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string 1.$count" "$app/Contents/Info.plist"
# A requirement on the identifier, not the binary hash, so macOS keeps Glide's permissions across rebuilds.
codesign --force --sign - -r='designated => identifier "dev.glide.app"' "$app"
if pgrep -x Glide >/dev/null; then
  osascript -e 'tell application id "dev.glide.app" to quit' || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Glide >/dev/null || break; sleep 1; done
fi
rm -rf /Applications/Glide.app
ditto "$app" /Applications/Glide.app
rm -rf "$app"
open /Applications/Glide.app
echo "Glide installed and running."
