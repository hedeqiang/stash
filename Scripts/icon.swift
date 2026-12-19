// Rebuild the Dock icon, Shelf badge and menu bar template with swift Scripts/icon.swift.
import AppKit
import ImageIO
import UniformTypeIdentifiers

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
// Graphite tile, warm off-white frame and one muted clay dot: quiet next to other Dock icons.
private let graphite = color(0x2B2D32)
private let paper = color(0xECE8E1)
private let clay = color(0xC07A5C)
private func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let components = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 } + [alpha]
    return CGColor(colorSpace: sRGB, components: components)!
}

private func gradient(
    _ context: CGContext, _ shape: CGPath, _ stops: [(CGFloat, CGColor)],
    from: CGPoint, to: CGPoint
) {
    context.saveGState()
    context.addPath(shape)
    context.clip(using: .evenOdd)
    let gradient = CGGradient(
        colorsSpace: sRGB, colors: stops.map { $0.1 } as CFArray, locations: stops.map { $0.0 })!
    context.drawLinearGradient(
        gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

private func roundRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private func centeredSquare(_ size: CGFloat, _ r: CGFloat) -> CGPath {
    roundRect(CGRect(x: -size / 2, y: -size / 2, width: size, height: size), r)
}

// Four continuous corners. The first Bézier joins the straight run tangentially.
private func tilePath(_ size: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let d = size / 2
    path.move(to: CGPoint(x: 0, y: -d))
    for i in 0..<4 {
        let t = CGAffineTransform(rotationAngle: .pi * CGFloat(i) / 2)
        func xy(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * d, y: y * d).applying(t) }
        path.addLine(to: xy(0.32, -1))
        path.addCurve(to: xy(0.79, -0.945), control1: xy(0.535, -1), control2: xy(0.68, -1))
        path.addCurve(to: xy(0.945, -0.79), control1: xy(0.857, -0.9115), control2: xy(0.9115, -0.857))
        path.addCurve(to: xy(1, -0.32), control1: xy(1, -0.68), control2: xy(1, -0.535))
        path.addLine(to: xy(1, 0))
    }
    path.closeSubpath()
    return path
}

private func paintBase(_ g: CGContext, side: CGFloat, detail: Bool) {
    let tile = tilePath(side)
    let d = side / 2
    g.saveGState()
    g.setShadow(
        offset: CGSize(width: 0, height: -side * 0.018), blur: side * 0.032, color: color(0x000000, 0.3))
    g.setFillColor(graphite)
    g.addPath(tile)
    g.fillPath()
    g.restoreGState()
    gradient(
        g, tile, [(0, color(0x393B41)), (0.5, color(0x2E3035)), (1, color(0x24262A))],
        from: .init(x: -d * 0.17, y: -d), to: .init(x: d * 0.17, y: d))
    if detail {
        let edge = tile.copy(
            strokingWithWidth: side * 0.009, lineCap: .round, lineJoin: .round, miterLimit: 1)
        g.saveGState()
        g.addPath(tile)
        g.clip()
        gradient(
            g, edge,
            [
                (0, color(0xFFFFFF, 0.22)), (0.26, color(0xFFFFFF, 0.06)), (0.8, color(0x000000, 0.04)),
                (1, color(0x000000, 0.35)),
            ],
            from: .init(x: 0, y: -d), to: .init(x: 0, y: d))
        g.restoreGState()
    }
}

// Centered, in screen coordinates. Keep the aperture open even at 16 pixels.
private func focus(_ size: CGFloat, _ weight: CGFloat, _ centre: CGFloat) -> CGPath {
    let line = CGMutablePath()
    let mid = size * 0.5 - weight * 0.5
    let rad = size * 0.123
    let end = centre == 0 ? size * 0.1875 : size * 0.171
    for i in 0..<4 {
        let t = CGAffineTransform(rotationAngle: .pi * CGFloat(i) / 2)
        line.move(to: CGPoint(x: end, y: -mid), transform: t)
        line.addLine(to: CGPoint(x: mid - rad, y: -mid), transform: t)
        line.addArc(
            tangent1End: .init(x: mid, y: -mid), tangent2End: .init(x: mid, y: -end), radius: rad,
            transform: t)
        line.addLine(to: CGPoint(x: mid, y: -end), transform: t)
    }
    let shape = CGMutablePath()
    shape.addPath(line.copy(strokingWithWidth: weight, lineCap: .round, lineJoin: .round, miterLimit: 1))
    if centre > 0 {
        shape.addPath(centeredSquare(centre, centre * 0.212))
        shape.addPath(centeredSquare(centre - weight * 2, centre * 0.052))
    }
    return shape
}

private func paintDock(_ g: CGContext, pixels: Int) {
    let side = CGFloat(pixels)
    g.translateBy(x: side / 2, y: side / 2)
    g.scaleBy(x: 1, y: -1)
    // Snap the frame and aperture to whole pixels at the two smallest sizes.
    // The dot's radius lands on whole pixels at 16 and 32 so its edge stays crisp.
    let glyph: CGPath
    let dot: CGFloat
    switch pixels {
    case 16:
        paintBase(g, side: 14, detail: false)
        glyph = focus(10, 1, 0)
        dot = 2
    case 32:
        paintBase(g, side: 26, detail: false)
        glyph = focus(18, 2, 0)
        dot = 3
    default:
        paintBase(g, side: side * 824 / 1024, detail: true)
        glyph = focus(side * 544 / 1024, side * 60 / 1024, 0)
        dot = side * 62 / 1024
    }
    g.saveGState()
    if pixels >= 64 {
        g.setShadow(offset: CGSize(width: 0, height: -side * 0.006), blur: side * 0.01, color: color(0x000000, 0.35))
    }
    g.setFillColor(paper)
    g.addPath(glyph)
    g.fillPath()
    g.setFillColor(clay)
    g.fillEllipse(in: CGRect(x: -dot, y: -dot, width: dot * 2, height: dot * 2))
    g.restoreGState()
}

private func writeDock(_ url: URL) throws {
    let fm = FileManager.default
    let dir = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".iconset")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let pixels = points * scale
            let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x" : "") + ".png"
            let target = dir.appendingPathComponent(name)
            let g = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            paintDock(g, pixels: pixels)
            let destination = CGImageDestinationCreateWithURL(
                target as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, g.makeImage()!, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: target])
            }
        }
    }
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    command.arguments = ["-c", "icns", "-o", url.path, dir.path]
    try command.run()
    command.waitUntilExit()
    guard command.terminationStatus == 0 else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
    }
}

