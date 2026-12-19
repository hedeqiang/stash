import SwiftUI

typealias Local<Value> = SwiftUI.State<Value>
enum Ink {
    static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    static func adaptive(_ dark: Int, _ light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static let orange = adaptive(0xFF884B, 0xA53A10)
    static let action = rgb(0xC64C19)
    static let pressed = rgb(0xA63A0D)
    static let base = adaptive(0x141518, 0xF7F8FA)
    static let center = adaptive(0x0F1013, 0xEFF1F5)
    static let card = adaptive(0x1D1E22, 0xFFFFFF)
    static let selected = adaptive(0x2C2D33, 0xE1E4EB)
    static let segment = adaptive(0x33343A, 0xE3E6ED)
    static let fill = adaptive(0x26272C, 0xF0F2F6)
    static let line = adaptive(0x303137, 0xD6D9DF)
    static let muted = adaptive(0xACADB6, 0x545966)
    static let text = adaptive(0xF2F2F4, 0x1A1B20)
    static let overlay = adaptive(0xFFFFFF, 0x000000)
    static let link = adaptive(0x9FBBFA, 0x2655A7)
    static let favorite = adaptive(0xE9B44C, 0x865100)
    static let destructive = adaptive(0xF08A80, 0xA62E2A)
    /// Background of a control that is switched on, such as the paste queue.
    static let engaged = adaptive(0x3A2219, 0xFFE9DB)
    static let success = adaptive(0x52CD95, 0x12653F)
    static let dots = [0x779FFF, 0xF7BB51, 0x52CD95, 0xEA8EC4, 0xA695FB, 0xFD895A].map(rgb)
}

extension Kind {
    var tint: Color {
        switch self {
        case .image, .screenshot: Ink.orange
        case .link: Ink.adaptive(0x91B2FF, 0x2655A7)
        case .recording: Ink.adaptive(0xFAC35B, 0x805000)
        case .translation: Ink.adaptive(0x71D8F6, 0x00637D)
        case .code: Ink.adaptive(0x54CF98, 0x12653F)
        case .color: Ink.adaptive(0xF39DDD, 0x893172)
        default: Ink.adaptive(0xC4C5CE, 0x4B4F5C)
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
// Pointer feedback is independent of keyboard selection and the current drop target.
private struct SelectionIndicator: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    func body(content: Content) -> some View {
        content.accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .bottom) {
                if selected && differentiate {
                    Capsule().fill(Ink.text).frame(width: 14, height: 3)
                        .overlay(Capsule().stroke(Ink.base, lineWidth: 1))
                        .padding(.bottom, 2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
    }
}

extension View {
    func stashSelection(_ selected: Bool) -> some View {
        modifier(SelectionIndicator(selected: selected))
    }
}

struct ItemSurface: ViewModifier {
    let selected: Bool
    let radius: CGFloat
    /// The keyboard cursor while the orange border marks something else, like queue membership.
    var cursor = false
    @Local private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        return content
            .background(hovered ? Ink.selected : Ink.card, in: shape)
            .overlay(shape.strokeBorder(selected ? Ink.orange : cursor ? Ink.text.opacity(0.55)
                                        : hovered ? Ink.muted.opacity(0.65) : Ink.line,
                                        lineWidth: selected ? 2 : 1.5))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct HoverButton: ButtonStyle {
    var radius: CGFloat = 6
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Highlight(pressed: configuration.isPressed, radius: radius))
    }

    private struct Highlight: ViewModifier {
        let pressed: Bool
        let radius: CGFloat
        @Local private var hovered = false

        func body(content: Content) -> some View {
            content.overlay {
                RoundedRectangle(cornerRadius: radius)
                    .fill(Ink.overlay.opacity(pressed ? 0.14 : hovered ? 0.07 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
        }
    }
}

struct Symbol: View {
    let name: String
    let label: String
    var active = false
    var tint: Color?
    var size: CGFloat = 30
    var shortcut: String?
    let perform: () -> Void
    init(_ name: String, _ label: String, active: Bool = false, tint: Color? = nil, size: CGFloat = 30,
         shortcut: String? = nil, _ perform: @escaping () -> Void) {
        self.name = name; self.label = label; self.active = active; self.tint = tint
        self.size = size; self.shortcut = shortcut; self.perform = perform
    }
    static func help(_ label: String, _ shortcut: String?) -> String {
        shortcut.map { label + " (" + $0 + ")" } ?? label
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size >= 34 ? 9 : size >= 32 ? 8 : 6)
        Button(action: perform) {
            Image(systemName: name).font(.system(size: size >= 32 ? 14 : 13, weight: .regular))
                .frame(width: size, height: size).contentShape(Rectangle())
                .foregroundStyle(active ? Color.white : tint ?? Ink.text)
                .background(active ? Ink.action : Color.clear, in: shape)
        }.buttonStyle(HoverButton(radius: shape.cornerSize.width)).help(Self.help(label, shortcut)).accessibilityLabel(label)
            .stashSelection(active)
    }
}

struct Primary: ButtonStyle {
    var height: CGFloat = 30
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: height)
            .background(configuration.isPressed ? Ink.pressed : Ink.action, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SearchBar: View {
    @ObservedObject var model: Browser
    var inLibrary = false
    @FocusState var focused: Bool
    @Local private var caretToEnd = false
    @Local private var pendingKey: NSEvent?
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("", text: $model.query)
                .accessibilityLabel(L("Search", "搜索")).font(.system(size: 13, weight: .regular))
                .textFieldStyle(.plain).focused($focused)
                .background(alignment: .leading) {
                    if model.query.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(L("Search, even text in images", "搜索内容或图片中的文字")).fixedSize()
                            Text(L("Search", "搜索")).lineLimit(1)
                        }.font(.system(size: 13)).foregroundStyle(Ink.muted)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .init("FocusStashSearch"))) { notification in
                    guard (notification.object as? Bool) == inLibrary else { return }
                    caretToEnd = true
                    pendingKey = notification.userInfo?["key"] as? NSEvent
                    focused = true
                }
                .onChange(of: focused) { _, now in
                    guard now, caretToEnd else { return }
                    caretToEnd = false
                    let key = pendingKey
                    pendingKey = nil
                    // AppKit selects the whole field on focus. Type-to-search
                    // must keep typing after the characters already there, and
                    // the first key goes through the input method so pinyin composes.
                    DispatchQueue.main.async {
                        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else {
                            if let text = key?.characters { model.query += text }
                            return
                        }
                        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                        if let key { editor.interpretKeyEvents([key]) }
                    }
                }
            if !model.query.isEmpty {
                Symbol("xmark.circle.fill", L("Clear", "清除")) { model.query = "" }
            }
        }.padding(.horizontal, 12).frame(minWidth: 142, idealWidth: 238, maxWidth: inLibrary ? 240 : 280).frame(height: 34)
            .background(Ink.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Ink.orange : Ink.line))
    }
}

struct EntryPreview: View {
    let item: Entry
    let store: History
    var full = false
    var compact = false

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
        } else { Ink.fill }
    }

