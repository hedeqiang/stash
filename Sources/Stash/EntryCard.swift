import SwiftUI

extension Kind {
    var symbol: String {
        switch self {
        case .screenshot, .image: "photo"
        case .link: "link"
        case .recording: "video"
        case .translation: "character.bubble"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .color: "eyedropper"
        case .file: "doc"
        case .text, .rich: "text.alignleft"
        }
    }
}

extension Entry {
    /// A file card names one file in the singular.
    var kindLabel: String {
        guard kind == .file else { return kind.title }
        return text.split(whereSeparator: \.isNewline).count > 1 ? Kind.file.title : L("File", "文件")
    }
    var displayTitle: String {
        if kind == .file {
            let name = URL(fileURLWithPath: title).lastPathComponent
            let count = text.split(whereSeparator: \.isNewline).count
            return count > 1 ? "\(count)" + L(" files · ", " 个文件 · ") + name : name
        }
        if kind == .link {
            guard let url = webURL, let host = url.host else { return L("Web page", "网页") }
            if let label = Entry.safeLabel(detail) { return label }
            if let reference = Self.repositoryReference(url) { return reference }
            let component = url.lastPathComponent
            guard !component.isEmpty, component != "/", component.count <= 80 else { return host }
            let page = component.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
            guard let label = Entry.safeLabel(page) else { return host }
            return label.contains(where: { $0.isUppercase }) ? label : label.capitalized
        }
        return title
    }
    var subtitle: String {
        if kind != .link && !detail.isEmpty { return detail }
        switch kind {
        case .text, .rich: return "\(text.count)" + L(" chars", " 字")
        case .link: return L("Web page", "网页")
        case .code: return L("Code", "代码")
        case .file: return URL(fileURLWithPath: title).pathExtension.uppercased()
        default: return ""
        }
    }
    var durationLabel: String? {
        let duration = detail.components(separatedBy: " · ").first ?? ""
        return duration.contains(":") ? duration : nil
    }
}

private extension ClipboardColor {
    /// Choose the higher contrast of black and white on an opaque sRGB sample.
    var labelColor: Color {
        func linear(_ byte: Int) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance > 0.179 ? .black : .white
    }
}

enum EntryPreviewLayout {
    case shelf, grid, thumbnail, full
}

struct EntryPreview: View {
    let item: Entry
    let store: History
    var layout: EntryPreviewLayout = .shelf

