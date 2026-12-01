#!/usr/bin/env bash
# Builds Bezel.app and packages it as build/Bezel.dmg: a compressed disk image holding
# the app next to an Applications shortcut, so installing is a single drag.
# Usage: scripts/make-dmg.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-app.sh" release

APP="$ROOT/build/Bezel.app"
DMG="$ROOT/build/Bezel.dmg"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/bezel-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

rm -f "$DMG"
hdiutil create \
    -volname "Bezel" \
    -srcfolder "$STAGE" \
    -fs HFS+ \
    -format UDZO \
    -imagekey zlib-level=9 \
    -ov "$DMG" >/dev/null

hdiutil verify "$DMG" >/dev/null
echo "Built $DMG (Bezel $VERSION, $(du -h "$DMG" | cut -f1 | xargs))"
