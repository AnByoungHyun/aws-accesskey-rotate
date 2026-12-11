#!/bin/bash
# Builds the app and packs it into a designed DMG for other Macs (rotation-app requirement 10).
# Usage: src/app/package.sh   -> dist/AWS-AccessKey-Rotate-<version>.dmg
# The DMG window: background (packaging/make_dmg_background.swift) with the app and an Applications link (packaging/dmg_settings.py).
# dmgbuild runs through uvx (not installed in the repository). Not notarized: the receiving Mac asks once (README "설치 방법").
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)"
VOLUME="AWS 액세스 키 교체 $VERSION"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$ROOT/dist"

./build.sh "$WORK" >/dev/null 2>&1                              # 1. the app (set -e stops on failure)
swift packaging/make_dmg_background.swift "$WORK/bg.png" "$WORK/bg@2x.png" # 2. background 1x and 2x
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/bg.tiff" >/dev/null 2>&1

OUT="$ROOT/dist/AWS-AccessKey-Rotate-$VERSION.dmg"              # 3. the DMG with window layout
rm -f "$OUT"
uvx dmgbuild -s packaging/dmg_settings.py -D app="$WORK/AWS 액세스 키 교체.app" -D background="$WORK/bg.tiff" "$VOLUME" "$OUT" >/dev/null
hdiutil verify "$OUT" >/dev/null 2>&1                           # 4. checksum check
echo "built: $OUT ($(du -h "$OUT" | cut -f1 | tr -d ' '))"