    private var components: ClipboardColor? { ClipboardColor(hex: item.text) }
    @ViewBuilder var color: some View {
        if let components {
            ZStack {
                if components.alpha < 255 {
                    Color.white
                    GeometryReader { area in
                        Path { path in
                            let side: CGFloat = 9
                            for row in 0..<Int(ceil(area.size.height / side)) {
                                for column in stride(from: row % 2, to: Int(ceil(area.size.width / side)), by: 2) {
                                    path.addRect(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side,
                                                        width: side, height: side))
                                }
                            }
                        }.fill(Color(white: 0.77))
                    }
                }
                Color(nsColor: components.native)
            }.clipped()
        } else { Ink.hover }
    }

    private var colorInfo: String {
        guard let c = components else { return "" }
        let rgb = "rgb  \(c.red)  \(c.green)  \(c.blue)"
        if c.alpha == 255 { return rgb }
        let percent = Int((Double(c.alpha) / 255 * 100).rounded())
        return rgb + "\n" + L("Opacity ", "不透明度 ") + "\(percent)%"
    }
    @ViewBuilder private var bitmap: some View {
        if let image = NSImage(contentsOf: layout == .full ? store.url(item) : store.url(item, "thumb.png")) {
            GeometryReader { bounds in
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: bounds.size.width, height: bounds.size.height)
            }
        } else if item.kind.isPicture { Image(systemName: "photo") }
    }
    @ViewBuilder var body: some View {
        ZStack {
            Color.clear
            switch item.kind {
            case .screenshot, .image:
                bitmap
            case .color:
                color
                if layout == .thumbnail {
                    Text(item.text).font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 5))
                } else if layout != .full, let c = components, c.alpha == 255 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text).font(.system(size: 16, weight: .semibold, design: .monospaced))
                        Text("\(c.red)  \(c.green)  \(c.blue)").font(Ink.metaFont.monospaced())
                    }.foregroundStyle(c.labelColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(12)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.text).font(Ink.codeFont.bold())
                        Text(colorInfo)
                    }.font(.system(size: 11, design: .monospaced)).foregroundStyle(.white)
                        .padding(8).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                }
            case .link:
                WebPreview(item: item, layout: layout, previews: store.linkPreviews)
            case .recording:
                bitmap
                if layout == .thumbnail {
                    let duration = item.durationLabel ?? "MP4"
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill").font(.system(size: 10))
                            Text(duration).font(.system(size: 14, weight: .semibold, design: .monospaced))
                        }.fixedSize()
                        Text(duration).font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }.foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 3)
                        .background(.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 5))
                } else {
                    Image(systemName: "play.fill").font(.system(size: 14)).foregroundStyle(.white)
                        .frame(width: 36, height: 36).background(.black.opacity(0.7), in: Circle())
                    if let duration = item.durationLabel {
                        Text(duration).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(7)
                    }
                }
            case .file:
                VStack(spacing: layout == .shelf ? 8 : 6) {
                    Image(systemName: "doc.text").font(.title).foregroundStyle(Ink.muted)
                    Text(item.displayTitle).font(Ink.controlFont).lineLimit(2).truncationMode(.middle)
                        .multilineTextAlignment(.center).help(item.displayTitle)
                }.padding(8)
            case .code:
                Text(verbatim: String(item.text.prefix(600)))
                    .font(Ink.codeFont).lineSpacing(3).lineLimit(layout == .shelf ? 7 : 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            case .translation:
                VStack(alignment: .leading, spacing: 9) {
                    Text(String(item.original.prefix(240))).foregroundStyle(Ink.muted)
                        .lineLimit(layout == .shelf ? 3 : 2).lineSpacing(4)
                    Text(String(item.text.prefix(300))).fontWeight(.semibold)
                        .lineSpacing(4).lineLimit(layout == .shelf ? 4 : 2)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            default:
                Text(verbatim: String(item.text.prefix(600))).lineSpacing(4)
                    .lineLimit(layout == .shelf ? 7 : 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }.font(Ink.bodyFont)
            .clipShape(RoundedRectangle(cornerRadius: item.kind.isText || item.kind == .translation ? 0 : 8))
    }
}

struct MultiCheck: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 17, weight: .semibold))
            .symbolRenderingMode(.palette).foregroundStyle(Ink.onAccent, Ink.accent)
            .background(Ink.canvas, in: Circle()).accessibilityHidden(true)
    }
}

struct Card: View {
    let model: Browser
    let item: Entry
    let index: Int?
    let selected: Bool
    let checked: Bool
    let position: Int?
    private let age: String

    let cursor: Bool

    init(model: Browser, item: Entry, index: Int? = nil) {
        self.model = model
        self.item = item
        self.index = index
        position = index == nil ? nil : model.queue.firstIndex(of: item.id)
        cursor = item.id == model.selection
        selected = cursor || (index == nil && model.multi.contains(item.id))
        checked = index == nil && selected && model.multi.count > 1
        age = index != nil && position == nil ? Self.age(of: item.date) : ""
    }

