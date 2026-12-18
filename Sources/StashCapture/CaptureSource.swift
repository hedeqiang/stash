import AppKit
import ScreenCaptureKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static var atMouse: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }
}

/// Selection, ScreenCaptureKit and CGImage crops use the display's top left as (0,0).
/// Only convert to AppKit's bottom-left screen space when positioning controls.
struct CaptureSource {
    static let missingScreen = CaptureFailure("The screen is no longer available.", "未找到可用的显示器。")
    let display: SCDisplay
    var window: SCWindow?
    var selection: CGRect?

    var area: CGRect {
        selection ?? CGRect(origin: .zero, size: display.frame.size)
    }

    @MainActor var screen: NSScreen? { NSScreen.screens.first { $0.displayID == display.displayID } }

    @MainActor var controlPosition: NSPoint {
        guard let screen else { return NSEvent.mouseLocation }
        let rect = window?.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) ?? area
        return NSPoint(x: screen.frame.minX + rect.midX, y: screen.frame.maxY - rect.maxY)
    }

    /// The captured region in AppKit screen coordinates, for placing controls beside it.
    @MainActor var screenArea: CGRect? {
        guard let screen else { return nil }
        let rect = window?.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY) ?? area
        return CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY,
                      width: rect.width, height: rect.height)
    }

    func filter(excluding apps: [SCRunningApplication] = []) -> SCContentFilter {
        if let window { return SCContentFilter(desktopIndependentWindow: window) }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
    }

    func configuration(_ filter: SCContentFilter, cursor: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let size = window?.frame.size ?? area.size
        config.width = max(1, Int((size.width * scale).rounded()))
        config.height = max(1, Int((size.height * scale).rounded()))
        config.showsCursor = cursor
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.shouldBeOpaque = window == nil
        if window == nil { config.sourceRect = area }
        return config
    }

    func snapshot(cursor: Bool, shadow: Bool = false) async throws -> CGImage {
        let filter = filter()
        let config = configuration(filter, cursor: cursor)
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard shadow, window != nil else { return image }
        // Render padding separately so the window itself is never scaled down to fit the shadow.
        let scale = CGFloat(filter.pointPixelScale)
        let padding = Int(36 * scale)
        guard let context = CGContext(data: nil, width: image.width + 2 * padding,
                                      height: image.height + 2 * padding, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 22 * scale,
                          color: CGColor(gray: 0, alpha: 0.35))
        context.draw(image, in: CGRect(x: padding, y: padding, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }
}

struct CaptureChoice {
    let mode: CaptureMode
    let source: CaptureSource
    let frozen: CGImage?
    let cursor: Bool
    let shadow: Bool
    let delay: Int
}