private func writeVector(_ url: URL, side: CGFloat, draw: (CGContext) -> Void) throws {
    var bounds = CGRect(x: 0, y: 0, width: side, height: side)
    guard let pdf = CGContext(url as CFURL, mediaBox: &bounds, nil) else {
        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url])
    }
    pdf.beginPDFPage(nil)
    pdf.translateBy(x: side / 2, y: side / 2)
    pdf.scaleBy(x: 1, y: -1)
    draw(pdf)
    pdf.endPDFPage()
    pdf.closePDF()
}

let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
try writeDock(resources.appendingPathComponent("Stash.icns"))

try writeVector(resources.appendingPathComponent("StashBadge.pdf"), side: 30) { g in
    g.setFillColor(graphite)
    g.addPath(centeredSquare(30, 8))
    g.fillPath()
    // A faint rim keeps the tile visible on the dark Shelf.
    g.setStrokeColor(color(0xFFFFFF, 0.14))
    g.setLineWidth(1)
    g.addPath(centeredSquare(29, 7.5))
    g.strokePath()
    g.setFillColor(paper)
    g.addPath(focus(15, 1.6, 0))
    g.fillPath()
    g.setFillColor(clay)
    g.fillEllipse(in: CGRect(x: -2.1, y: -2.1, width: 4.2, height: 4.2))
}

// The status item uses the open frame, tinted by AppKit via NSImage.isTemplate.
try writeVector(resources.appendingPathComponent("StashStatusTemplate.pdf"), side: 20) { g in
    g.setFillColor(color(0x000000))
    g.addPath(focus(16, 2, 0))
    g.fillPath()
}
