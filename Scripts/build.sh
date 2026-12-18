#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
config=${CONFIGURATION:-release}
mkdir -p dist
staging=$(mktemp -d "$PWD/dist/.stage.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/Stash.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
archs=("$(uname -m)")
if [[ ${UNIVERSAL:-0} == 1 ]]; then archs=(arm64 x86_64); fi
inputs=()
for arch in "${archs[@]}"; do
    args=(-c "$config" --arch "$arch")
    if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
        args+=(--build-system native)
    fi
    swift build "${args[@]}" --product Stash
    bin=$(swift build "${args[@]}" --show-bin-path)
    cp "$bin/Stash" "$staging/$arch"
    inputs+=("$staging/$arch")
done
lipo -create "${inputs[@]}" -output "$app/Contents/MacOS/Stash"
for arch in "${archs[@]}"; do lipo "$app/Contents/MacOS/Stash" -verify_arch "$arch"; done
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/"
cp Resources/{Stash.icns,StashBadge.pdf,StashStatusTemplate.pdf} "$app/Contents/Resources/"
cp -R Resources/ServiceIcons "$app/Contents/Resources/"
for strings in Resources/*.lproj; do
    mkdir -p "$app/Contents/Resources/${strings##*/}"
    cp "$strings"/InfoPlist.strings "$app/Contents/Resources/${strings##*/}/"
done
plutil -lint "$app/Contents/Info.plist" "$app/Contents/Resources/"*.lproj/InfoPlist.strings
identity=${SIGN_IDENTITY:--}
sign=(--force --options runtime --sign "$identity")
if [[ "$identity" != - ]]; then sign+=(--timestamp); fi
cat >"$staging/permissions.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.device.camera</key><true/>
<key>com.apple.security.device.audio-input</key><true/>
</dict></plist>
PLIST
if [[ -n ${CLOUD_PROFILE:-} ]]; then
    [[ "$identity" != - && ${TEAM_ID:-} =~ ^[A-Z0-9]{10}$ ]] || { echo 'CloudKit requires Developer ID and TEAM_ID.' >&2; exit 1; }
    cp "$CLOUD_PROFILE" "$app/Contents/embedded.provisionprofile"
    /usr/libexec/PlistBuddy "$staging/permissions.plist" \
        -c "Add :com.apple.application-identifier string $TEAM_ID.com.hedeqiang.stash" \
        -c "Add :com.apple.developer.team-identifier string $TEAM_ID" \
        -c 'Add :com.apple.developer.icloud-container-environment string Production' \
        -c 'Add :com.apple.developer.icloud-container-identifiers array' \
        -c 'Add :com.apple.developer.icloud-container-identifiers:0 string iCloud.com.hedeqiang.stash' \
        -c 'Add :com.apple.developer.icloud-services array' \
        -c 'Add :com.apple.developer.icloud-services:0 string CloudKit'
fi
codesign "${sign[@]}" --entitlements "$staging/permissions.plist" "$app"
codesign --verify --deep --strict "$app"
if [[ -e dist/Stash.app ]]; then mv dist/Stash.app "$staging/previous.app"; fi
mv "$app" dist/Stash.app
echo "$PWD/dist/Stash.app"
