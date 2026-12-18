// Rebuild the application icon with: swift Scripts/icon.swift
import AppKit

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }

func paint() {
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -13)
    shadow.shadowBlurRadius = 25
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.set()
    NSColor.systemOrange.setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    let top = NSColor(srgbRed: 1, green: 0.52, blue: 0.23, alpha: 1)
    let bottom = NSColor(srgbRed: 0.82, green: 0.21, blue: 0.05, alpha: 1)
    NSGradient(starting: bottom, ending: top)?.draw(in: tile, angle: 75)
    NSColor.white.withAlphaComponent(0.25).setStroke()
    tile.lineWidth = 5
    tile.stroke()

    NSGraphicsContext.saveGraphicsState()
    shadow.shadowColor = NSColor(srgbRed: 0.48, green: 0.08, blue: 0, alpha: 0.38)
    shadow.shadowBlurRadius = 12
    shadow.shadowOffset = NSSize(width: 0, height: -7)
    shadow.set()
    NSColor.white.setStroke()
    for quarter in 0..<4 {
        var transform = AffineTransform()
        transform.translate(x: 512, y: 512)
        transform.rotate(byDegrees: CGFloat(quarter) * 90)
        let corner = NSBezierPath()
        corner.move(to: NSPoint(x: 118, y: 261))
        corner.line(to: NSPoint(x: 186, y: 261))
        corner.curve(to: NSPoint(x: 261, y: 186), controlPoint1: NSPoint(x: 231, y: 261), controlPoint2: NSPoint(x: 261, y: 231))
        corner.line(to: NSPoint(x: 261, y: 118))
        corner.transform(using: transform)
        corner.lineCapStyle = .round
        corner.lineWidth = 55
        corner.stroke()
    }
    for offset in [0, 1, 2] {
        let w = 252 + CGFloat(offset * 33)
        let y = 562 - CGFloat(offset * 94)
        let card = NSBezierPath(roundedRect: NSRect(x: 512 - w/2, y: y, width: w, height: 82), xRadius: 30, yRadius: 30)
        NSColor.white.withAlphaComponent(0.65 + CGFloat(offset) * 0.175).setFill()
        card.fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.cgContext.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
        paint()
        NSGraphicsContext.restoreGraphicsState()
        let file = "icon_\(size)x\(size)" + (scale == 1 ? "" : "@2x") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(file))
    }
}
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", "-o", "Resources/Stash.icns", dir.path]
try process.run()
process.waitUntilExit()
exit(process.terminationStatus)