    private var colorInfo: String {
        guard let c = components else { return "" }
        let rgb = "rgb  \(c.red)  \(c.green)  \(c.blue)"
        if c.alpha == 255 { return rgb }
        let percent = Int((Double(c.alpha) / 255 * 100).rounded())
        return rgb + "\n" + L("Opacity ", "不透明度 ") + "\(percent)%"
    }
    @ViewBuilder private var bitmap: some View {
        if let image = NSImage(contentsOf: full ? store.url(item) : store.url(item, "thumb.png")) {
            GeometryReader { bounds in
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: bounds.size.width, height: bounds.size.height)
            }
        } else if item.kind.isPicture { Image(systemName: "photo") }
    }
    @ViewBuilder var body: some View {
        ZStack {
            Ink.fill
            switch item.kind {
            case .screenshot, .image:
                if compact || full { bitmap }
                else { bitmap.clipShape(RoundedRectangle(cornerRadius: 5)).padding(8) }
            case .color:
                color
                if compact {
                    Text(item.text).font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 5))
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.text); Text(colorInfo)
                    }.font(.system(size: 11, design: .monospaced)).foregroundStyle(.white)
                        .padding(8).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(8)
                }
            case .link:
                WebPreview(item: item, layout: full ? .full : compact ? .grid : .shelf,
                           previews: store.linkPreviews)
            case .recording:
                bitmap
                if compact {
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
                    Image(systemName: "play.circle.fill").font(.system(size: 40)).foregroundStyle(.white).shadow(radius: 3)
                    if let duration = item.durationLabel {
                        Text(duration).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 4))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(7)
                    }
                }
            case .file:
                if compact {
                    Text(item.subtitle.isEmpty ? L("File", "文件") : item.subtitle)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced)).foregroundStyle(Ink.muted)
                } else {
                    VStack { Image(systemName: "doc.fill").font(.title); Text(item.displayTitle).lineLimit(2) }.padding()
                }
            case .code:
                Ink.rgb(0x101114)
                if compact {
                    Text(item.title).lineLimit(1).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(Ink.rgb(0xA7E6C5)).padding(10)
                } else {
                    Text(String(item.text.prefix(600))).font(.system(size: 11.5, design: .monospaced)).lineSpacing(4)
                        .foregroundStyle(Ink.rgb(0xA7E6C5)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(11)
                }
            case .translation:
                VStack(alignment: .leading, spacing: 9) {
                    Text(String(item.original.prefix(240))).font(.system(size: 12)).foregroundStyle(Ink.muted)
                        .lineLimit(compact ? 2 : 3).lineSpacing(2)
                        .padding(.leading, 9).overlay(alignment: .leading) { Rectangle().fill(Ink.muted.opacity(0.35)).frame(width: 1) }
                    Text(String(item.text.prefix(300))).lineSpacing(3).lineLimit(compact ? 2 : 4)
                }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            default:
                Text(String(item.text.prefix(600))).lineSpacing(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10)
            }
        }.font(.system(size: compact ? 12 : 13)).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct MultiCheck: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 17, weight: .semibold))
            .symbolRenderingMode(.palette).foregroundStyle(Ink.center, Ink.orange)
            .background(Ink.center, in: Circle()).accessibilityHidden(true)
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
        let current = item.id == model.selection || (index == nil && model.multi.contains(item.id))
        // While queuing on the Shelf, the orange border shows queue membership.
        let queuing = index != nil && model.queuing
        selected = queuing ? position != nil : current
        cursor = queuing && current
        checked = index == nil && selected && model.multi.count > 1
        age = index != nil && position == nil ? Self.age(of: item.date) : ""
    }

    private static func age(of date: Date) -> String {
        let seconds = max(0, Int(-date.timeIntervalSinceNow))
        if seconds < 60 { return L("Just now", "刚刚") }
        if seconds < 3600 { return "\(seconds / 60)" + L(" min", " 分钟") }
        if seconds < 86400 { return "\(seconds / 3600)" + L(" h", " 小时") }
        return date.formatted(.dateTime.month().day())
    }
    private func choose() {
        if index == nil { model.chooseInLibrary(item) }
        else { model.choose(item) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: index == nil ? 5 : 9) {
            if index != nil {
                HStack {
                    Text(item.kindLabel.uppercased()).fontWeight(.bold).tracking(0.7).foregroundStyle(item.kind.tint)
                    Spacer()
                    if item.favorite { Image(systemName: "star.fill").foregroundStyle(Ink.favorite) }
                    if let number = position {
                        Text("\(number + 1)").bold().foregroundStyle(.white).padding(.horizontal, 6).background(Ink.action, in: Capsule())
                    } else { Text(age).foregroundStyle(Ink.muted) }
                }.font(.system(size: 11)).lineLimit(1).frame(height: 15)
            }
            EntryPreview(item: item, store: model.store, compact: index == nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(-1)
            if index == nil {
                Group {
                    if item.kind == .link { WebTitle(item: item, previews: model.store.linkPreviews) }
                    else { Text(item.displayTitle).help(item.displayTitle) }
                }.font(.system(size: 13, weight: .semibold)).lineLimit(item.kind == .link ? 2 : 1)
                    .truncationMode(item.kind == .file ? .middle : .tail).padding(.top, 2)
            }
            HStack(spacing: 0) {
                if index == nil {
                    Text(item.kindLabel).foregroundStyle(item.kind.tint).fixedSize()
                    Text(" · " + item.source).truncationMode(.middle)
                    Text(" · " + item.date.formatted(date: .omitted, time: .shortened)).fixedSize().monospacedDigit()
                } else {
                    Text(item.source + (item.subtitle.isEmpty ? "" : " · " + item.subtitle))
                        .truncationMode(.middle)
                }
                Spacer(minLength: 3)
                if let index, index < 9 { Text("⌘\(index + 1)").fixedSize() }
            }.font(.system(size: 11)).foregroundStyle(Ink.muted).lineLimit(1).frame(height: 14)
        }.padding(index == nil ? 10 : 13)
            .modifier(ItemSurface(selected: selected, radius: index == nil ? 12 : 14, cursor: cursor))
            .overlay(alignment: .topTrailing) {
                if checked {
                    MultiCheck().padding(6).allowsHitTesting(false)
                }
            }
            .onTapGesture(count: 2) { model.activate(item, inLibrary: index == nil) }
            .simultaneousGesture(TapGesture().onEnded { choose() })
            .entryDrag(item, model: model)
            .contextMenu { ItemMenu(model: model, item: item, inLibrary: index == nil) }
            .accessibilityElement(children: .ignore)
            .modifier(CardDescription(item: item, previews: model.store.linkPreviews, queueIndex: position))
            .accessibilityAddTraits(.isButton).stashSelection(selected || cursor)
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

/// Pinboards with a checkmark on each one that holds every item, then "New pinboard…".
struct PinboardChoices: View {
    @ObservedObject var model: Browser
    let items: [Entry]
    var inLibrary = true

    init(model: Browser, item: Entry, inLibrary: Bool = true) {
        self.init(model: model, items: [item], inLibrary: inLibrary)
    }
    init(model: Browser, items: [Entry], inLibrary: Bool = true) {
        self.model = model
        self.items = items
        self.inLibrary = inLibrary
    }

    var body: some View {
        ForEach(model.boards) { board in
            Toggle(board.name, isOn: Binding(get: { items.allSatisfy { $0.boards.contains(board.id) } }, set: { on in
                model.modify(all: items) { entry in
                    if on { entry.boards.insert(board.id) } else { entry.boards.remove(board.id) }
                }
            }))
        }
        if !model.boards.isEmpty { Divider() }
        Button(L("New pinboard…", "新建固定板…")) { model.startBoard(pinning: items, inLibrary: inLibrary) }
    }
}

struct BoardEdit: View {
    @ObservedObject var model: Browser
    @Local var board: Board
    /// Items that would lose their pinboard protection, while the delete confirmation is up.
    @Local private var removing: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Pinboard", "固定板")).font(.headline)
            TextField(L("Name", "名称"), text: $board.name).textFieldStyle(.roundedBorder)
            HStack {
                ForEach(Ink.dots.indices, id: \.self) { i in
                    Button { board.color = i } label: {
                        Circle().fill(Ink.dots[i]).frame(width: 24).overlay { if board.color == i { Image(systemName: "checkmark").foregroundStyle(.black) } }
                    }.buttonStyle(.plain).accessibilityLabel(L("Color ", "颜色 ") + "\(i + 1)")
                        .accessibilityAddTraits(board.color == i ? .isSelected : [])
                }
            }
            HStack {
                if model.boards.contains(where: { $0.id == board.id }) {
                    Button(L("Delete", "删除"), role: .destructive) {
                        removing = (try? model.store.unprotectedCount(removingBoard: board.id)) ?? 0
                    }
                }
                Spacer()
                Button(L("Cancel", "取消")) { model.editingBoard = nil }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) { model.board(board) }.keyboardShortcut(.defaultAction)
                    .disabled(board.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 320)
        .alert(L("Delete “\(board.name)”?", "删除「\(board.name)」？"),
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("Delete pinboard", "删除固定板"), role: .destructive) { model.board(board, remove: true) }
            Button(L("Cancel", "取消"), role: .cancel) {}
        } message: {
            let count = removing ?? 0
            Text(count == 0 ? L("Its items stay in your history.", "其中的条目会保留在历史中。")
                : L("\(count) items are only on this pinboard. They stay in history but will be removed when they pass your retention period. Favorites are always kept.",
                    "有 \(count) 个条目仅在此固定板中。它们会留在历史中，但超过保留期限后将被清理。收藏的条目始终保留。"))
        }
    }
}

