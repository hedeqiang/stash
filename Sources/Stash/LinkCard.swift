import SwiftUI

enum LinkCardLayout: Equatable {
    case shelf, grid, detail, thumbnail, full
}

/// The enclosing card owns selection, dragging and opening. This view only
/// renders the local entry and the optional, already downloaded metadata.
struct LinkCard: View, Equatable {
    let item: Entry
    let metadata: LinkMetadata?
    let layout: LinkCardLayout
    let loading: Bool

    var body: some View {
        let page = LinkCardContent(item: item, metadata: metadata)
        GeometryReader { bounds in
            let size = bounds.size
            if layout == .thumbnail || size.height < 58 || size.width < 96 {
                thumbnail(page, size: size)
            } else if layout == .grid || size.height < 100 {
                VStack(spacing: 0) {
                    cover(page)
                    source(page).padding(.horizontal, 8).frame(height: 26)
                }
            } else {
                let large = layout == .full && size.height >= 285 && size.width >= 320
                let inset: CGFloat = large ? 18 : layout == .detail ? 10 : 8
                VStack(alignment: .leading, spacing: large ? 11 : 6) {
                    cover(page)
                        .clipShape(RoundedRectangle(cornerRadius: large ? 10 : 6))
                    if let title = page.title {
                        Text(verbatim: title)
                            .font(.system(size: large ? 22 : layout == .detail ? 14 : 13, weight: .semibold))
                            .lineLimit(size.height < 125 ? 1 : 2).lineSpacing(1)
                            .foregroundStyle(Ink.text)
                    }
                    if large, let summary = page.summary {
                        Text(verbatim: summary)
                            .font(.system(size: 14)).lineSpacing(3).lineLimit(size.height < 360 ? 2 : 4)
                            .foregroundStyle(Ink.muted)
                    }
                    source(page, expanded: large)
                }
                .multilineTextAlignment(.leading)
                .padding(inset)
            }
        }
        .background(Ink.fill)
        .clipShape(RoundedRectangle(cornerRadius: layout == .full ? 14 : 8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [page.title, page.host, layout == .full ? page.summary : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityValue(loading ? L("Loading preview", "正在加载预览") : "")
    }

    private func cover(_ page: LinkCardContent) -> some View {
        GeometryReader { bounds in
            if let image = page.image {
                let size = bounds.size
                let imageRatio = image.size.width / max(1, image.size.height)
                let ratio = size.width / max(1, size.height) / max(0.01, imageRatio)
                // Keep the whole preview readable when the image contains type.
                // A soft matte extends only its colors into the unused margins.
                ZStack {
                    if abs(ratio - 1) > 0.01, let matte = page.matte {
                        Image(decorative: matte, scale: 1).resizable().interpolation(.high)
                            .frame(width: size.width, height: size.height).opacity(0.40)
                    }
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .frame(width: size.width, height: size.height)
                }.background(Ink.center).clipped()
            } else {
                DomainCover(identity: page.identity)
            }
        }
        .layoutPriority(-1)
    }

    private func source(_ page: LinkCardContent, expanded: Bool = false) -> some View {
        HStack(spacing: expanded ? 8 : 6) {
            if loading {
                ProgressView().controlSize(.mini).tint(Ink.muted)
                    .frame(width: expanded ? 20 : 14).allowsHitTesting(false)
            } else {
                siteIcon(page, side: expanded ? 20 : 14)
            }
            Text(verbatim: page.host)
                .font(.system(size: expanded ? 14 : 11.5, weight: .medium))
                .foregroundStyle(Ink.rgb(0x9FBBFA))
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.92)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func siteIcon(_ page: LinkCardContent, side: CGFloat) -> some View {
        if let icon = page.icon {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                .frame(width: side, height: side)
                .background(page.iconNeedsContrast ? Color.white.opacity(0.93) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.2))
        } else {
            Text(verbatim: page.initial)
                .font(.system(size: side * 0.7, weight: .bold, design: .rounded))
                .foregroundStyle(Ink.center)
                .frame(width: side, height: side)
                .background(page.identity.tint, in: RoundedRectangle(cornerRadius: side * 0.25))
        }
    }

    @ViewBuilder private func thumbnail(_ page: LinkCardContent, size: CGSize) -> some View {
        if page.icon == nil, let image = page.image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                .frame(width: size.width, height: size.height).clipped()
        } else {
            ZStack {
                page.identity.base
                siteIcon(page, side: min(25, size.height * 0.6, size.width * 0.6))
            }
        }
    }
}

private struct LinkCardContent {
    let host: String
    let title: String?
    let summary: String?
    let image: NSImage?
    let icon: NSImage?
    let identity: DomainIdentity
    let initial: String

    // Dark transparent favicons disappear on a graphite background.
    var iconNeedsContrast: Bool {
        guard let icon = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 2,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        pixel.interpolationQuality = .high
        pixel.draw(icon, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let channels = pixel.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        return channels[1] < 250 && Int(channels[0]) * 2 < Int(channels[1])
    }

    // Downsample just the colors. Upscaling this tiny raster avoids a live
    // blur pass for every visible web card during scrolling or resizing.
    var matte: CGImage? {
        guard let artwork = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: 4, height: 3, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(artwork, in: CGRect(x: 0, y: 0, width: 4, height: 3))
        return context.makeImage()
    }

    init(item: Entry, metadata: LinkMetadata?) {
        let candidate = item.webURL?.host?.lowercased() ?? ""
        let invalid = CharacterSet(charactersIn: "@/?#\\%").union(.whitespacesAndNewlines).union(.controlCharacters)
        let raw = candidate.rangeOfCharacter(from: invalid) == nil ? candidate : ""
        let domain = raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
        host = domain.isEmpty ? L("Website", "网页") : domain
        identity = DomainIdentity(domain)
        initial = domain.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "W"
        let name = Entry.safeLabel(metadata?.title) ?? Entry.safeLabel(item.displayTitle)
        title = name?.lowercased() == domain || name?.lowercased() == raw ? nil : name
        let description = Entry.safeLabel(metadata?.summary)
        summary = description == title ? nil : description
        image = metadata?.image.flatMap(NSImage.init(data:))
        icon = metadata?.icon.flatMap(NSImage.init(data:))
    }
}

private struct DomainIdentity {
    let seed: UInt64
    let base: Color
    let tint: Color

    init(_ domain: String) {
        // Swift's hashValue is randomized per process. The same host should
        // retain its locally drawn cover after relaunch and on other Macs.
        let hash = domain.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        let colors = [
            (0x263A40, 0x93D7C3), (0x273653, 0xA1C4FB),
            (0x413047, 0xE4A8D0), (0x463539, 0xF9BC92),
            (0x352F53, 0xBCADEB), (0x273C4A, 0x98DBEA),
            (0x3D3934, 0xECCC8A), (0x2D3D3B, 0xB4D7AD)
        ]
        let pair = colors[Int(hash % UInt64(colors.count))]
        seed = hash
        base = Ink.rgb(pair.0)
        tint = Ink.rgb(pair.1)
    }

    func fraction(_ shift: Int) -> CGFloat {
        CGFloat((seed >> shift) & 0xFF) / 255
    }
}

/// A deterministic landscape, independent of URL path, tracking parameters,
/// clipboard content or user identity. All geometry is local to the cover.
private struct DomainCover: View {
    let identity: DomainIdentity

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            let light = identity.tint, dark = identity.base
            let x = w * (0.19 + 0.62 * identity.fraction(12))
            let y = h * (0.26 + 0.1 * identity.fraction(20))
            let r = min(h, w) * (0.10 + 0.07 * identity.fraction(28))
            let center = CGPoint(x: x, y: y)
            context.fill(Path(bounds), with: .color(dark))
            context.fill(Path(bounds), with: .radialGradient(
                Gradient(colors: [light.opacity(0.53), light.opacity(0.05)]),
                center: center, startRadius: 0, endRadius: w * 0.8))
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)),
                         with: .color(light))
            let angular = (identity.seed >> 9).isMultiple(of: 2)
            for layer in 0..<3 {
                let index = CGFloat(layer)
                let crest = identity.fraction(36 + layer * 8)
                let top = h * (0.31 + 0.16 * index)
                let peak = w * (0.1 + 0.8 * crest)
                var path = Path()
                path.move(to: CGPoint(x: 0, y: h))
                path.addLine(to: CGPoint(x: 0, y: top + 0.17 * h))
                if angular {
                    path.addLine(to: CGPoint(x: peak * 0.55, y: top + 0.1 * h))
                    path.addLine(to: CGPoint(x: peak, y: top))
                    path.addLine(to: CGPoint(x: w, y: top + h * 0.22))
                } else {
                    path.addCurve(to: CGPoint(x: w, y: top + 0.06 * h),
                                  control1: CGPoint(x: peak, y: top - 0.36 * h),
                                  control2: CGPoint(x: peak, y: top + 0.54 * h))
                }
                path.addLine(to: CGPoint(x: w, y: h))
                path.closeSubpath()
                context.fill(path, with: .color(dark))
                context.fill(path, with: .linearGradient(
                    Gradient(colors: [light.opacity(0.38 - 0.13 * index), .clear]),
                    startPoint: CGPoint(x: index == 1 ? 0 : w, y: top),
                    endPoint: CGPoint(x: index == 1 ? w : 0, y: h)))
            }
        }
    }
}
