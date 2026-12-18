import SwiftUI

typealias Local<Value> = SwiftUI.State<Value>
enum Ink {
    static let orange = Color(red: 1, green: 0.47, blue: 0.24)
    static let action = Color(red: 0.79, green: 0.30, blue: 0.11)
    static let base = Color(white: 0.075)
    static let card = Color(white: 0.115)
    static let fill = Color.white.opacity(0.055)
    static let line = Color.white.opacity(0.12)
    static let dots: [Color] = [.blue, .yellow, .mint, .pink, .purple, .orange]
}

extension Kind {
    var tint: Color {
        switch self {
        case .image, .screenshot: Ink.orange
        case .link: .init(red: 0.55, green: 0.71, blue: 1)
        case .recording: .yellow
        case .translation: .cyan
        case .code: .mint
        case .color: .pink
        default: .white.opacity(0.82)
        }
    }
}

struct Symbol: View {
    let name: String
    let label: String
    var active = false
    let perform: () -> Void
    init(_ name: String, _ label: String, active: Bool = false, _ perform: @escaping () -> Void) {
        self.name = name; self.label = label; self.active = active; self.perform = perform
    }
    var body: some View {
        Button(action: perform) {
            Image(systemName: name).frame(width: 26, height: 26).contentShape(Rectangle())
                .background(active ? Ink.action : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

struct Primary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 30)
            .background(Ink.action.opacity(configuration.isPressed ? 0.65 : 1), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SearchBar: View {
    @ObservedObject var model: Browser
    var inLibrary = false
    @FocusState var focused: Bool
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(L("Search, even text in images", "搜索内容或图片中的文字"), text: $model.query)
                .textFieldStyle(.plain).focused($focused)
                .onReceive(NotificationCenter.default.publisher(for: .init("FocusStashSearch"))) { notification in
                    if (notification.object as? Bool) == inLibrary { focused = true }
                }
            if !model.query.isEmpty {
                Symbol("xmark.circle.fill", L("Clear", "清除")) { model.query = "" }
            }
        }.padding(.horizontal, 10).frame(minWidth: 150, idealWidth: 258, maxWidth: 315).frame(height: 32)
            .background(Ink.fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Ink.orange : Ink.line))
    }
}

struct EntryPreview: View {
    let item: Entry
    let store: History
    var full = false

