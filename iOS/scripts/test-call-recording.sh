#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-call-recording.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
# Exercise the production recorder with generated PCM. Never touch the app library.
xcrun swiftc -parse-as-library -module-cache-path "$OUT/cache" \
    "$ROOT/AirSIM/CallRecording.swift" "$ROOT/CallRecordingSmoke/main.swift" -o "$OUT/checks"
"$OUT/checks" "$OUT/recordings"
