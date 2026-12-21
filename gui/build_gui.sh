#!/bin/zsh
# Build "Footage Uploader.app" (SwiftUI GUI) on the Desktop.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Desktop/Footage Uploader.app"
ICON="$HOME/Desktop/New Upload.app/Contents/Resources/AppIcon.icns"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
REPO_ROOT="$(cd "$HERE/.." && pwd)"
/usr/bin/plutil -replace FootageUploaderBase -string "$REPO_ROOT" "$APP/Contents/Info.plist"
if [ -f "$ICON" ]; then
  cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
fi

xcrun swiftc -O -swift-version 5 -parse-as-library \
  -target arm64-apple-macos13.0 \
  -framework SwiftUI -framework AppKit \
  "$HERE"/*.swift -o "$APP/Contents/MacOS/Footage Uploader"

chmod +x "$APP/Contents/MacOS/Footage Uploader"
/usr/bin/plutil -lint "$APP/Contents/Info.plist" >/dev/null
/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null
echo "Built: $APP"

if [ -d "/Applications/Footage Uploader.app" ]; then
  rm -rf "/Applications/Footage Uploader.app"
  cp -R "$APP" "/Applications/Footage Uploader.app"
  echo "Updated: /Applications/Footage Uploader.app"
fi
