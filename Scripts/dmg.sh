#!/bin/bash
# Make a drag-to-install disk image for one architecture from a universal Stash.app.
# The copy is thinned to that architecture and signed again with the same identity, so an
# installed preview keeps its signing certificate and can still update itself in place.
#
#   Scripts/dmg.sh <Stash.app> <arm64|x86_64> <output.dmg> [signing identity, default ad hoc]
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { printf '%s\n' "$*" >&2; exit 1; }

source_app=${1:-}
arch=${2:-}
output=${3:-}
identity=${4:--}
[[ -d "$source_app/Contents" && -n "$output" ]] || fail 'Usage: Scripts/dmg.sh <Stash.app> <arm64|x86_64> <output.dmg> [identity]'
[[ "$arch" == arm64 || "$arch" == x86_64 ]] || fail "Unsupported architecture '$arch'"

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stash-dmg.XXXXXXXX")
mount="$work/mount"
cleanup() {
    if [[ -d "$mount/Stash.app" ]]; then hdiutil detach "$mount" -quiet -force || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

root="$work/root"
mkdir -p "$root"
ditto "$source_app" "$root/Stash.app"
# `ditto --arch` leaves universal files intact on current macOS, so thin every Mach-O with lipo.
while IFS= read -r -d '' file; do
    archs=$(lipo -archs "$file" 2>/dev/null) || continue
    [[ "$archs" == *" "* ]] || continue
    lipo "$file" -thin "$arch" -output "$file.thin"
    chmod "$(stat -f %Lp "$file")" "$file.thin"
    mv "$file.thin" "$file"
done < <(find "$root/Stash.app/Contents" -type f -print0)
binary="$root/Stash.app/Contents/MacOS/Stash"
[[ "$(lipo -archs "$binary")" == "$arch" ]] || fail "Expected a $arch-only executable"
codesign --force --options runtime --timestamp=none --preserve-metadata=entitlements --sign "$identity" "$root/Stash.app"
codesign --verify --deep --strict "$root/Stash.app"
ln -s /Applications "$root/Applications"

rm -f "$output"
# Hosted runners occasionally report a busy device while creating images.
for attempt in 1 2 3; do
    if hdiutil create -volname Stash -srcfolder "$root" -fs HFS+ -format ULFO -ov "$output" -quiet; then break; fi
    [[ $attempt == 3 ]] && fail 'hdiutil could not create the disk image'
    sleep $((attempt * 5))
done
if [[ "$identity" != - ]]; then codesign --force --timestamp=none --sign "$identity" "$output"; fi

# Check the image users download: it mounts, holds a valid thin app and the Applications link.
hdiutil verify "$output" -quiet
mkdir -p "$mount"
hdiutil attach "$output" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
codesign --verify --deep --strict "$mount/Stash.app"
[[ "$(lipo -archs "$mount/Stash.app/Contents/MacOS/Stash")" == "$arch" ]] || fail 'Image holds the wrong architecture'
[[ "$(readlink "$mount/Applications")" == /Applications ]] || fail 'Image is missing the Applications link'
hdiutil detach "$mount" -quiet
echo "Created $output ($arch, $(du -h "$output" | cut -f 1 | tr -d ' '))"
