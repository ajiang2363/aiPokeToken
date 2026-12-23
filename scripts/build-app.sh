#!/bin/bash
# Builds build/AIPokeToken.app: a sandboxed menu bar app with no network entitlement.
set -euo pipefail
cd "$(dirname "$0")/.."

if ! ls Sources/PokeTokenCore/Sprites/*.png >/dev/null 2>&1; then
  echo "Note: no sprites found, so the app will show emoji. Run ./scripts/fetch-sprites.py first to download them." >&2
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=build/AIPokeToken.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/PokeTokenBar" "$APP/Contents/MacOS/"
cp -R "$BIN/AIPokeToken_PokeTokenCore.bundle" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.aipoketoken</string>
  <key>CFBundleName</key><string>AIPokeToken</string>
  <key>CFBundleExecutable</key><string>PokeTokenBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST

# Sandboxed, read-only access to ~/.claude, and deliberately no network entitlement.
codesign --force --sign - --entitlements scripts/AIPokeToken.entitlements "$APP"
echo "Built $APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -c network || true