    private static func age(of date: Date) -> String {
        let seconds = max(0, Int(-date.timeIntervalSinceNow))
        if seconds < 60 { return L("Just now", "刚刚") }
        if seconds < 3600 { return "\(seconds / 60)" + L(" min", " 分钟") }
        if seconds < 86400 { return "\(seconds / 3600)" + L(" h", " 小时") }
        return date.interfaceString(.dateTime.month().day())
    }
    private func choose() {
        if index == nil { model.chooseInLibrary(item) }
        else { model.choose(item) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: index == nil ? 5 : 8) {
            if index != nil {
                HStack(spacing: 6) {
                    Image(systemName: cursor ? "checkmark" : item.kind.symbol)
                        .foregroundStyle(cursor ? Ink.accent : Ink.muted).frame(width: 14)
                    Text(item.kindLabel).fontWeight(.medium)
                    Spacer(minLength: 0)
                    if item.favorite { Image(systemName: "star.fill").foregroundStyle(Ink.warning) }
                    if let number = position {
                        Text("\(number + 1)").font(Ink.metaFont.bold()).foregroundStyle(Ink.onAccent)
                            .padding(.horizontal, 5).frame(minWidth: 16, minHeight: 16)
                            .background(Ink.accent, in: Capsule())
                    } else { Text(age).font(Ink.metaFont) }
                }.font(Ink.detailFont).foregroundStyle(cursor ? Ink.accent : Ink.muted)
                    .lineLimit(1).frame(height: 16)
            }
            EntryPreview(item: item, store: model.store, layout: index == nil ? .grid : .shelf)
                .frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(-1)
                .background {
                    if index == nil, item.kind.isPicture || item.kind == .recording {
                        RoundedRectangle(cornerRadius: 8).fill(Ink.canvas)
                    }
                }
            if index == nil {
                HStack(spacing: 4) {
                    if checked {
                        MultiCheck()
                    } else if cursor {
                        Image(systemName: "checkmark").font(Ink.metaFont.weight(.semibold)).foregroundStyle(Ink.accent)
                    }
                    if item.kind == .link { WebTitle(item: item, previews: model.store.linkPreviews) }
                    else { Text(item.displayTitle).help(item.displayTitle) }
                }.font(Ink.bodyFont.weight(.semibold)).lineLimit(1).frame(height: 18)
                    .truncationMode(item.kind == .file ? .middle : .tail).padding(.top, 2)
            }
            HStack(spacing: 0) {
                if let index {
                    Text(item.source + (item.subtitle.isEmpty ? "" : " · " + item.subtitle))
                        .truncationMode(.middle)
                    Spacer(minLength: 3)
                    if index < 9 { KeyCap("⌘\(index + 1)") }
                } else {
                    Text(item.kindLabel).help(item.source)
                    Spacer(minLength: 3)
                    Text(item.date, style: .time).monospacedDigit()
                }
            }.font(Ink.metaFont).foregroundStyle(Ink.muted).lineLimit(1).frame(height: 16)
        }.padding(index == nil ? 10 : 12)
            .modifier(ItemSurface(cursor: cursor, checked: checked))
            .onTapGesture(count: 2) { model.activate(item, inLibrary: index == nil) }
            .simultaneousGesture(TapGesture().onEnded { choose() })
            .entryDrag(item, model: model)
            .contextMenu { ItemMenu(model: model, item: item, inLibrary: index == nil) }
            .accessibilityElement(children: .ignore)
            .modifier(CardDescription(item: item, previews: model.store.linkPreviews, queueIndex: position))
            .accessibilityAddTraits(.isButton).stashSelection(selected)
            .accessibilityAction { choose() }
    }
}

struct ItemMenu: View {
    @ObservedObject var model: Browser
    let item: Entry
    var inLibrary = true
    var body: some View {
        if model.transfer == .paste {
            Button(model.transfer.title()) { model.act(.paste, item) }
        }
        Button(L("Copy", "复制")) { model.act(.copy, item) }
        Button(Action.preview.label) { model.act(.preview, item) }
        if item.kind == .link { WebActions(item: item, previews: model.store.linkPreviews) }
        let queue = model.queueOwner
        Button(queue.queue.contains(item.id) ? L("Remove from queue", "移出队列") : L("Queue for pasting", "加入粘贴队列")) { queue.enqueue(item) }
        if item.kind.isPicture {
            Divider()
            Button(Action.edit.label) { model.act(.edit, item) }
            Button(Action.pin.label) { model.act(.pin, item) }
            Button(Action.text.label) { model.act(.ocr, item) }
            Button(L("Save as…", "另存为…")) { model.act(.save, item) }
        }
        if item.kind.isPicture || item.kind == .recording {
            Button(L("Share expiring link…", "分享限时链接…")) { model.act(.share, item) }
        }
        if item.kind != .recording && item.kind != .file {
            Button(L("Translate", "翻译")) { model.act(.translate, item) }
        }
        Divider()
        Button(item.favorite ? L("Remove from Favorites", "取消收藏") : L("Add to Favorites", "收藏")) { model.modify(item) { $0.favorite.toggle() } }
        Menu(L("Pinboards", "固定板")) { PinboardChoices(model: model, item: item, inLibrary: inLibrary) }
        Button(L("Delete…", "删除…"), role: .destructive) { model.act(.delete, item) }
    }
}
