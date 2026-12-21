#!/bin/bash
# Render only the app's isolated preview fixtures. No screen capture or clipboard access.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/stash-demo.XXXXXXXX")
trap 'rm -r "$work"' EXIT
if [[ -z ${STASH_SNAPSHOTS:-} ]]; then
    export STASH_SNAPSHOTS="$work/snapshots"
    Scripts/preview.sh
fi
swiftc -target "$(uname -m)-apple-macos15" -swift-version 6 -parse-as-library -O \
    Scripts/demo-video.swift -o "$work/video"
"$work/video" "$STASH_SNAPSHOTS" "${STASH_MEDIA_DIR:-$PWD/Docs/Media}"
