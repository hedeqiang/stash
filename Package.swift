// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Stash",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Stash", targets: ["Stash"])],
    targets: [
        .target(name: "StashEditor"),
        .testTarget(name: "StashEditorTests", dependencies: ["StashEditor"]),
        .executableTarget(name: "Stash", dependencies: []),
        .testTarget(name: "StashTests", dependencies: ["Stash"]),
    ],
    swiftLanguageModes: [.v5]
)