    var color: Color {
        var s = item.text.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst().description
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let n = Int(s.prefix(6), radix: 16) ?? 0
        return Color(red: Double(n >> 16) / 255, green: Double(n >> 8 & 255) / 255, blue: Double(n & 255) / 255)
    }
    @ViewBuilder var body: some View {
        ZStack {
            Ink.fill
            switch item.kind {
            case .screenshot, .image:
                if let image = NSImage(contentsOf: full ? store.url(item) : store.url(item, "thumb.png")) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else { Image(systemName: "photo") }
            case .color:
                color
                Text(item.text).monospaced().padding(6).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
            case .link:
                VStack(alignment: .leading) {
                    Image(systemName: "link").frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(item.kind.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                    Text(URL(string: item.text)?.host ?? item.title).bold().lineLimit(1)
                    Text(item.text).lineLimit(1)
                }.padding(10).foregroundStyle(item.kind.tint)
            case .recording:
                if let image = NSImage(contentsOf: store.url(item, "thumb.png")) {
                    Image(nsImage: image).resizable().scaledToFit()
                }
                Image(systemName: "play.circle.fill").font(.largeTitle).shadow(radius: 5)
            case .file:
                VStack {
                    Image(systemName: "doc.fill").font(.title)
                    Text(URL(fileURLWithPath: item.title).lastPathComponent).lineLimit(2)
                }.padding()
            case .code:
                Color.black.opacity(0.5)
                Text(String(item.text.prefix(600))).monospaced().foregroundStyle(.mint).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
            case .translation:
                VStack(alignment: .leading, spacing: 9) {
                    Text(String(item.original.prefix(240))).foregroundStyle(.secondary).lineLimit(3)
                        .padding(.leading, 9).overlay(alignment: .leading) { Rectangle().fill(.secondary).frame(width: 2) }
                    Text(String(item.text.prefix(300))).layoutPriority(1)
                }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            default:
                Text(String(item.text.prefix(600))).lineSpacing(3).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct Card: View {
    @ObservedObject var model: Browser
    let item: Entry
    var index: Int? = nil
    private var age: String {
        let seconds = max(0, Int(-item.date.timeIntervalSinceNow))
        if seconds < 60 { return L("Just now", "刚刚") }
        if seconds < 3600 { return "\(seconds / 60)" + L(" min", " 分钟") }
        if seconds < 86400 { return "\(seconds / 3600)" + L(" h", " 小时") }
        return item.date.formatted(.dateTime.month().day())
    }
    var selected: Bool { item.id == model.selection || (index == nil && model.multi.contains(item.id)) }
    private func choose() {
        if index == nil { model.chooseInLibrary(item) }
        else { model.choose(item) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if index != nil {
                HStack {
                    Text(item.kind.title.uppercased()).fontWeight(.bold).tracking(0.6).foregroundStyle(item.kind.tint)
                    Spacer()
                    if item.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    if let number = model.queue.firstIndex(of: item.id) {
                        Text("\(number+1)").bold().padding(.horizontal, 6).background(Ink.action, in: Capsule())
                    } else { Text(age).foregroundStyle(.secondary) }
                }.font(.system(size: 10)).lineLimit(1)
            }
            EntryPreview(item: item, store: model.store)
                .frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(-1)
            if index == nil { Text(item.title).fontWeight(.medium).lineLimit(1) }
            HStack {
                if index == nil { Text(item.kind.title).foregroundStyle(item.kind.tint) }
                Text(item.source)
                if index == nil { Text(item.date, style: .time) }
                else if !item.detail.isEmpty { Text("· " + item.detail) }
                Spacer(minLength: 0)
                if let index, index < 9 { Text("⌘\(index + 1)") }
            }.font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }.padding(11).background(Ink.card, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(selected ? Ink.orange : Ink.line, lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.act(.paste, item) }
            .simultaneousGesture(TapGesture().onEnded { choose() })
            .onDrag { model.provider(item) }
            .contextMenu { ItemMenu(model: model, item: item, inLibrary: index == nil) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.kind.title) · \(item.title) · \(item.source)")
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
            .accessibilityAction { choose() }
    }
}

struct ItemMenu: View {
    @ObservedObject var model: Browser
    let item: Entry
    var inLibrary = true
    var body: some View {
        Button(L("Paste", "粘贴")) { model.act(.paste, item) }
        Button(L("Copy", "复制")) { model.act(.copy, item) }
        Button(Action.preview.label) { model.act(.preview, item) }
        Button(model.queue.contains(item.id) ? L("Remove from queue", "移出队列") : L("Queue for pasting", "加入粘贴队列")) { model.enqueue(item) }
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
        Button(item.favorite ? L("Unfavorite", "取消收藏") : L("Favorite", "收藏")) { model.modify(item) { $0.favorite.toggle() } }
        Menu(L("Pinboards", "固定板")) {
            ForEach(model.boards) { board in
                Button((item.boards.contains(board.id) ? "✓ " : "") + board.name) {
                    model.modify(item) { e in
                        if e.boards.contains(board.id) { e.boards.remove(board.id) } else { e.boards.insert(board.id) }
                    }
                }
            }
            Button(L("New pinboard…", "新建固定板…")) { model.startBoard(pinning: item, inLibrary: inLibrary) }
        }
        Button(L("Delete…", "删除…"), role: .destructive) { model.act(.delete, item) }
    }
}

struct BoardEdit: View {
    @ObservedObject var model: Browser
    @Local var board: Board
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
                    Button(L("Delete", "删除"), role: .destructive) { model.board(board, remove: true) }
                }
                Spacer()
                Button(L("Cancel", "取消")) { model.editingBoard = nil }.keyboardShortcut(.cancelAction)
                Button(L("Save", "保存")) { model.board(board) }.keyboardShortcut(.defaultAction)
                    .disabled(board.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 320)
    }
}

struct BoardChip: View {
    @ObservedObject var model: Browser
    let board: Board?
    var inLibrary = false
    var filter: Filter { board.map { .board($0.id) } ?? .all }
    var body: some View {
        Button { model.filter = filter } label: {
            HStack(spacing: 6) {
                if let board { Circle().fill(Ink.dots[board.color % Ink.dots.count]).frame(width: 7) }
                Text(board?.name ?? L("Inbox", "收件箱")).lineLimit(1)
                if inLibrary { Spacer(minLength: 0) }
                if model.filter == filter { Image(systemName: "checkmark").font(.caption) }
            }.padding(.horizontal, 10).frame(height: 26).contentShape(Rectangle())
                .background(model.filter == filter ? Color.white.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain)
            .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
            .contextMenu { if let board { Button(L("Edit pinboard…", "编辑固定板…")) { model.startBoard(board, inLibrary: inLibrary) } } }
            .onDrop(of: [Browser.dragType], isTargeted: nil) { providers in
                guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(Browser.dragType) }) else { return false }
                provider.loadDataRepresentation(forTypeIdentifier: Browser.dragType) { data, _ in
                    if let data { Task { @MainActor in model.acceptDrop(data, on: board) } }
                }
                return true
            }
    }
}

struct Shelf: View {
    @ObservedObject var model: Browser
    let filters: [Filter] = [.all, .captures, .text, .links, .colors, .files, .recordings, .translations, .favorites]
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "viewfinder").bold().frame(width: 30, height: 30).background(Ink.action, in: RoundedRectangle(cornerRadius: 8))
                Text("Stash").font(.system(size: 17, weight: .bold))
                SearchBar(model: model)
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(filters, id: \.self) { filter in
                            Button { model.filter = filter } label: {
                                HStack(spacing: 5) {
                                    Text(filter.label)
                                    if model.filter == filter { Text("\(model.items.count)" + (model.hasMore ? "+" : "")).foregroundStyle(Ink.orange) }
                                }.padding(.horizontal, 10).frame(height: 26).contentShape(Rectangle())
                                    .background(model.filter == filter ? Color.white.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                        }
                    }.padding(3).background(Ink.fill, in: RoundedRectangle(cornerRadius: 8))
                }.scrollIndicators(.hidden)
                Menu {
                    ForEach(filters, id: \.self) { filter in
                        Button((model.filter == filter ? "✓ " : "") + filter.label) { model.filter = filter }
                    }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 21)
                    .accessibilityLabel(L("Filter by type", "按类型筛选"))
                Symbol("list.number", L("Paste queue", "粘贴队列"), active: model.queuing) { model.queuing.toggle() }
                Symbol(Action.library.icon, Action.library.label) { model.launch(.library) }
                Symbol(Action.settings.icon, Action.settings.label) { model.launch(.settings) }
            }.frame(height: 34)
            HStack {
                Text(L("Pinboards", "固定板")).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    HStack(spacing: 3) {
                        BoardChip(model: model, board: nil)
                        ForEach(model.boards) { board in BoardChip(model: model, board: board) }
                        Symbol("plus", L("New pinboard", "新建固定板")) { model.startBoard(inLibrary: false) }
                    }
                }.scrollIndicators(.hidden)
                if model.queuing || !model.queue.isEmpty {
                    Text(L("Queue", "队列") + " · \(model.queue.count)").foregroundStyle(Ink.orange)
                    Symbol("xmark", L("Clear queue", "清空队列")) { model.queue.removeAll(); model.queuing = false }
                }
            }.frame(height: 28)
            if model.items.isEmpty {
                let empty = model.query.isEmpty && model.filter == .all
                ContentUnavailableView(empty ? L("Your Shelf is empty", "Shelf 还是空的") : L("No matches", "未找到结果"),
                                       systemImage: "square.stack", description: Text(empty ? L("Copy something or take a screenshot.", "复制内容或截取屏幕后会显示在这里。") : L("Try a different search or select All.", "试试其他关键词，或选择全部类型。")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 14) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                                Card(model: model, item: item, index: index).frame(width: 204, height: 221).id(item.id)
                            }
                            if model.hasMore { Button(L("More", "更多")) { model.more() } }
                        }.padding(.vertical, 2)
                    }.onChange(of: model.selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
            Divider()
            HStack(spacing: 16) {
                Text(L("↩  Paste", "↩  粘贴"))
                Text(L("⌥↩  Plain text", "⌥↩  纯文本"))
                Text(L("Space  Quick Look", "空格  预览"))
                Text(L("⌘1–9  Quick paste", "⌘1–9  快速粘贴"))
                if model.selected?.kind.isPicture == true { Text("⌘E  " + Action.edit.label) }
                Spacer()
                Text(model.message).lineLimit(1)
                if model.selection != nil || !model.queue.isEmpty {
                    Button(model.queue.isEmpty ? L("Paste  ↩", "粘贴  ↩") : L("Paste next  ↩", "粘贴队首  ↩")) { if let item = model.next { model.act(.paste, item) } }.buttonStyle(Primary())
                }
            }.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 24).padding(.vertical, 17)
        .font(.system(size: 12)).foregroundStyle(.white).background(Ink.base)
        .environment(\.colorScheme, .dark)
        .sheet(item: model.boardEditor(inLibrary: false)) { board in BoardEdit(model: model, board: board) }
    }
}
