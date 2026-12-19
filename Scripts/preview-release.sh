#!/bin/bash
# Only self-signed betas use this path. Stable releases require release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { printf '%s\n' "$*" >&2; exit 1; }
action=${1:-}
tag=${2:-}
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-beta\.[1-9][0-9]*$ ]] || fail 'Expected vX.Y.Z-beta.N'
Scripts/release.sh preflight "$tag"
version=${tag#v}
app=dist/Stash.app
archive="Stash-$version.zip"
# Disk images to install by hand, one per chip. The ZIP and SHA256SUMS stay exactly as before:
# in-app updates since beta.12 and the Homebrew tap read them and expect one line.
images=("Stash-$version-apple-silicon.dmg:arm64" "Stash-$version-intel.dmg:x86_64")
pin=Resources/PreviewSigning.pem
stable_id=com.hedeqiang.stash
scratch=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stash-preview.XXXXXXXX")
chain="$scratch/preview.keychain-db"
cleanup() {
    if [[ -f "$chain" ]]; then security delete-keychain "$chain"; fi
    for mount in "$scratch/arm64" "$scratch/x86_64"; do
        if [[ -d "$mount/Stash.app" ]]; then hdiutil detach "$mount" -force -quiet || true; fi
    done
    rm -rf "$scratch"
}
trap cleanup EXIT
openssl x509 -in "$pin" -outform der -out "$scratch/pin.der"
fp=$(shasum -a 256 "$scratch/pin.der" | cut -d ' ' -f 1)

verify() {
    local bundle=$1
    shift
    local archs=(arm64 x86_64)
    if [[ $# -gt 0 ]]; then archs=("$@"); fi
    codesign --verify --deep --strict --verbose=2 "$bundle"
    codesign -d --extract-certificates="$scratch/cert" "$bundle"
    cmp "$scratch/cert0" "$scratch/pin.der" || fail 'Signing certificate mismatch.'
    cmp "$bundle/Contents/Info.plist" Resources/Info.plist
    case "$tag" in
        v0.1.0-beta.[1-4]) ;; # These four releases predate in-app preview discovery.
        *) printf '%s\n' "$version" | cmp - "$bundle/Contents/Resources/PreviewVersion.txt" ||
            fail 'Signed preview version does not match its tag.' ;;
    esac
    [[ $(plutil -extract CFBundleIdentifier raw -o - "$bundle/Contents/Info.plist") == "$stable_id" ]] || fail 'Unexpected app identifier'
    for arch in "${archs[@]}"; do lipo "$bundle/Contents/MacOS/Stash" -verify_arch "$arch"; done
    [[ $(lipo -archs "$bundle/Contents/MacOS/Stash" | wc -w | tr -d ' ') == "${#archs[@]}" ]] || fail 'Unexpected architectures'
}

case "$action" in
    preflight) echo "Pinned preview certificate SHA-256 $fp" ;;
    sign)
        [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REF:-} == refs/heads/main && ${GITHUB_REPOSITORY:-} == hedeqiang/stash ]] || fail 'Signing requires the main branch of the release repository.'
        [[ -n ${PREVIEW_P12_B64:-} && -n ${PREVIEW_P12_PASSWORD:-} ]] || fail 'Configure both preview signing secrets.'
        umask 077
        printf '%s' "$PREVIEW_P12_B64" | base64 -D > "$scratch/preview.p12"
        unset PREVIEW_P12_B64
        password=$(openssl rand -hex 32)
        echo 'Creating an isolated keychain for the hosted runner'
        [[ ${RUNNER_ENVIRONMENT:-} == github-hosted ]] || fail 'Use an ephemeral GitHub-hosted Mac.'
        security create-keychain -p "$password" "$chain"
        security list-keychains -d user -s "$chain"
        security set-keychain-settings -lut 1200 "$chain"
        security unlock-keychain -p "$password" "$chain"
        echo 'Importing encrypted preview identity'
        security import "$scratch/preview.p12" -k "$chain" -f pkcs12 -P "$PREVIEW_P12_PASSWORD" -T /usr/bin/codesign
        unset PREVIEW_P12_PASSWORD
        rm "$scratch/preview.p12"
        echo 'Granting signing tools access to the imported key'
        security set-key-partition-list -S apple-tool:,apple:,codesign: -k "$password" "$chain" >/dev/null
        unset password
        # codesign accepts an identity by its SHA-1 selector. The complete DER file is compared after signing.
        identity=$(shasum -a 1 "$scratch/pin.der" | cut -d ' ' -f 1 | tr 'a-f' 'A-F')
        umask 022
        echo 'Checking public certificate identity against the checked-in pin'
        security find-identity -p codesigning "$chain" | grep -F "$identity" || fail 'Preview key or certificate not found in signing keychain.'
        echo 'Applying preview signature'
        # Only this signing path opts into the preview feed. Seal the exact tag
        # in the bundle without changing the numeric macOS build fields.
        printf '%s\n' "$version" > "$app/Contents/Resources/PreviewVersion.txt"
        codesign --force --options runtime --timestamp=none --sign "$identity" \
            --preserve-metadata=entitlements "$app"
        verify "$app"
        codesign -d --entitlements - --xml "$app" > "$scratch/rights.plist"
        for right in camera audio-input; do
            test "$(/usr/libexec/PlistBuddy -c "Print :com.apple.security.device.$right" "$scratch/rights.plist")" = true
        done
        ditto -c -k --keepParent "$app" "dist/$archive"
        (cd dist && shasum -a 256 "$archive" > SHA256SUMS)
        Scripts/release.sh cask "$tag" "$(cut -d ' ' -f 1 dist/SHA256SUMS)" > dist/stash.rb
        for image in "${images[@]}"; do
            Scripts/dmg.sh "$app" "${image#*:}" "dist/${image%%:*}" "$identity"
        done
        (cd dist && shasum -a 256 "${images[@]%%:*}" > SHA256SUMS-dmg)
        ;;
    verify)
        expected=$(shasum -a 256 "dist/$archive" | cut -d ' ' -f 1)
        [[ $(cat dist/SHA256SUMS) == "$expected  $archive" ]] || fail 'Archive checksum mismatch.'
        # beta.1 shipped before Homebrew deprecated the equivalent string form.
        sed 's/^  depends_on macos: ">= :sequoia"$/  depends_on macos: :sequoia/' dist/stash.rb > "$scratch/checked.rb"
        Scripts/release.sh cask "$tag" "$expected" | cmp - "$scratch/checked.rb"
        ruby -c dist/stash.rb
        ditto -x -k "dist/$archive" "$scratch/unpacked"
        verify "$scratch/unpacked/Stash.app"
        (cd dist && shasum -a 256 -c SHA256SUMS-dmg)
        [[ $(wc -l < dist/SHA256SUMS-dmg | tr -d ' ') == "${#images[@]}" ]] || fail 'Unexpected disk image checksums.'
        for image in "${images[@]}"; do
            mount="$scratch/${image#*:}"
            mkdir -p "$mount"
            hdiutil attach "dist/${image%%:*}" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
            verify "$mount/Stash.app" "${image#*:}"
            hdiutil detach "$mount" -quiet
        done
        echo "Verified archive, disk images and preview signing certificate SHA-256 $fp"
        ;;
    *) fail 'Usage: Scripts/preview-release.sh {preflight|sign|verify} vX.Y.Z-beta.N' ;;
esac
