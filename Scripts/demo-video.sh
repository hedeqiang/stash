#!/bin/bash
# Reuse native synthetic snapshots verbatim, or render a fresh set offscreen.
# STASH_SNAPSHOTS selects a read-only input folder. STASH_MEDIA_DIR overrides Docs/Media.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/stash-demo.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

if [[ -z ${STASH_SNAPSHOTS:-} ]]; then
    export STASH_SNAPSHOTS="$work/snapshots"
    mkdir -p "$STASH_SNAPSHOTS"
    Scripts/test.sh --filter 'InterfaceTests|editorWindowSnapshot|CapturePreview|translationInterfacePreviews'
fi

swiftc -target "$(uname -m)-apple-macos15" -swift-version 5 -parse-as-library -O \
    Scripts/demo-video.swift -o "$work/video"
"$work/video" "$STASH_SNAPSHOTS" "${STASH_MEDIA_DIR:-$PWD/Docs/Media}"
