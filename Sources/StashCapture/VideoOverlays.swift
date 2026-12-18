import AVFoundation
import AppKit
import CoreImage

/// Holds just the current camera frame and a single shortcut badge. Both are composited into
/// video frames directly so window captures work without adding any windows to the desktop.
struct VideoOverlays {
    var camera: CVPixelBuffer?
    private var badge: CIImage?
    private var expires: CMTime = .zero

    mutating func shortcut(_ label: String, at time: CMTime) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
            .font: CTFontCreateWithName("Helvetica-Bold" as CFString, 34, nil),
            .foregroundColor: CGColor(gray: 1, alpha: 1)
        ]))
        let width = Int(ceil(CTLineGetTypographicBounds(line, nil, nil, nil))) + 48
        guard let canvas = CGContext(data: nil, width: width, height: 68, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        canvas.setFillColor(gray: 0.08, alpha: 0.88)
        canvas.addPath(CGPath(roundedRect: .init(x: 0, y: 0, width: width, height: 68),
                              cornerWidth: 15, cornerHeight: 15, transform: nil))
        canvas.fillPath()
        canvas.textPosition = .init(x: 24, y: 21)
        CTLineDraw(line, canvas)
        badge = canvas.makeImage().map { CIImage(cgImage: $0) }
        expires = time + CMTime(value: 13, timescale: 10)
    }

    var hasBadge: Bool { badge != nil }
    mutating func clearBadge() { badge = nil }

    mutating func render(frame: CVPixelBuffer, at time: CMTime) -> CIImage? {
        if time > expires { badge = nil }
        guard badge != nil || camera != nil else { return nil }
        var result = CIImage(cvPixelBuffer: frame)
        let size = result.extent.size
        let margin = min(size.width, size.height) * 0.04
        if let camera {
            let raw = CIImage(cvPixelBuffer: camera)
            let radius = min(size.width, size.height) * 0.12
            let factor = 2 * radius / min(raw.extent.width, raw.extent.height)
            let center = CGPoint(x: size.width - radius - margin, y: radius + margin)
            let transform = CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: -factor, y: factor)
                .translatedBy(x: -raw.extent.midX, y: -raw.extent.midY)
            let inset = raw.transformed(by: transform)
            if let mask = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(cgPoint: center), "inputRadius0": max(0, radius - 1),
                "inputRadius1": radius, "inputColor0": CIColor.white, "inputColor1": CIColor.black
            ])?.outputImage {
                result = inset.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: result
                ]).cropped(to: result.extent)
            }
        }
        if let badge {
            let factor = min(1.5, size.height / 900, size.width / (badge.extent.width + 20))
            let transform = CGAffineTransform(translationX: (size.width - badge.extent.width * factor) / 2, y: margin)
                .scaledBy(x: factor, y: factor)
            result = badge.transformed(by: transform).composited(over: result)
        }
        return result
    }

    /// Only modifier chords are rendered; regular typed characters are never retained.
    static func shortcutLabel(_ key: String, modifiers: NSEvent.ModifierFlags) -> String? {
        guard !modifiers.intersection([.command, .control, .option]).isEmpty,
              key.count == 1, key.unicodeScalars.allSatisfy({ !$0.properties.isDefaultIgnorableCodePoint }) else { return nil }
        var text = ""
        if modifiers.contains(.control) { text += "⌃ " }
        if modifiers.contains(.option) { text += "⌥ " }
        if modifiers.contains(.shift) { text += "⇧ " }
        if modifiers.contains(.command) { text += "⌘ " }
        switch key {
        case " ": return text + "Space"
        case "\r": return text + "↩"
        case "\t": return text + "⇥"
        case "\u{7f}": return text + "⌫"
        default:
            guard key.first?.isLetter == true || key.first?.isNumber == true || key.first?.isPunctuation == true else { return nil }
            return text + key.uppercased()
        }
    }
}
