#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export STASH_SNAPSHOTS="${STASH_SNAPSHOTS:-$PWD/tmp/previews}"
Scripts/test.sh --filter 'InterfaceTests|PanelTests|editorWindowSnapshot|CapturePreview|translationInterfacePreviews'
printf 'Rendered synthetic UI previews in %s\n' "$STASH_SNAPSHOTS"