struct BoardChip: View {
    @ObservedObject var model: Browser
    let board: Board?
    var inLibrary = false
    var compact = false
    @Local private var targeted = false
    var filter: Filter { board.map { .board($0.id) } ?? .all }
    /// The Library lists boards with its other filters. The Shelf scopes its type segments to one.
    private var chosen: Bool { inLibrary ? model.filter == filter : model.pinboard == board?.id }
    private func choose() {
        if inLibrary { model.filter = filter } else { model.pinboard = board?.id }
    }
    var body: some View {
        Button(action: choose) { label }.buttonStyle(HoverButton())
            .help(board?.name ?? L("Inbox", "收件箱"))
            .stashSelection(chosen)
            .contextMenu { if let board { Button(L("Edit pinboard…", "编辑固定板…")) { model.startBoard(board, inLibrary: inLibrary) } } }
            .onDrop(of: [Browser.dragType], isTargeted: $targeted) { providers in
                guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Browser.dragType) }) else { return false }
                provider.loadDataRepresentation(forTypeIdentifier: Browser.dragType) { data, _ in
                    if let data { Task { @MainActor in model.acceptDrop(data, on: board) } }
                }
                return true
            }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let board { Circle().fill(Ink.dots[board.color % Ink.dots.count]).frame(width: 7) }
            Text(board?.name ?? L("Inbox", "收件箱")).lineLimit(1)
                .frame(maxWidth: inLibrary ? nil : 185, alignment: .leading)
            if inLibrary {
                Spacer(minLength: 0)
                Text("\(model.counts[filter, default: 0])").foregroundStyle(Ink.muted).font(.system(size: 12)).fixedSize()
            } else if chosen && board != nil { Image(systemName: "checkmark").font(.caption) }
        }.padding(.horizontal, compact ? 6 : 10).frame(height: inLibrary ? 32 : 26).contentShape(Rectangle())
            .background(chosen ? Ink.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay { if targeted { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.orange, lineWidth: 2) } }
    }
}

