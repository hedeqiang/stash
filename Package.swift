// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Stash",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Stash", targets: ["Stash"])],
    targets: [
        .target(name: "StashEditor"),
        .testTarget(name: "StashEditorTests", dependencies: ["StashEditor"]),
        .target(name: "StashTranslation"),
        .testTarget(name: "StashTranslationTests", dependencies: ["StashTranslation"]),
        .target(name: "StashCapture"),
        .testTarget(name: "StashCaptureTests", dependencies: ["StashCapture"]),
        .target(name: "StashSync"),
        .testTarget(name: "StashSyncTests", dependencies: ["StashSync"]),
        .target(name: "StashShare", exclude: ["Worker"]),
        .testTarget(name: "StashShareTests", dependencies: ["StashShare"]),
        .executableTarget(name: "Stash", dependencies: ["StashCapture", "StashEditor", "StashTranslation", "StashShare", "StashSync"]),
        .testTarget(name: "StashTests", dependencies: ["Stash", "StashSync"]),
    ],
    swiftLanguageModes: [.v5]
)
