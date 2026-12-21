import AppKit

// One synthetic document goes from a blank cover to a translated, annotated proof.
// All coordinates are in points on a 1280 × 720 desktop, rendered at 2× for the crop.
extension Demo {
    static let quote = "In the morning, mist rises along the river."
    static let quoteFont = NSFont(name: "Georgia", size: 18) ?? .systemFont(ofSize: 18)
    static let quoteWidth = (quote as NSString).size(withAttributes: [.font: quoteFont]).width

    static func mountains(in bounds: CGRect, opening: Bool) {
        // Layer ridgelines at different elevations above the lake.
        let shades = [0xA5B3A7, 0x83998C, 0x59786E, 0x375B55, 0x203F3B]
        let peaks: [[CGFloat]] = opening ? [
            [286,267,292,280,245,284,235,221,174,207,162,135,167],
            [312,330,315,305,302,269,248,237,194,226,190,157,132],
            [356,343,366,316,351,302,288,240,257,234,196,220,178],
            [404,393,365,386,365,363,328,328,287,301,275,236,203],
            [503,461,438,451,474,438,407,420,372,332,368,304,261]
        ] : [
            [159,185,179,140,158,129,167,133,119,135,164,175,197],
            [216,195,184,160,189,177,202,181,143,172,148,170,164],
            [167,196,200,234,238,211,243,205,190,172,190,146,123],
            [199,204,230,249,256,274,282,263,262,239,219,196,189],
            [240,255,284,300,308,314,337,319,308,301,275,263,241]
        ]
        for (i, row) in peaks.enumerated() {
            let p = NSBezierPath()
            p.move(to: .init(x: 0, y: bounds.height))
            for n in 0...Int(bounds.width * 2) {
                let x = CGFloat(n) / 2
                let u = x / bounds.width * 12, j = min(Int(u), 11)
                var y = row[j] + (row[j+1] - row[j]) * (u - CGFloat(j))
                for f: CGFloat in [0.15, 0.37, 0.81, 1.95] {
                    y += sin(x * f + CGFloat(i * 7)) * (opening ? 0.6 : 0.5) / f
                }
                p.line(to: .init(x: x, y: y))
            }
            p.line(to: .init(x: bounds.width, y: bounds.height))
            color(shades[i]).setFill()
            p.fill()
        }
    }

