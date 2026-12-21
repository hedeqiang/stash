import SwiftUI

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
                Text(verbatim: title).font(Ink.headingFont).lineLimit(3).help(title)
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
    let layout: EntryPreviewLayout
    let loading: Bool

    var body: some View {
        let page = LinkCardContent(item: item, metadata: metadata)
        GeometryReader { bounds in
            let size = bounds.size
            if layout == .thumbnail || size.height < 58 || size.width < 96 {
                thumbnail(page, size: size)
            } else if (layout == .grid && page.image != nil) || size.height < 100 {
                VStack(spacing: 0) {
                    cover(page)
                    source(page).padding(.horizontal, 8).frame(height: 26)
                }
            } else {
                let large = layout == .full && size.height >= 285 && size.width >= 320
                let inset: CGFloat = large ? 18 : layout == .full ? 8 : 0
                VStack(alignment: .leading, spacing: large ? 11 : 6) {
                    if layout == .grid || layout == .shelf, page.image == nil {
                        HStack {
                            siteIcon(page, side: 36)
                            Spacer()
                            if layout == .grid { Image(systemName: "link").foregroundStyle(Ink.muted) }
                        }
                        if layout == .shelf { Spacer(minLength: 0) }
                    } else {
                        cover(page).clipShape(RoundedRectangle(cornerRadius: large ? 10 : 6))
                    }
                    if let title = page.title {
                        Text(verbatim: title)
                            .font(.system(size: large ? 22 : 13, weight: .semibold))
                            .lineLimit(size.height < 125 ? 1 : 2).lineSpacing(1)
                            .foregroundStyle(Ink.text)
                    }
                    if large, let summary = page.summary {
                        Text(verbatim: summary)
                            .font(Ink.bodyFont).lineSpacing(4).lineLimit(size.height < 360 ? 2 : 4)
                            .foregroundStyle(Ink.muted)
                    }
                    source(page, expanded: large)
                    if layout == .grid { Spacer(minLength: 0) }
                }
                .multilineTextAlignment(.leading)
                .padding(inset)
            }
        }
        .background(layout == .shelf || (layout == .grid && page.image == nil) ? Color.clear : Ink.hover)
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
                }.background(Ink.canvas).clipped()
            } else {
                DomainCover(page: page, size: bounds.size)
            }
        }
        .layoutPriority(-1)
    }

    private func source(_ page: LinkCardContent, expanded: Bool = false) -> some View {
        HStack(spacing: expanded ? 8 : 6) {
            if loading {
                ProgressView().controlSize(.mini).tint(Ink.muted)
                    .frame(width: expanded ? 20 : 14).allowsHitTesting(false)
            } else if layout == .full || page.image != nil {
                siteIcon(page, side: expanded ? 20 : 14)
            }
            Text(verbatim: page.host)
                .font(expanded ? Ink.controlFont : Ink.detailFont.weight(.medium))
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
        identity = DomainIdentity(host)
        initial = host.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "W"
        summary = caption.summary(from: metadata)
        image = metadata?.image.flatMap(NSImage.init(data:))
        let favicon = metadata?.icon.flatMap(NSImage.init(data:))
        backing = LinkIconBacking(favicon)
        icon = backing == .missing ? nil : favicon
    }
}

private struct DomainIdentity {
    let base: Color
    let tint: Color

    /// One palette per host, never derived from the URL path, title or query string.
    init(_ domain: String) {
        let hash = domain.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        let colors = [
            (0x303D3C, 0xB5CCC7), (0x303942, 0xB6CBE0),
            (0x42383D, 0xD1BBC5), (0x433934, 0xD7BEB0),
            (0x393745, 0xC7C1D8), (0x303D43, 0xB5CBD2),
            (0x423F35, 0xD7CCAD), (0x343F39, 0xB7CBBB)
        ]
        let pair = colors[Int(hash % UInt64(colors.count))]
        base = Ink.rgb(pair.0)
        tint = Ink.rgb(pair.1)
    }
}

/// Shown when no web preview is loaded. It must read as "a link to this site",
/// not as a picture from the page, so it carries only the site's color and mark.
private struct DomainCover: View {
    let page: LinkCardContent
    let size: CGSize

    var body: some View {
        let side = min(44, max(16, min(size.width, size.height) * 0.34))
        ZStack {
            page.identity.base
            if let icon = page.icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .padding(side * 0.14)
                    .frame(width: side, height: side)
                    .background(page.backing.color, in: RoundedRectangle(cornerRadius: side * 0.22))
            } else {
                Image(systemName: "link")
                    .font(.system(size: side * 0.62, weight: .semibold))
                    .foregroundStyle(page.identity.tint)
            }
        }.accessibilityHidden(true)
    }
}