struct Shelf: View {
    @ObservedObject var model: Browser
    @Local private var queueHead: (id: UUID, label: String)?
    let primary: [Filter] = [.all, .captures, .text, .links, .colors, .files]
    var filters: [Filter] { primary + [.recordings, .translations, .favorites, .clipboard, .ocr] }
    var visible: [Filter] {
        if filters.contains(model.filter), !primary.contains(model.filter) {
            return Array(primary.dropLast()) + [model.filter]
        }
        return primary
    }

    // Keep the selected type even when its last item disappears. Fill the
    // remaining space with populated types in the same order as the full menu.
    func compactFilters(limit: Int) -> [Filter] {
        let active = activeType
        guard limit > 1 else { return [active] }
        var choices: [Filter] = active == .all ? [.all] : [.all, active]
        for type in primary.dropFirst() + [.recordings, .translations] {
            guard choices.count < limit else { break }
            if type != active && model.scopedCounts[type, default: 0] > 0 { choices.append(type) }
        }
        return filters.filter { choices.contains($0) }
    }

    private var activeType: Filter {
        filters.contains(model.filter) ? model.filter : .all
    }

    private func filterStrip(_ choices: [Filter]) -> some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { filter in
                Button { model.filter = filter } label: {
                    HStack(spacing: 6) {
                        Text(filter.label)
                        Text("\(model.scopedCounts[filter, default: 0])")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(model.filter == filter ? Ink.orange : Ink.muted)
                    }.padding(.horizontal, 10).frame(height: 26).contentShape(Rectangle())
                        .background(model.filter == filter ? Ink.segment : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(HoverButton(radius: 7)).stashSelection(model.filter == filter)
                    .accessibilityLabel(filter.label + ", \(model.scopedCounts[filter, default: 0])")
            }
            Rectangle().fill(Ink.line).frame(width: 1, height: 16).padding(.horizontal, 3).accessibilityHidden(true)
            typeMenu
        }.font(.system(size: 12.5, weight: .medium))
            .padding(4).background(Ink.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Ink.line))
            .accessibilityElement(children: .contain).accessibilityLabel(L("Filter by type", "按类型筛选"))
    }

    /// Every type, including those the strip has no room for, with a checkmark on the current one.
    private var typeMenu: some View {
        Menu {
            Picker(L("Filter by type", "按类型筛选"), selection: Binding(get: { activeType }, set: { model.filter = $0 })) {
                ForEach(filters, id: \.self) { filter in
                    Text(filter.label + " · \(model.scopedCounts[filter, default: 0])").tag(filter)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 26).fixedSize()
            .accessibilityLabel(L("All types", "全部类型")).accessibilityValue(activeType.label)
            .help(L("All types", "全部类型"))
    }

    /// Orange while on, with the number of queued cards in a badge.
    private var queueToggle: some View {
        let on = model.queuing
        let count = model.queue.count
        return Button {
            model.queuing.toggle()
            // Leaving queue mode drops the stack, so Return pastes the highlighted card again.
            if !model.queuing { model.queue.removeAll() }
        } label: {
            Image(systemName: "list.bullet").font(.system(size: 14))
                .foregroundStyle(on ? Ink.orange : Ink.text)
                .frame(width: 34, height: 34).contentShape(Rectangle())
                .background(on ? Ink.engaged : .clear, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(on ? Ink.action : .clear))
                .overlay(alignment: .topTrailing) {
                    if on || count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18)
                            .background(Ink.action, in: Capsule()).overlay(Capsule().strokeBorder(Ink.base, lineWidth: 2))
                            .offset(x: 6, y: -6).accessibilityHidden(true)
                    }
                }
        }.buttonStyle(HoverButton(radius: 9))
            .help(on ? L("Paste queue on · click cards in paste order", "粘贴队列已开启 · 按粘贴顺序点选卡片") : L("Paste queue", "粘贴队列"))
            .accessibilityLabel(on ? L("Paste queue on, \(count) queued", "粘贴队列已开启，已排队 \(count) 项") : L("Paste queue", "粘贴队列"))
            .accessibilityAddTraits(.isToggle).accessibilityValue(on ? L("On", "开") : L("Off", "关"))
    }

    private var header: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    StashBadge(size: 30)
                    Text("Stash").font(.system(size: 18, weight: .bold))
                }.fixedSize()
                StashBadge(size: 30, label: "Stash")
            }.padding(.trailing, 5)
            SearchBar(model: model)
            ViewThatFits(in: .horizontal) {
                filterStrip(visible).fixedSize()
                filterStrip(compactFilters(limit: 4)).fixedSize()
                filterStrip(compactFilters(limit: 3)).fixedSize()
                filterStrip(compactFilters(limit: 2)).fixedSize()
                filterStrip(compactFilters(limit: 1)).fixedSize()
                typeMenu.padding(4).background(Ink.card, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Ink.line)).fixedSize()
            }.frame(maxWidth: .infinity, alignment: .leading)
            queueToggle
            Symbol("square.grid.2x2", Action.library.label, size: 34, shortcut: model.shortcutLabel(.library)) { model.launch(.library) }
            Symbol(Action.settings.icon, Action.settings.label, size: 34, shortcut: model.shortcutLabel(.settings)) { model.launch(.settings) }
        }.frame(height: 34)
    }

    private var showPausedEmptyState: Bool {
        model.historyPaused && model.items.isEmpty && model.query.isEmpty && model.filter == .all && model.pinboard == nil
    }

    private func boardChips(compact: Bool = false) -> some View {
        HStack(spacing: compact ? 4 : 8) {
            BoardChip(model: model, board: nil, compact: compact)
            ForEach(model.boards) { board in BoardChip(model: model, board: board, compact: compact) }
        }.fixedSize()
    }

    private var pinboards: some View {
        HStack(spacing: 10) {
            Text(L("Pinboards", "固定板")).foregroundStyle(Ink.muted).fixedSize()
            ViewThatFits(in: .horizontal) {
                boardChips()
                boardChips(compact: true)
                ScrollView(.horizontal) { boardChips() }.scrollIndicators(.hidden)
            }
            Button { model.startBoard(inLibrary: false) } label: {
                Image(systemName: "plus").font(.system(size: 11)).frame(width: 26, height: 26)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.muted.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            }.buttonStyle(HoverButton()).accessibilityLabel(L("New pinboard", "新建固定板"))
                .help(L("New pinboard", "新建固定板"))
            Spacer(minLength: 0)
            if model.historyPaused && !showPausedEmptyState {
                Button(action: model.resumeHistory) {
                    Label(L("History paused", "记录已暂停"), systemImage: "pause.circle.fill")
                        .foregroundStyle(Ink.orange).padding(.horizontal, 8).frame(height: 26)
                        .background(Ink.card, in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(HoverButton()).fixedSize()
                    .help(L("Resume clipboard history", "继续记录剪贴板"))
                    .accessibilityLabel(L("History paused. Resume clipboard history", "记录已暂停。继续记录剪贴板"))
            }
            if model.queuing && model.queue.isEmpty {
                Text(L("Click cards in paste order", "按粘贴顺序点选卡片")).foregroundStyle(Ink.orange).lineLimit(1)
            } else if model.queuing || !model.queue.isEmpty {
                Text(L("Queue", "队列") + " · \(model.queue.count)").foregroundStyle(Ink.orange)
                Symbol("xmark", L("Clear queue", "清空队列")) { model.queue.removeAll(); model.queuing = false }
            }
        }.frame(height: 28)
    }

    @ViewBuilder private var cards: some View {
        if model.items.isEmpty {
            let emptyBoard = model.query.isEmpty && model.filter == .all && model.pinboard != nil
            let empty = model.query.isEmpty && model.filter == .all && model.pinboard == nil
            ContentUnavailableView {
                if showPausedEmptyState {
                    Label(L("Clipboard history is paused", "剪贴板记录已暂停"), systemImage: "pause.circle")
                } else if emptyBoard {
                    Label(L("Nothing on this pinboard yet", "这个固定板还是空的"), systemImage: "pin")
                } else {
                    Label(empty ? L("Your Shelf is empty", "Shelf 还是空的") : L("No matches", "未找到结果"),
                          systemImage: empty ? "square.stack" : "magnifyingglass")
                }
            } description: {
                Text(showPausedEmptyState ? L("Screenshots still appear here. Only new copies will be saved after you resume.",
                                               "截图仍会保存在这里。恢复后只记录新复制的内容。")
                     : emptyBoard ? L("Drag cards here, or use Pinboards in a card’s menu.", "把卡片拖到这里，或在卡片菜单的“固定板”中添加。")
                     : empty ? L("Copy something or take a screenshot.", "复制内容或截取屏幕后会显示在这里。")
                     : model.query.isEmpty ? L("Try another filter or pinboard.", "试试其他筛选条件或固定板。")
                     : L("Try a different search.", "试试其他关键词。"))
                    .foregroundStyle(Ink.muted)
            } actions: {
                if showPausedEmptyState {
                    Button(L("Resume clipboard history", "继续记录剪贴板"), action: model.resumeHistory)
                        .buttonStyle(Primary())
                } else if !model.query.isEmpty {
                    Button(L("Clear search", "清除搜索")) { model.query = "" }
                        .buttonStyle(.plain).foregroundStyle(Ink.orange)
                } else if emptyBoard {
                    Button(L("Show Inbox", "显示收件箱")) { model.pinboard = nil }
                        .buttonStyle(.plain).foregroundStyle(Ink.orange)
                } else if !empty {
                    Button(L("Show all", "显示全部")) { model.filter = .all }
                        .buttonStyle(.plain).foregroundStyle(Ink.orange)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                            Card(model: model, item: item, index: index).frame(width: 204, height: 232).id(item.id)
                        }
                        if model.hasMore { Button(L("More", "更多")) { model.more() } }
                    }.padding(.bottom, 23).id("shelfStart")
                }.scrollIndicators(.visible).onChange(of: model.scrollTarget) { old, target in
                    if old.page != target.page { proxy.scrollTo("shelfStart", anchor: .leading) }
                    else if let id = target.selection { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func hint(_ key: String, _ name: String) -> some View {
        HStack(spacing: 4) {
            Text(key).fontWeight(.semibold).foregroundStyle(Ink.text)
            Text(name).foregroundStyle(Ink.muted)
        }.fixedSize()
    }

    private var pasteLabel: String? {
        if model.queueHeadDeleted { return nil }
        if let id = model.queue.first { return queueHead?.id == id ? queueHead?.label : nil }
        return model.selected.map { $0.kind.title + " · " + $0.source }
    }

    private var transferTitle: String {
        model.transfer.title(queued: !model.queue.isEmpty, deleted: model.queueHeadDeleted)
    }

    private var pasteHint: some View {
        hint("Return", transferTitle.lowercased())
    }

    @ViewBuilder private var previewButton: some View {
        if let selected = model.selected, selected.kind == .link {
            WebPreviewButton(item: selected, previews: model.store.linkPreviews, inShelf: true)
                .buttonStyle(.plain)
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if model.selection != nil || !model.queue.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        pasteHint
                        if !model.queueHeadDeleted { hint("⌥ Return", model.transfer.plain) }
                        if let selected = model.selected {
                            hint("Space", L("Quick Look", "预览"))
                            hint("⌘ 1–9", model.transfer.quick)
                            if selected.kind.isPicture { hint("⌘ E", L("annotate capture", "标注截图")) }
                            previewButton
                        }
                    }.fixedSize()
                    HStack(spacing: 14) {
                        pasteHint
                        if model.selection != nil { hint("Space", L("Quick Look", "预览")) }
                        previewButton
                    }.fixedSize()
                    if let item = model.selected, model.store.linkPreviews.canRequest(item) {
                        HStack(spacing: 14) {
                            hint("Space", L("Quick Look", "预览"))
                            previewButton
                        }.fixedSize()
                        previewButton
                    }
                    pasteHint
                    Color.clear.frame(width: 0)
                }
                Spacer(minLength: 4)
                if model.transfer == .copy {
                    Button(L("Enable paste…", "启用粘贴…"), action: model.enablePaste)
                        .buttonStyle(.plain).fixedSize().foregroundStyle(Ink.orange)
                        .help(L("Open Accessibility settings to paste back into other apps.", "打开辅助功能设置，以便直接粘贴回原应用。"))
                }
                if let pasteLabel {
                    ViewThatFits(in: .horizontal) {
                        Text(pasteLabel).lineLimit(1).frame(maxWidth: 200, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false).help(pasteLabel)
                        if model.queue.isEmpty && model.selected?.kind == .link {
                            Color.clear.frame(width: 0)
                        }
                    }.layoutPriority(model.queue.isEmpty && model.selected?.kind == .link ? -1 : 0)
                }
                Button { if let item = model.nextForTransfer() { model.act(.paste, item) } } label: {
                    HStack(spacing: 8) {
                        Text(transferTitle)
                        Image(systemName: "return").font(.system(size: 11, weight: .semibold))
                    }.fixedSize()
                }.buttonStyle(Primary()).fixedSize()
            }
        }.font(.system(size: 12)).frame(height: 30)
            // Resolve the label outside body, even when the head is filtered out.
            .task(id: model.queue.first) {
                guard !model.queue.isEmpty, let next = model.next else { queueHead = nil; return }
                queueHead = (next.id, next.kind.title + " · " + next.source)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.top, 20)
            pinboards.padding(.top, 14)
            cards.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, 13)
            Rectangle().fill(Ink.line).frame(height: 1).padding(.top, 13)
            footer.padding(.top, 12).padding(.bottom, 15)
        }
        .padding(.horizontal, 24)
        .font(.system(size: 12)).foregroundStyle(Ink.text).background(Ink.base)
        .sheet(item: model.boardEditor(inLibrary: false)) { board in BoardEdit(model: model, board: board) }
    }
}