    static func prepare(_ folder: URL) throws {
        func save(_ image: CGImage, _ name: String) throws {
            let bitmap = NSBitmapImageRep(cgImage: image)
            try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        let landscape = try raster(CGSize(width: 2560, height: 1440)) {
            let g = NSGraphicsContext.current!.cgContext
            g.scaleBy(x: 2, y: 2)
            let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
            NSGradient(colors: [color(0xC5D4CC), color(0xF4EBD8), color(0xDED4BC)])!
                .draw(in: bounds, angle: 76)
            color(0xC98567).setFill()
            NSBezierPath(ovalIn: CGRect(x: 913, y: 70, width: 168, height: 168)).fill()
            mountains(in: bounds, opening: true)
        }
        try save(landscape, "Landscape")
        let cover = try raster(CGSize(width: 1000, height: 800)) {
            let g = NSGraphicsContext.current!.cgContext
            g.scaleBy(x: 2, y: 2)
            let bounds = CGRect(x: 0, y: 0, width: 500, height: 400)
            NSGradient(starting: color(0xC2D0C8), ending: color(0xF7E4C8))!.draw(in: bounds, angle: 88)
            color(0xCD8566).setFill()
            NSBezierPath(ovalIn: CGRect(x: 330, y: 67, width: 97, height: 97)).fill()
            mountains(in: bounds, opening: false)
            let lake = NSBezierPath()
            lake.move(to: CGPoint(x: 188, y: 307))
            lake.curve(to: CGPoint(x: 11, y: 400), controlPoint1: CGPoint(x: 600, y: 318), controlPoint2: CGPoint(x: 15, y: 349))
            lake.line(to: CGPoint(x: 352, y: 400))
            lake.curve(to: CGPoint(x: 296, y: 307), controlPoint1: CGPoint(x: 216, y: 367), controlPoint2: CGPoint(x: 551, y: 323))
            color(0xC3CEBE).setFill()
            lake.fill()
            g.saveGState()
            lake.addClip()
            for i in 0..<115 {
                let x = CGFloat((i * 173) % 215) + 145
                let y = CGFloat((i * 97) % 86) + 311
                color(0xFFEDD2).withAlphaComponent(0.36).setFill()
                CGRect(x: x, y: y, width: CGFloat(i % 26 + 3), height: 0.7).fill()
            }
            g.restoreGState()
            text("F I E L D    N O T E S      /      0 1", 33, 32, 11, .semibold, ink)
            ("Alpine" as NSString).draw(at: CGPoint(x: 27, y: 42), withAttributes: [
                .font: NSFont(name: "Baskerville", size: 85) ?? quoteFont, .foregroundColor: ink, .kern: -2.5
            ])
        }
        try save(cover, "Cover")
        for name in ["Empty", "Pasted", "Desk"] {
            let image = try raster(CGSize(width: 2560, height: 1440)) {
                let g = NSGraphicsContext.current!.cgContext
                g.scaleBy(x: 2, y: 2)
                let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
                NSGradient(starting: color(0x899D93), ending: color(0x293F40))!.draw(in: screen, angle: 55)
                for i in 0..<56 {
                    let path = NSBezierPath()
                    let y = CGFloat(i * 19)
                    path.move(to: CGPoint(x: 0, y: y))
                    path.curve(to: CGPoint(x: 1280, y: y - 280), controlPoint1: CGPoint(x: 470, y: y + 360),
                               controlPoint2: CGPoint(x: 795, y: y - 530))
                    NSColor.white.withAlphaComponent(0.075).setStroke()
                    path.stroke()
                }
                let window = CGRect(x: 112, y: 52, width: 1056, height: 616)
                g.saveGState()
                g.setShadow(offset: CGSize(width: 0, height: -14), blur: 50, color: NSColor.black.withAlphaComponent(0.3).cgColor)
                fill(window, 16, color(0xE3E5E1))
                g.restoreGState()
                fill(CGRect(x: 112, y: 52, width: 1056, height: 52), 16, color(0xF6F7F4))
                fill(CGRect(x: 112, y: 81, width: 1056, height: 23), 0, color(0xF6F7F4))
                for (i, c) in [0xDA7768, 0xDFB461, 0x7CAE89].enumerated() {
                    fill(CGRect(x: 132 + i * 20, y: 72, width: 12, height: 12), 6, color(c))
                }
                for (i, icon) in ["sidebar.left", "textformat", "photo", "square.and.arrow.up", "ellipsis.circle"].enumerated() {
                    let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil)!
                        .withSymbolConfiguration(.init(pointSize: 16, weight: .regular).applying(.init(paletteColors: [secondary])))!
                    symbol.draw(in: CGRect(origin: CGPoint(x: [215, 992, 1036, 1090, 1128][i], y: 78 - symbol.size.height/2), size: symbol.size),
                                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                text("春季特刊  —  封面校样", 640, 68, 15, .medium, ink, centered: true)
                text("1   /   1", 640, 617, 13, .medium, secondary, centered: true)
                fill(CGRect(x: 160, y: 132, width: 960, height: 456), 1, color(0xFAF9F3))
                let art = CGRect(x: 184, y: 160, width: 500, height: 400)
                if name == "Empty" {
                    fill(art, 4, color(0xE9EDE7))
                    let outline = NSBezierPath(roundedRect: art, xRadius: 4, yRadius: 4)
                    outline.setLineDash([6, 5], count: 2, phase: 0)
                    color(0x91A69A).setStroke()
                    outline.stroke()
                    text("＋", art.midX, 281, 28, .regular, accent, centered: true)
                    text("粘贴封面", art.midX, 323, 17, .medium, accent, centered: true)
                } else {
                    paint(cover, art, g)
                }
                text("F I E L D    J O U R N A L      /     V O L .   0 1", 733, 188, 11, .semibold, accent)
                fill(CGRect(x: 733, y: 224, width: 332, height: 1), 0, color(0xC7D0C6))
                let title = NSFont(name: "Songti SC Bold", size: 47) ?? .systemFont(ofSize: 47, weight: .semibold)
                ("山谷手记" as NSString).draw(at: CGPoint(x: 731, y: 246), withAttributes: [
                    .font: title, .foregroundColor: ink, .kern: 4
                ])
                let translated = name == "Desk"
                let sentence = translated ? "清晨，薄雾沿着河流升起。" : quote
                (sentence as NSString).draw(at: CGPoint(x: 733, y: 340), withAttributes: [
                    .font: translated ? NSFont.systemFont(ofSize: 20) : quoteFont, .foregroundColor: secondary
                ])
                fill(CGRect(x: 733, y: 498, width: 30, height: 2), 0, accent)
                text("自然观察笔记     ·     春", 733, 515, 14, .medium, secondary)
            }
            try save(image, name)
        }
    }
}
