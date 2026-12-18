import SwiftUI

enum LinkCardLayout: Equatable {
    case shelf, grid, thumbnail, full
}

extension LinkCaption {
    func summary(from metadata: LinkMetadata?) -> String? {
        guard let text = Entry.safeLabel(metadata?.summary),
              text.localizedCaseInsensitiveCompare(title ?? "") != .orderedSame,
              text.localizedCaseInsensitiveCompare(host) != .orderedSame else { return nil }
        return text
    }
}

struct WebDescription: View {
    let item: Entry
    @ObservedObject var previews: LinkPreviews

    var body: some View {
        let metadata = previews.metadata(for: item)
        let caption = LinkCaption(item: item, metadata: metadata)
        VStack(alignment: .leading, spacing: 6) {
            if let title = caption.title {
                Text(verbatim: title).font(.system(size: 15, weight: .semibold)).lineLimit(3).help(title)
            }
            if let summary = caption.summary(from: metadata) {
                Text(verbatim: summary).lineSpacing(2).lineLimit(3).foregroundStyle(Ink.muted).help(summary)
            }
        }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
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
                let inset: CGFloat = large ? 18 : 8
                VStack(alignment: .leading, spacing: large ? 11 : 6) {
                    cover(page)
                        .clipShape(RoundedRectangle(cornerRadius: large ? 10 : 6))
                    if let title = page.title {
                        Text(verbatim: title)
                            .font(.system(size: large ? 22 : 13, weight: .semibold))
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
                        matte.opacity(0.28)
                    }
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                        .frame(width: size.width, height: size.height)
                }.background(Ink.center).clipped()
            } else {
                DomainCover(identity: page.identity, size: bounds.size)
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
                .foregroundStyle(Ink.link)
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.92)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func siteIcon(_ page: LinkCardContent, side: CGFloat) -> some View {
        if let icon = page.icon {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                .frame(width: side, height: side)
                .background(page.backing.color)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.2))
        } else {
            Text(verbatim: page.initial)
                .font(.system(size: side * 0.7, weight: .bold, design: .rounded))
                .foregroundStyle(Ink.rgb(0x0F1013))
                .frame(width: side, height: side)
                .background(page.identity.tint, in: RoundedRectangle(cornerRadius: side * 0.25))
        }
    }

    @ViewBuilder private func thumbnail(_ page: LinkCardContent, size: CGSize) -> some View {
        if page.image != nil {
            cover(page)
        } else {
            ZStack {
                page.identity.base
                siteIcon(page, side: min(25, size.height * 0.6, size.width * 0.6))
            }
        }
    }
}

/// The same favicon can appear on a pale card or a dark domain thumbnail.
/// Sample premultiplied gray and alpha together so empty margins do not darken it.
enum LinkIconBacking {
    case light, dark, clear, missing

    var color: Color {
        switch self {
        case .light: .white
        case .dark: Ink.rgb(0x20232B)
        case .clear, .missing: .clear
        }
    }

    init(_ icon: NSImage?) {
        guard let cg = icon?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 2,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            self = .missing
            return
        }
        pixel.interpolationQuality = .high
        pixel.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let channels = pixel.data?.assumingMemoryBound(to: UInt8.self), channels[1] > 0 else {
            self = .missing
            return
        }
        if channels[1] >= 250 { self = .clear }
        else { self = Int(channels[0]) * 2 < Int(channels[1]) ? .light : .dark }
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

    let backing: LinkIconBacking

    // A single downsampled color keeps both margins smooth, even in Quick Look.
    var matte: Color? {
        guard let artwork = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let channels = pixel.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        pixel.interpolationQuality = .high
        pixel.draw(artwork, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Color(.sRGB, red: Double(channels[0]) / 255, green: Double(channels[1]) / 255,
                     blue: Double(channels[2]) / 255)
    }

    init(item: Entry, metadata: LinkMetadata?) {
        let caption = LinkCaption(item: item, metadata: metadata)
        host = caption.host
        title = caption.title
        identity = DomainIdentity(host, itemID: item.id)
        initial = host.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "W"
        summary = caption.summary(from: metadata)
        image = metadata?.image.flatMap(NSImage.init(data:))
        let favicon = metadata?.icon.flatMap(NSImage.init(data:))
        backing = LinkIconBacking(favicon)
        icon = backing == .missing ? nil : favicon
    }
}

private struct DomainIdentity {
    let seed: UInt64
    let base: Color
    let tint: Color

    init(_ domain: String, itemID: UUID) {
        // Keep one palette per host. Vary the landscape using four random bits
        // from the stored entry ID, never a URL path, title or query string.
        let hash = domain.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        let colors = [
            (0x263A40, 0x93D7C3), (0x273653, 0xA1C4FB),
            (0x413047, 0xE4A8D0), (0x463539, 0xF9BC92),
            (0x352F53, 0xBCADEB), (0x273C4A, 0x98DBEA),
            (0x3D3934, 0xECCC8A), (0x2D3D3B, 0xB4D7AD)
        ]
        let pair = colors[Int(hash % UInt64(colors.count))]
        let variant = UInt64(itemID.uuid.15 & 0x0F)
        seed = hash ^ (variant &* 0x9e3779b97f4a7c15)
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
    let size: CGSize

    // Only locally generated pixels are cached. The key contains no URL or page data.
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    var body: some View {
        if let image = raster() {
            Image(decorative: image, scale: 2).resizable().interpolation(.high)
        } else {
            identity.base
        }
    }

    // A CPU bitmap context also works in offscreen windows without a Metal device.
    private func raster() -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let width = Int(min(1536, ceil(size.width * 2)))
        let height = Int(min(896, ceil(size.height * 2)))
        let key = "\(identity.seed)-\(width)-\(height)" as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let light = identity.tint.cgColor, let dark = identity.base.cgColor,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        context.translateBy(x: 0, y: h)
        context.scaleBy(x: 1, y: -1)
        func gradient(_ from: CGFloat, _ to: CGFloat) -> CGGradient? {
            guard let start = light.copy(alpha: from), let end = light.copy(alpha: to) else { return nil }
            return CGGradient(colorsSpace: space, colors: [start, end] as CFArray, locations: nil)
        }
        let x = w * (0.19 + 0.62 * identity.fraction(12))
        let y = h * (0.26 + 0.1 * identity.fraction(20))
        let r = min(h, w) * (0.10 + 0.07 * identity.fraction(28))
        let center = CGPoint(x: x, y: y)
        context.setFillColor(dark)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if let sky = gradient(0.53, 0.05) {
            context.drawRadialGradient(sky, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: w * 0.8, options: .drawsAfterEndLocation)
        }
        context.setFillColor(light)
        context.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        let angular = (identity.seed >> 9).isMultiple(of: 2)
        for layer in 0..<3 {
            let index = CGFloat(layer)
            let crest = identity.fraction(36 + layer * 8)
            let top = h * (0.31 + 0.16 * index)
            let peak = w * (0.1 + 0.8 * crest)
            let path = CGMutablePath()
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
            context.saveGState()
            context.addPath(path)
            context.clip()
            context.setFillColor(dark)
            context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            if let shading = gradient(0.38 - 0.13 * index, 0) {
                context.drawLinearGradient(shading, start: CGPoint(x: index == 1 ? 0 : w, y: top),
                                           end: CGPoint(x: index == 1 ? w : 0, y: h),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            context.restoreGState()
        }
        guard let image = context.makeImage() else { return nil }
        Self.cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
