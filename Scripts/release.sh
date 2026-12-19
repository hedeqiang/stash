#!/bin/bash
# Bash 3.2 compatible. Running without an explicit action never publishes.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { printf '%s\n' "$*" >&2; exit 1; }
usage() { fail "Usage: Scripts/release.sh {preflight|package|publish|cask} vX.Y.Z[-beta.1] [sha256]"; }
action=${1:-}
tag=${2:-}
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ ]] || usage
version=${tag#v}
repo="hedeqiang/stash"
app=dist/Stash.app
archive="Stash-$version.zip"

# Keep in step with .github/scripts/stash-cask.sh in hedeqiang/homebrew-tap, which renders the same cask.
render_cask() {
    [[ "$1" =~ ^[0-9a-f]{64}$ ]] || fail 'Expected a 64-digit lowercase SHA-256.'
    cat <<RUBY
cask "stash" do
  version "$version"
  sha256 "$1"

  url "https://github.com/$repo/releases/download/v#{version}/Stash-#{version}.zip"
  name "Stash"
  desc "Menu bar capture, clipboard history and translation"
  homepage "https://github.com/$repo"

  auto_updates true
  depends_on macos: :sequoia

  app "Stash.app"
end
RUBY
}

if [[ $action == cask ]]; then render_cask "${3:-}"; exit; fi
case "$action" in preflight|package|publish) ;; *) usage ;; esac

check_plist() {
    local plist=$1
    [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" == "${version%%-*}" ]] ||
        fail 'The release tag must match CFBundleShortVersionString.'
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == com.hedeqiang.stash ]] ||
        fail 'Unexpected bundle identifier.'
    [[ "$(plutil -extract CFBundleVersion raw -o - "$plist")" =~ ^[0-9]+$ ]] ||
        fail 'Set CFBundleVersion to an increasing numeric build.'
}

check_plist Resources/Info.plist
if [[ $action == preflight ]]; then echo "Validated $tag against Resources/Info.plist"; exit; fi
: "${TEAM_ID:?Set the 10-character Apple Developer Team ID.}"
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail 'Invalid Apple Developer Team ID.'
[[ "$(git rev-parse --verify "refs/tags/$tag^{commit}")" == "$(git rev-parse HEAD)" ]] ||
    fail 'The release requires a checkout of the existing tag.'
git diff --quiet HEAD -- || fail 'Tracked files differ from the release tag.'

