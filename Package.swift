// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Stash",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Stash", targets: ["Stash"])],
    targets: [
        .executableTarget(name: "Stash", dependencies: []),
        .testTarget(name: "StashTests", dependencies: ["Stash"]),
    ],
    swiftLanguageModes: [.v5]
)
