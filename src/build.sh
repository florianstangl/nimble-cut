#!/bin/bash
# Baut „Nimble Cut.app“ in build/ – nur mit den Command Line Tools (kein Xcode).
# Mit --install wird die App zusätzlich nach /Applications kopiert.
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"

if ! command -v swift >/dev/null 2>&1; then
  echo "❌ Swift wurde nicht gefunden. Installiere die Entwicklerwerkzeuge mit:  xcode-select --install"
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
echo "🔨 Baue Nimble Cut $VERSION (Apple Silicon) …"
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/Nimble Cut.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/NimbleCut" "$APP/Contents/MacOS/NimbleCut"
cp Info.plist "$APP/Contents/Info.plist"
if [ -d Icon/AppIcon.iconset ]; then
  iconutil -c icns Icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

if security find-identity -p codesigning 2>/dev/null | grep -q "Nimble Lokal"; then
  codesign --force --deep --sign "Nimble Lokal" "$APP" >/dev/null
else
  codesign --force --deep --sign - "$APP" >/dev/null
fi
echo "✅ Gebaut: $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
  pkill -x NimbleCut 2>/dev/null || true
  sleep 0.5
  rm -rf "/Applications/Nimble Cut.app"
  cp -R "$APP" "/Applications/Nimble Cut.app"
  echo "   Installiert: /Applications/Nimble Cut.app"
fi
