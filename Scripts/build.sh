#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
config=${CONFIGURATION:-release}
app="$PWD/dist/Stash.app"
args=(--build-system native -c "$config")
if [[ ${UNIVERSAL:-0} == 1 ]]; then args+=(--arch arm64 --arch x86_64); fi
swift build "${args[@]}" --product Stash
bin=$(swift build "${args[@]}" --show-bin-path)
mkdir -p "$app/Contents/"{MacOS,Resources}
cp "$bin/Stash" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "$app"
