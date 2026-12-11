#!/bin/bash
# Builds and runs the Streaming check (no AWS, no app window). Usage: tests/app/run.sh
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos14 \
  ../../src/app/Services/Streaming.swift StreamingCheck.swift -o "$OUT/streaming-check"
"$OUT/streaming-check" "$PWD/fake_rotate.sh"
