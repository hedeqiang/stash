import SwiftUI

/// The status mark is a monochrome template. The Shelf badge retains the
/// central cutout and the tile color at both light and dark appearances.
@MainActor
enum StashBrand {
    private static func vector(_ name: String) -> NSImage? {
        if let file = Bundle.main.url(forResource: name, withExtension: "pdf") {
            return NSImage(contentsOf: file)
        }
        #if SWIFT_PACKAGE && (DEBUG || STASH_TESTING)
        // Only development and test builds may look outside the .app bundle.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return NSImage(contentsOf: root.appendingPathComponent("Resources/\(name).pdf"))
        #else
        return nil
        #endif
    }

    static let badge = vector("StashBadge")
    static let status: NSImage? = {
        let icon = vector("StashStatusTemplate")
            ?? NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Stash")
        icon?.isTemplate = true
        icon?.accessibilityDescription = "Stash"
        return icon
    }()
}

struct StashBadge: View {
    let size: CGFloat
    /// Name the badge only where it stands in for the visible "Stash" title.
    var label: String?
    var body: some View {
        Group {
            if let badge = StashBrand.badge {
                Image(nsImage: badge).resizable().interpolation(.high)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
            }
        }.frame(width: size, height: size)
            .accessibilityHidden(label == nil).accessibilityLabel(label ?? "")
            .accessibilityAddTraits(label == nil ? [] : .isImage)
    }
}
