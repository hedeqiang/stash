#!/bin/bash
# Regenerate synthetic release media on macOS. No desktop capture or network access.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z ${STASH_SNAPSHOTS:-} ]]; then
    export STASH_SNAPSHOTS="$PWD/tmp/previews"
    Scripts/preview.sh
fi

# Use the debug modules with @testable visibility. Full Xcode uses a different
# output layout, so build just the three view modules when needed.
dir=.build/debug
mkdir -p .build/demo
if [[ -d "$dir/Modules" && -f "$dir/StashEditor.build/EditorView.swift.o" ]]; then
    link=(-I "$dir/Modules" "$dir"/{StashEditor,StashTranslation,StashCapture}.build/*.swift.o)
else
    link=(-I .build/demo)
    for module in StashEditor StashTranslation StashCapture; do
        swiftc -swift-version 5 -target "$(uname -m)-apple-macos15" -enable-testing -whole-module-optimization \
            -emit-module -emit-object -module-name "$module" "Sources/$module/"*.swift -o ".build/demo/$module.o"
        link+=(".build/demo/$module.o")
    done
fi
swiftc -target "$(uname -m)-apple-macos15" -swift-version 5 -parse-as-library -O \
    "${link[@]}" Scripts/demo-video.swift -o .build/demo/video
.build/demo/video "$STASH_SNAPSHOTS"
