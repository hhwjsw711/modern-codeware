#!/bin/bash
# Build ModernCodeware.app.
#
# A real .app bundle matters: a bare binary can't become the active app, and
# bundle identity is what lets macOS route controller input and grant TCC
# permissions consistently.
set -euo pipefail
cd "$(dirname "$0")"

APP="ModernCodeware.app"
swift build -c release
BIN=$(swift build -c release --show-bin-path)/ModernCodeware

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>ModernCodeware</string>
  <key>CFBundleIdentifier</key><string>dev.noah.modern-codeware</string>
  <key>CFBundleName</key><string>Modern Codeware</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Shows a live level meter while you hold a trigger to talk, so you can see the mic is hearing you.</string>
</dict>
</plist>
PLIST

cp "$BIN" "$APP/Contents/MacOS/ModernCodeware"

# Sidecar. node_modules is symlinked rather than copied — it is ~100 packages
# and this rebuilds on every change.
mkdir -p "$APP/Contents/Resources/sidecar"
cp sidecar/sessions.mjs sidecar/package.json "$APP/Contents/Resources/sidecar/"
ln -sfn "$(pwd)/sidecar/node_modules" "$APP/Contents/Resources/sidecar/node_modules"

# Brand icons. Missing ones fall through to SF Symbol placeholders — report
# them so a blank brand is visible at build time rather than discovered later.
mkdir -p "$APP/Contents/Resources/icons"
cp icons/*.svg icons/*.pdf icons/*.png "$APP/Contents/Resources/icons/" 2>/dev/null || true
# Check each extension separately: `ls a.svg a.pdf a.png` exits non-zero when
# ANY argument is absent, which reported false misses when only the svg existed.
for want in claude github chrome slack; do
  found=""
  for ext in svg pdf png; do
    [ -f "$APP/Contents/Resources/icons/$want.$ext" ] && found="$ext"
  done
  if [ -n "$found" ]; then echo "  icon: $want.$found"
  else echo "  icon MISSING: $want (using SF Symbol placeholder)"; fi
done

codesign --force --sign - "$APP" 2>/dev/null || echo "(ad-hoc signing skipped)"
echo "built $APP"
