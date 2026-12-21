#!/bin/bash
# Render only the app's isolated preview fixtures. No screen capture or clipboard access.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/stash-demo.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -target "$(uname -m)-apple-macos15" -swift-version 6 -parse-as-library -O \
    Scripts/demo-{video,art,motion,sound}.swift -o "$work/video"
"$work/video" prepare "$work"
STASH_WALKTHROUGH="$work" STASH_SNAPSHOTS="$work" \
    Scripts/test.sh --no-parallel --filter 'walkthroughFrames|translationInterfacePreviews'
"$work/video" render "$work" "${STASH_MEDIA_DIR:-$PWD/Docs/Media}"
