import AppKit

extension Demo {
    // Frame numbers at 30 fps. The sound mix uses these same events.
    static let typing = [46, 52, 58, 66, 71, 77]
    static let clicks = [38, 108, 113, 195, 296, 382, 485, 529, 560, 634]
    static let keys = [(21, "剪贴板", "⇧⌘V"), (229, "划词翻译", "⌥D"), (348, "区域截图", "⇧⌘4"),
                       (438, "截取", "↩"), (613, "箭头", "A"), (704, "保存到 Shelf", "⌘S"),
                       (744, "剪贴板", "⇧⌘V"), (789, "快速预览", "空格")]

    @MainActor final class Walkthrough {
        let folder: URL
        let points: [String: CGPoint]
        let logo: CGImage
        let cache = NSCache<NSString, CGImage>()
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let editor = CGRect(x: 44, y: 34, width: 1192, height: 652)
        var frame = 0

        init(_ folder: URL) throws {
            self.folder = folder
            let data = try Data(contentsOf: folder.appendingPathComponent("points.json"))
            points = try JSONDecoder().decode([String: CGPoint].self, from: data)
            guard let icon = NSImage(contentsOfFile: "Resources/Stash.icns"),
                  let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { throw DemoError.invalid("Missing app icon") }
            logo = cg
            cache.countLimit = 7
        }

        func asset(_ name: String) throws -> CGImage {
            if let image = cache.object(forKey: name as NSString) { return image }
            let url = folder.appendingPathComponent(name + ".png")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { throw DemoError.invalid("Missing frame \(name)") }
            cache.setObject(image, forKey: name as NSString)
            return image
        }

        func progress(_ start: Int, _ end: Int) -> CGFloat {
            min(1, max(0, CGFloat(frame - start) / CGFloat(end - start)))
        }

        func ease(_ start: Int, _ end: Int) -> CGFloat {
            let u = progress(start, end)
            return u * u * (3 - 2 * u)
        }

        func reveal(_ start: Int, _ end: Int) -> CGFloat {
            let t = progress(start, end) - 1
            return 1 + t * t * (2.3 * t + 1.3)
        }

        func morph(_ a: CGRect, _ b: CGRect, _ u: CGFloat) -> CGRect {
            CGRect(x: a.minX + (b.minX - a.minX) * u, y: a.minY + (b.minY - a.minY) * u,
                   width: a.width + (b.width - a.width) * u, height: a.height + (b.height - a.height) * u)
        }

        func panel(_ image: CGImage, _ rect: CGRect, _ g: CGContext, alpha: CGFloat = 1, radius: CGFloat = 12) {
            g.saveGState()
            g.setAlpha(alpha)
            g.setShadow(offset: CGSize(width: 0, height: -10), blur: 32, color: NSColor.black.withAlphaComponent(0.31).cgColor)
            fill(rect, radius, color(0x222426))
            g.setShadow(offset: .zero, blur: 0, color: nil)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
            paint(image, rect, g)
            g.restoreGState()
        }

        func camera(_ g: CGContext) {
            // Each move has a stationary anchor in the desktop, keeping edges inside the frame.
            func focus(_ amount: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                g.translateBy(x: -x * amount, y: -y * amount)
                g.scaleBy(x: 1 + amount, y: 1 + amount)
            }
            focus(0.84 * (ease(15, 59) - ease(107, 159)), 28, 565)
            focus(0.64 * (ease(164, 210) - ease(310, 348)), 1165, 485)
            focus(0.48 * (ease(438, 474) - ease(485, 512)), 1260, 695)
            focus(1.17 * (ease(534, 577) - ease(671, 708)), 628, 418)
            focus(0.45 * (ease(744, 774) - ease(786, 810)), 38, 575)
            focus(0.17 * ease(804, 862), 640, 365)
        }

        func draw(_ g: CGContext, frame: Int) throws {
            self.frame = frame
            try stamp(g) {
                g.scaleBy(x: 1.5, y: 1.5)
                g.saveGState()
                camera(g)
                try document(g)
                try capture(g)
                try annotate(g)
                try shelf(g)
                if (13..<840).contains(frame) { try cursor(g) }
                g.restoreGState()
                hud(g)
            }
        }

