#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
# SwiftPM's optimized test runner has no Stash.app resource bundle.
set -- -Xswiftc -DSTASH_TESTING "$@"
if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
    clt=/Library/Developer/CommandLineTools
    frameworks="$clt/Library/Developer/Frameworks"
    swift test --build-system native --disable-xctest \
        -Xswiftc -F -Xswiftc "$frameworks" \
        -Xswiftc -plugin-path -Xswiftc "$clt/usr/lib/swift/host/plugins/testing" \
        -Xlinker -F -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$clt/Library/Developer/usr/lib" "$@"
else
    swift test --disable-xctest "$@"
fi
