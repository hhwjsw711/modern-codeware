#!/bin/bash
# Build padprobe.swift into a real .app bundle.
# A non-bundled binary can't become the "active" app, and macOS routes game
# controller input only to the active app — which is the suspected reason
# input never arrives when running via `swift padprobe.swift`.
set -euo pipefail
cd "$(dirname "$0")"

APP="PadProbe.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>PadProbe</string>
  <key>CFBundleIdentifier</key><string>dev.noah.padprobe</string>
  <key>CFBundleName</key><string>PadProbe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHumanReadableCopyright</key><string>scratch</string>
</dict>
</plist>
PLIST

swiftc -O padprobe.swift -o "$APP/Contents/MacOS/PadProbe"
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "(ad-hoc signing skipped)"

echo "built $APP"
echo
echo "Run it (stdout stays in this terminal, but it activates as a real app):"
echo "  $(pwd)/$APP/Contents/MacOS/PadProbe --watch"