        func document(_ g: CGContext) throws {
            if (353..<438).contains(frame) { return }
            let desk = frame < 132 ? "Empty" : frame < 299 ? "Pasted" : "Desk"
            paint(try asset(desk), screen, g)
            if (114..<132).contains(frame) {
                let u = reveal(114, 132)
                let art = CGRect(x: 184, y: 160, width: 500, height: 400)
                let target = art.insetBy(dx: 48 * (1 - u), dy: 38.4 * (1 - u))
                g.saveGState()
                g.setAlpha(ease(114, 124))
                paint(try asset("Cover"), target, g)
                g.restoreGState()
            }
            if (195..<299).contains(frame) {
                let w = quoteWidth * ease(195, 220)
                fill(CGRect(x: 732, y: 338, width: w + 2, height: 26), 2, color(0x6891D4).withAlphaComponent(0.29))
            }
            if (229..<304).contains(frame) {
                let u = reveal(229, 243) - ease(297, 304)
                let card = CGRect(x: 626, y: 380, width: 562, height: 222)
                panel(try asset("TranslationReferenceZh"), card.insetBy(dx: (1-u)*12, dy: (1-u)*5)
                    .offsetBy(dx: 0, dy: (1-u)*15), g, alpha: min(1, u))
            }
            if (299..<332).contains(frame) {
                let opacity = 1 - ease(305, 332)
                fill(CGRect(x: 730, y: 337, width: 231, height: 31), 4, color(0x87AD8D).withAlphaComponent(0.2 * opacity))
            }
        }

        func capture(_ g: CGContext) throws {
            if (348..<438).contains(frame) {
                let name = frame < 382 ? "Picker" : "Crop\(min(36, frame - 382))"
                g.saveGState()
                g.setAlpha(ease(348, 353))
                paint(try asset(name), screen, g)
                g.restoreGState()
            }
            if (438..<451).contains(frame) {
                fill(screen, 0, NSColor.white.withAlphaComponent((1 - ease(438, 451)) * 0.54))
            }
            if (440..<492).contains(frame) {
                let u = reveal(440, 459) - ease(486, 492)
                let r = CGRect(x: 950, y: 475 + 110 * (1-u), width: 300, height: 220)
                panel(try asset("Quick"), r, g, alpha: min(u, 1))
            }
        }

        func annotate(_ g: CGContext) throws {
            guard frame >= 486 else { return }
            let u = reveal(486, 509)
            let rect = morph(CGRect(x: 937, y: 476, width: 275, height: 150), editor, u)
            let name: String
            switch frame {
            case ..<529: name = "Editor"
            case ..<560: name = "Rectangle"
            case ..<613: name = "Box\(min(27, frame - 560))"
            case ..<634: name = "Arrow"
            case ..<667: name = "Line\(min(24, frame - 634))"
            case ..<704: name = "Edited"
            case ..<755: name = "Saved"
            default: name = "Edited"
            }
            panel(try asset(name), rect, g, alpha: ease(486, 493))
        }