# Keep certificates, provisioning data, and unpublished archives out of artifacts.
umask 077
temp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stash-release.XXXXXXXX")
keychain="$temp/signing.keychain-db"
original_keychains=()
cleanup() {
    if [[ -f "$keychain" ]]; then
        if (( ${#original_keychains[@]} > 0 )); then
            security list-keychains -d user -s "${original_keychains[@]}" || echo 'Could not restore keychain list.' >&2
        fi
        security delete-keychain "$keychain" || echo 'Could not unregister temporary keychain.' >&2
    fi
    rm -rf "$temp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

verify_app() {
    local bundle=$1
    check_plist "$bundle/Contents/Info.plist"
    for arch in arm64 x86_64; do lipo "$bundle/Contents/MacOS/Stash" -verify_arch "$arch"; done
    codesign --verify --deep --strict --verbose=2 "$bundle"
    codesign -dv --verbose=4 "$bundle" 2> "$temp/identity"
    grep -q '^Authority=Developer ID Application:' "$temp/identity" || fail 'Developer ID Application signature required.'
    grep -q "^TeamIdentifier=$TEAM_ID$" "$temp/identity" || fail 'Wrong signing team.'
    grep -q '^Timestamp=' "$temp/identity" || fail 'No trusted timestamp.'
    grep -q 'flags=.*runtime' "$temp/identity" || fail 'Hardened runtime missing.'
}

if [[ $action == package ]]; then
    : "${DEVELOPER_ID_P12_B64:?Missing Developer ID Application certificate and private key.}"
    : "${DEVELOPER_ID_P12_PASSWORD:?Missing PKCS#12 password.}"
    : "${NOTARY_API_KEY_B64:?Missing App Store Connect .p8 key.}"
    : "${NOTARY_KEY_ID:?Missing App Store Connect API key ID.}"
    : "${NOTARY_ISSUER:?Missing App Store Connect team issuer UUID.}"
    printf '%s' "$DEVELOPER_ID_P12_B64" | base64 -D > "$temp/identity.p12"
    printf '%s' "$NOTARY_API_KEY_B64" | base64 -D > "$temp/notary.p8"
    unset DEVELOPER_ID_P12_B64 NOTARY_API_KEY_B64 CLOUD_PROFILE
    if [[ -n ${CLOUD_PROFILE_B64:-} ]]; then
        export CLOUD_PROFILE="$temp/Stash.provisionprofile"
        printf '%s' "$CLOUD_PROFILE_B64" | base64 -D > "$CLOUD_PROFILE"
        unset CLOUD_PROFILE_B64
    fi

    security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//' > "$temp/keychains"
    while IFS= read -r entry; do
        if [[ -n $entry ]]; then original_keychains+=("$entry"); fi
    done < "$temp/keychains"
    password=$(openssl rand -hex 32)
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings -lut 7200 "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$temp/identity.p12" -k "$keychain" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign
    unset DEVELOPER_ID_P12_PASSWORD
    rm "$temp/identity.p12"
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    unset password
    security list-keychains -d user -s "$keychain"
    identity=$(security find-identity -v -p codesigning "$keychain" |
        awk -v team="($TEAM_ID)" '/"Developer ID Application:/ && index($0, team) { print $2 }')
    [[ "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || fail 'Supply exactly one valid Developer ID Application identity for this team.'

    # The distributed bundle must remain readable by other users.
    umask 022
    TEAM_ID="$TEAM_ID" UNIVERSAL=1 CONFIGURATION=release SIGN_IDENTITY="$identity" Scripts/build.sh
    verify_app "$app"
    if [[ -n ${CLOUD_PROFILE:-} ]]; then
        cmp "$CLOUD_PROFILE" "$app/Contents/embedded.provisionprofile"
        codesign -d --entitlements - --xml "$app" > "$temp/entitlements.plist"
        /usr/libexec/PlistBuddy -c 'Print :com.apple.developer.icloud-container-identifiers' "$temp/entitlements.plist" |
            grep -E '^[[:space:]]*iCloud\.com\.hedeqiang\.stash[[:space:]]*$' >/dev/null ||
            fail 'CloudKit container entitlement missing.'
    fi

    ditto -c -k --keepParent "$app" "$temp/submission.zip"
    xcrun notarytool submit "$temp/submission.zip" --key "$temp/notary.p8" --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER" --wait --timeout 35m --output-format json > "$temp/status.json"
    jq -r '"Submission \(.id) · \(.status)"' "$temp/status.json"
    jq -e '.status == "Accepted"' "$temp/status.json" >/dev/null || fail 'Notarization was not accepted.'
    xcrun stapler staple "$app"
    ditto -c -k --keepParent "$app" "$temp/$archive"
    mv "$temp/$archive" "dist/$archive"
    (cd dist && shasum -a 256 "$archive" > SHA256SUMS)
    render_cask "$(cut -d ' ' -f 1 dist/SHA256SUMS)" > dist/stash.rb
fi

# Verify the exact bytes users will download, including the stapled ticket.
checksum=$(shasum -a 256 "dist/$archive" | cut -d ' ' -f 1)
[[ "$(cat dist/SHA256SUMS)" == "$checksum  $archive" ]] || fail 'Archive checksum mismatch.'
render_cask "$checksum" | cmp - dist/stash.rb
ruby -c dist/stash.rb
ditto -x -k "dist/$archive" "$temp/extracted"
verify_app "$temp/extracted/Stash.app"
xcrun stapler validate "$temp/extracted/Stash.app"
spctl --assess --type execute --verbose "$temp/extracted/Stash.app"

if [[ $action == publish ]]; then
    : "${GH_TOKEN:?A release-scoped GitHub token is required.}"
    [[ "$(gh api "repos/$repo/commits/$tag" --jq .sha)" == "$(git rev-parse HEAD)" ]] ||
        fail 'The remote tag changed during verification.'
    options=(--repo "$repo" --title "Stash $version" --verify-tag --generate-notes)
    if [[ $version == *-* ]]; then options+=(--prerelease --latest=false); fi
    gh release create "$tag" "dist/$archive" dist/SHA256SUMS dist/stash.rb "${options[@]}"
fi
