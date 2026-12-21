#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export STASH_SNAPSHOTS="${STASH_SNAPSHOTS:-$PWD/tmp/previews}"
export STASH_CAPTURE_STATES="${STASH_CAPTURE_STATES:-$STASH_SNAPSHOTS}"
export STASH_CAPTURE_KEYS="${STASH_CAPTURE_KEYS:-$STASH_SNAPSHOTS}"
Scripts/test.sh --no-parallel --filter 'InterfaceTests|PanelTests|editorWindowSnapshot|CapturePreview|RecordingSetupPreview|previewFillsItsPanel|translationInterfacePreviews|shareProgressPreview|updateNoticeAndProgressRender'
printf 'Rendered synthetic UI previews in %s\n' "$STASH_SNAPSHOTS"
