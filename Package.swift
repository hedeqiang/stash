// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Stash",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Stash", targets: ["Stash"])],
    targets: [
        .target(name: "StashUI"),
        .target(name: "StashEditor", dependencies: ["StashUI"]),
        .testTarget(name: "StashEditorTests", dependencies: ["StashEditor"]),
        .target(name: "StashTranslation", dependencies: ["StashUI"]),
        .testTarget(name: "StashTranslationTests", dependencies: ["StashTranslation"]),
        .target(name: "StashCapture", dependencies: ["StashUI"]),
        .testTarget(name: "StashCaptureTests", dependencies: ["StashCapture"]),
        .target(name: "StashSync", dependencies: ["StashUI"]),
        .testTarget(name: "StashSyncTests", dependencies: ["StashSync"]),
        .target(name: "StashShare", dependencies: ["StashUI"], exclude: ["Worker"]),
        .testTarget(name: "StashShareTests", dependencies: ["StashShare"]),
        .executableTarget(name: "Stash", dependencies: ["StashUI", "StashCapture", "StashEditor", "StashTranslation", "StashShare", "StashSync"]),
        .testTarget(name: "StashTests", dependencies: ["Stash", "StashSync", "StashCapture", "StashEditor", "StashUI", "StashTranslation", "StashShare"]),
    ],
    swiftLanguageModes: [.v5]
)
