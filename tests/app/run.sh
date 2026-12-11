#!/bin/bash
# App checks without AWS or a window. Usage: tests/app/run.sh
#   1. Streaming: every output line arrives before the exit callback (200 runs)
#   2. Logic: RotationTracker, LogParser, SchedulerPolicy, AutoRefreshPolicy with recorded lines
#   3. LogWatcher: following the log file on a temporary file (about 8 s)
set -euo pipefail
cd "$(dirname "$0")"
APP=../../src/app
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  "$APP/Services/Streaming.swift" StreamingCheck.swift -o "$OUT/streaming-check"
"$OUT/streaming-check" "$PWD/fake_rotate.sh"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  "$APP"/Core/*.swift "$APP/Services/Shell.swift" -o "$OUT/logic-check" LogicCheck.swift
"$OUT/logic-check"
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  "$APP/Services/Streaming.swift" "$APP/Services/LogWatcher.swift" WatcherCheck.swift -o "$OUT/watcher-check"
"$OUT/watcher-check"
