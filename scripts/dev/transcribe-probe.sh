#!/bin/bash
set -euo pipefail
if [ "$#" -ne 3 ]; then
  printf 'Usage: %s <hls-url> <seconds> <language>\n' "$0" >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p /tmp/antenna-batman
swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 "$root/Sources/Antenna/HLSAudioFeed.swift" "$root/Sources/Antenna/BatmanTranscriber.swift" "$root/scripts/dev/transcribe-probe-main.swift" -o /tmp/antenna-batman/transcribe-probe
exec /tmp/antenna-batman/transcribe-probe "$@"