        func shelf(_ g: CGContext) throws {
            guard frame < 128 || frame >= 744 else { return }
            let done = frame >= 744
            let u = done ? reveal(744, 762) : 1 - ease(114, 128)
            let y = 720 - 352 * u
            let index = typing.filter { frame >= $0 }.count
            let shade = done ? ease(744, 762) : 1 - ease(108, 121)
            fill(screen, 0, color(0x15201F).withAlphaComponent(shade * 0.44))
            if frame < 40 {
                let dock = ease(4, 31)
                if frame < 28 {
                    g.saveGState()
                    g.setAlpha(1 - ease(12, 28))
                    let r = screen.insetBy(dx: -24 * dock, dy: -13.5 * dock)
                    paint(try asset("Landscape"), r, g)
                    g.restoreGState()
                    g.saveGState()
                    g.setAlpha(1 - ease(9, 22))
                    g.translateBy(x: 0, y: -48 * dock)
                    paint(logo, CGRect(x: 73, y: 66, width: 122, height: 122), g)
                    text("Stash", 206, 67, 96, .semibold, color(0x20332E))
                    text("剪贴板    /    截图标注    /    划词翻译", 91, 205, 24, .medium, color(0x3C5049))
                    g.restoreGState()
                }
                // The first frame is the poster. Slide this live panel into its dock
                // before switching to the full width view outside the zoomed viewport.
                let r = CGRect(x: 82 * (1 - dock), y: 287 + 81 * dock, width: 1116, height: 352)
                panel(try asset("Opening"), r, g, radius: 19 * (1 - dock))
                return
            }
            let name = done ? "ShelfDone" : "Shelf\(index)"
            panel(try asset(name), CGRect(x: 0, y: y, width: 1280, height: 352), g, radius: 0)
            if (40..<105).contains(frame) {
                let s = String("Alpine".prefix(index))
                let width = (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
                if frame < 83 || frame >= 96 {
                    fill(CGRect(x: 99 + width, y: y + 24, width: 1, height: 16), 0, color(0xBFDDCA))
                }
            }
            if frame >= 789 {
                let v = reveal(789, 811)
                let origin = CGRect(x: 36, y: 476, width: 180, height: 126)
                let dest = CGRect(x: 240, y: 80, width: 800, height: 560)
                fill(screen, 0, NSColor.black.withAlphaComponent(0.46 * v))
                panel(try asset("Preview"), morph(origin, dest, v), g, alpha: ease(789, 795))
            }
        }

        func pointer(_ frame: Int) throws -> CGPoint {
            func recorded(_ name: String, _ index: Int) throws -> CGPoint {
                guard let p = points[name + String(index)] else { throw DemoError.invalid("Missing pointer sample") }
                return name == "Crop" ? p : CGPoint(x: editor.minX + p.x, y: editor.minY + p.y)
            }
            if (382...418).contains(frame) { return try recorded("Crop", frame - 382) }
            if (560...587).contains(frame) { return try recorded("Box", frame - 560) }
            if (634...658).contains(frame) { return try recorded("Line", frame - 634) }

            var p = CGPoint(x: 422, y: 485)
            func travel(_ start: Int, _ end: Int, _ to: CGPoint, bend: CGFloat = 0) {
                guard frame >= start else { return }
                let t = min(1, CGFloat(frame - start) / CGFloat(end - start))
                let u = t * t * (3 - 2 * t)
                p = CGPoint(x: p.x + (to.x - p.x) * u, y: p.y + (to.y - p.y) * u + bend * 4*u*(1-u))
            }
            travel(13, 35, CGPoint(x: 148, y: 400), bend: -25)
            travel(48, 66, CGPoint(x: 213, y: 428), bend: -2)
            travel(78, 105, CGPoint(x: 141, y: 553), bend: 15)
            travel(127, 158, CGPoint(x: 503, y: 446), bend: 18)
            travel(160, 191, CGPoint(x: 733, y: 350), bend: -22)
            travel(195, 220, CGPoint(x: 733 + quoteWidth, y: 350))
            travel(239, 262, CGPoint(x: 1001, y: 502), bend: -14)
            travel(264, 291, CGPoint(x: 1111, y: 580), bend: 10)
            travel(307, 341, CGPoint(x: 946, y: 411), bend: 22)
            travel(349, 380, try recorded("Crop", 0), bend: -59)
            travel(418, 419, try recorded("Crop", 36))
            travel(444, 464, CGPoint(x: 1135, y: 611))
            travel(464, 482, CGPoint(x: 1077, y: 646), bend: -4)
            travel(493, 526, CGPoint(x: 109, y: 111), bend: -90)
            travel(533, 558, try recorded("Box", 0), bend: -30)
            travel(587, 588, try recorded("Box", 27))
            travel(592, 608, CGPoint(x: 786, y: 451))
            travel(615, 632, try recorded("Line", 0), bend: 4)
            travel(658, 659, try recorded("Line", 24))
            travel(661, 692, CGPoint(x: 831, y: 505), bend: 18)
            travel(744, 782, CGPoint(x: 117, y: 535), bend: -45)
            travel(800, 839, CGPoint(x: 174, y: 615))
            return p
        }

        func cursor(_ g: CGContext) throws {
            let p = try pointer(frame)
            let press = clicks.last(where: { $0 <= frame }) ?? -100
            let delta = frame - press
            if delta < 13 {
                let center = try pointer(press)
                let u = CGFloat(delta) / 13
                let r = 7 + 23 * u
                let ring = NSBezierPath(ovalIn: CGRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r))
                ring.lineWidth = 2
                color(0x95B7A3).withAlphaComponent(0.7 * (1-u)).setStroke()
                ring.stroke()
                color(0xADCDB7).withAlphaComponent(0.28 * (1-u)).setFill()
                ring.fill()
            }
            g.saveGState()
            g.setAlpha(ease(13, 18) - ease(807, 839))
            g.translateBy(x: p.x, y: p.y)
            let scale: CGFloat = delta < 3 ? 0.87 : 1
            g.scaleBy(x: scale, y: scale)
            let cross = (349...418).contains(frame) || (550...587).contains(frame) || (614...658).contains(frame)
            let beam = (32...45).contains(frame) || (186...229).contains(frame)
            let path = NSBezierPath()
            if cross || beam {
                path.move(to: CGPoint(x: 0, y: -10))
                path.line(to: CGPoint(x: 0, y: 10))
                for y: CGFloat in (beam ? [-10, 10] : [0]) {
                    path.move(to: CGPoint(x: beam ? -3 : -10, y: y))
                    path.line(to: CGPoint(x: beam ? 3 : 10, y: y))
                }
                NSColor.white.setStroke()
                path.lineWidth = 3
                path.stroke()
                NSColor.black.setStroke()
                path.lineWidth = 1.4
                path.stroke()
            } else {
                path.move(to: .zero)
                for (x, y) in [(0, 21), (5, 16), (9, 25), (13, 23), (9, 15), (16, 15)] {
                    path.line(to: CGPoint(x: x, y: y))
                }
                path.close()
                path.lineJoinStyle = .round
                path.lineWidth = 3
                NSColor.white.setStroke()
                g.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.38).cgColor)
                path.stroke()
                color(0x181D1C).setFill()
                path.fill()
            }
            g.restoreGState()
        }

        func hud(_ g: CGContext) {
            for (at, label, key) in keys where (at..<(at+39)).contains(frame) {
                let v = reveal(at, at+10) - ease(at+30, at+39)
                let y = (at == 348 ? 116.0 : 34.0) - (1-v)*15
                let w = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium)]).width
                let k = (key as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold)]).width + 22
                let x = 640 - (w + k + 74)/2
                g.saveGState()
                g.setAlpha(min(1, v))
                g.translateBy(x: 640, y: y)
                g.scaleBy(x: 1.13, y: 1.13)
                g.translateBy(x: -640, y: -y)
                g.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: NSColor.black.withAlphaComponent(0.22).cgColor)
                fill(CGRect(x: x, y: y, width: w+k+74, height: 48), 15, color(0x212625))
                g.setShadow(offset: .zero, blur: 0, color: nil)
                paint(logo, CGRect(x: x+8, y: y+8, width: 32, height: 32), g)
                text(label, x+46, y+13, 16, .medium, .white)
                fill(CGRect(x: x+w+63, y: y+9, width: k, height: 30), 8, color(0x39423F))
                text(key, x+w+63+k/2, y+13, 17, .semibold, color(0xCDDFD2), centered: true)
                g.restoreGState()
            }
            if frame >= 838 {
                let v = ease(838, 865)
                fill(screen, 0, color(0x182522).withAlphaComponent(v))
                let u = reveal(841, 870)
                g.setAlpha(min(u,1))
                let h = 88 * (0.77 + 0.23 * u)
                let center = 640 - 82 * ease(852, 873)
                paint(logo, CGRect(x: center-h/2, y: 360-h/2 + 28 * (1-u), width: h, height: h), g)
                g.setAlpha(ease(855, 877))
                text("Stash", 611, 327 + 10 * (1 - ease(855, 877)), 54, .semibold, .white)
            }
        }
    }
}
