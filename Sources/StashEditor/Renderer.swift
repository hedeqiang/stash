import AppKit

/// Screen preview, shelf save, copy and file export use the same drawing path.
struct Renderer {
    let original: CGImage
    let markup: Markup
    let composition: Composition

    init(_ original: CGImage, _ markup: Markup) {
        self.original = original
        self.markup = markup
        composition = Composition(imageSize: original.pixelSize, markup: markup)
    }

    func render(scale: Int = 1) throws -> CGImage {
        let size = composition.size
        guard (1...2).contains(scale), size.width * size.height * CGFloat(scale * scale) <= 100_000_000
        else { throw ImageError.tooLarge }
        let w = Int(size.width) * scale, h = Int(size.height) * scale
        guard let context = Self.surface(w, h) else { throw ImageError.failed }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(in: context)
        guard let image = context.makeImage() else { throw ImageError.failed }
        return image
    }

    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let back = markup.backdrop
        if let paper = back.paper {
            context.setFillColor(paper.color.cgColor)
            context.fill(CGRect(origin: .zero, size: composition.size))
        }
        context.translateBy(x: composition.inset.x, y: composition.inset.y)
        let crop = composition.crop
        let radius = min(back.radius, crop.width / 2, crop.height / 2)
        let shape = CGPath(roundedRect: crop, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if back.shadow != .none {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -8),
                              blur: back.shadow == .soft ? 24 : 1, color: CGColor(gray: 0, alpha: 0.28))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(shape)
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(shape)
        context.clip()
        drawImage(original, in: CGRect(origin: .zero, size: original.pixelSize), context: context)
        // Automatic detection runs on the source pixels. Keep its blur below handwritten
        // labels and manual opaque redactions, even when detection was the last action.
        for automatic in [true, false] {
            for layer in markup.layers where layer.visible && layer.tool != .crop
                    && (layer.automatic == true) == automatic {
                context.saveGState()
                drawLayer(layer, in: context)
                context.restoreGState()
            }
        }
    }

    private static func surface(_ w: Int, _ h: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func drawLayer(_ layer: Layer, in c: CGContext) {
        guard let a = layer.points.first, let b = layer.points.last else { return }
        let box = layer.box, color = layer.ink.color.cgColor
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setStrokeColor(color)
        c.setFillColor(color)
        c.setLineWidth(layer.width)
        switch layer.tool {
        case .select, .crop: break
        case .rectangle:
            let r = min(6, box.height / 2, box.width / 2)
            c.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
            c.strokePath()
        case .ellipse:
            c.strokeEllipse(in: box)
        case .arrow:
            let tangent = layer.points.count == 3 ? layer.points[1] : a
            let angle = atan2(b.y - tangent.y, b.x - tangent.x)
            let length = min(hypot(b.x - a.x, b.y - a.y) * 0.55, 10 + 3 * layer.width)
            c.move(to: a)
            if layer.points.count == 3 { c.addQuadCurve(to: b, control: tangent) }
            else { c.addLine(to: b) }
            for delta in [-0.5, 0.5] {
                c.move(to: b)
                c.addLine(to: CGPoint(x: b.x - cos(angle + delta) * length, y: b.y - sin(angle + delta) * length))
            }
            c.strokePath()
        case .pen, .highlight:
            if layer.tool == .highlight {
                c.setAlpha(0.42)
                c.setLineWidth(layer.width * 5)
                c.setLineCap(.square)
            }
            c.addLines(between: layer.points)
            c.strokePath()
        case .mosaic, .blur, .conceal:
            redact(layer, in: c)
        case .text, .counter:
            drawLabel(layer, in: c)
        }
    }

    private func drawLabel(_ layer: Layer, in c: CGContext) {
        let box = layer.box
        guard !box.isEmpty, !layer.label.isEmpty else { return }
        let numeric = layer.tool == .counter
        if numeric {
            c.setStrokeColor(CGColor(gray: 1, alpha: 1))
            c.setLineWidth(max(1, min(4, box.height / 12)))
            c.addEllipse(in: box)
            c.drawPath(using: .fillStroke)
        } else {
            let r = min(6, box.width / 2, box.height / 2)
            c.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
            c.fillPath()
        }
        let title = layer.label as NSString
        func attributes(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
            [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: layer.ink.contrasting]
        }
        let natural = title.size(withAttributes: attributes(24))
        let factor = min(box.height * (numeric ? 0.62 : 0.75) / max(1, natural.height),
                         box.width * (numeric ? 0.72 : 0.9) / max(1, natural.width))
        // System fonts adjust their tracking at small sizes. Measure again at the
        // intended point size so text keeps its padding after resizing the label.
        let pointSize = max(1, 24 * factor)
        let measured = title.size(withAttributes: attributes(pointSize))
        let fit = min(1, box.width * (numeric ? 0.72 : 0.87) / max(1, measured.width))
        let attrs = attributes(max(1, pointSize * fit))
        let size = title.size(withAttributes: attrs)
        c.clip(to: box)
        title.draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2),
                   withAttributes: attrs)
    }

    private func redact(_ layer: Layer, in c: CGContext) {
        let rect = layer.box.integral.intersection(CGRect(origin: .zero, size: original.pixelSize))
        guard !rect.isEmpty else { return }
        // Always cover the source, even if sampling fails. Flatten a coarse raster before
        // interpolation so a blur is not just a reversible effect over original pixels.
        c.setShouldAntialias(false)
        c.setFillColor(CGColor(gray: 0.08, alpha: 1))
        c.fill(rect)
        guard layer.tool != .conceal, let source = original.cropping(to: rect) else { return }
        let cell = max(8, Int(layer.width * 3))
        let w = max(1, source.width / cell), h = max(1, source.height / cell)
        guard let thumbnail = Self.surface(w, h) else { return }
        thumbnail.interpolationQuality = .high
        thumbnail.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let tile = thumbnail.makeImage() else { return }
        c.interpolationQuality = layer.tool == .mosaic ? .none : .high
        drawImage(tile, in: rect, context: c)
    }
}
