#!/bin/bash
# Builds "AWS 액세스 키 교체.app" with the Command Line Tools (swiftc, no Xcode project).
# Usage: src/app/build.sh [output folder]   (default: build/ in the repository; see README)
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
OUT="${1:-$ROOT/build}"
APP="$OUT/AWS 액세스 키 교체.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 1. compile every source folder (App, Core, Services, ViewModel, Views)
SOURCES=(App/*.swift Core/*.swift Services/*.swift ViewModel/*.swift Views/*.swift)
swiftc -swift-version 5 -O -parse-as-library -target arm64-apple-macos14 \
  "${SOURCES[@]}" -o "$APP/Contents/MacOS/AccessKeyRotate"
# 2. Info.plist and the rotation script with its akr package (the app runs this bundled copy)
cp Info.plist "$APP/Contents/Info.plist"
cp "$ROOT/src/rotate_host_key.py" "$APP/Contents/Resources/rotate_host_key.py"
rsync -a --exclude __pycache__ "$ROOT/src/akr/" "$APP/Contents/Resources/akr/"   # the package the entry script imports
# official AWS icon (rotation-app 8.7); without the file the app draws a badge
if [ -f aws-icon.svg ]; then cp aws-icon.svg "$APP/Contents/Resources/aws-icon.svg"; fi
# 3. icon
swift packaging/make_icon.swift "$WORK/icon.png"
mkdir "$WORK/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$WORK/icon.png" --out "$WORK/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
# 4. ad-hoc signature (local use only)
codesign --force --sign - "$APP"
echo "built: $APP"
