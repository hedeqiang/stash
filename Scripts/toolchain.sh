# Source from the repository root. Some upgraded CLT installations retain
# Swift 5 private interfaces alongside a Swift 6 PackageDescription library.
api=/Library/Developer/CommandLineTools/usr/lib/swift/pm/ManifestAPI
module="$api/PackageDescription.swiftmodule/$(uname -m)-apple-macos"
if [[ "$(xcode-select -p)" == /Library/Developer/CommandLineTools && -f "$module.private.swiftinterface" ]] &&
   grep -q 'struct SwiftVersion\|enum SwiftVersion' "$module.private.swiftinterface" &&
   grep -q 'swiftLanguageModes:' "$module.swiftinterface"; then
    export SWIFT_EXEC_MANIFEST="$PWD/Scripts/manifest-compiler.sh"
    mkdir -p .build/API/PackageDescription.swiftmodule
    cp "$module.swiftinterface" .build/API/PackageDescription.swiftmodule/
fi
