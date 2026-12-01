#!/usr/bin/env bash
# Builds Bezel with SwiftPM and packages it into build/Bezel.app (ad-hoc signed).
# Usage: scripts/build-app.sh [release|debug]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
cd "$ROOT"

swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/Bezel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Bezel" "$APP/Contents/MacOS/Bezel"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

codesign --force --sign - --options runtime \
    --entitlements "$ROOT/Resources/Bezel.entitlements" "$APP"

echo "Built $APP"
echo "Run with: open \"$APP\""
