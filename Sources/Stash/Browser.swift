import SwiftUI
import UniformTypeIdentifiers

enum Action: String, CaseIterable {
    case shelf, region, window, display, scroll, record, text, translate, selection, input
    case library, pause, skip, settings, edit, preview, pin, pasteNext

    var label: String {
        switch self {
        case .shelf: L("Show Shelf", "显示 Shelf")
        case .region: L("Capture area", "区域截图")
        case .window: L("Capture window", "窗口截图")
        case .display: L("Capture screen", "全屏截图")
        case .scroll: L("Scrolling capture", "滚动截图")
        case .record: L("Record screen", "录制屏幕")
        case .text: L("Grab text", "屏幕取字")
        case .translate: L("Translate area", "截图翻译")
        case .selection: L("Translate selection", "划词翻译")
        case .input: L("Translate text", "输入翻译")
        case .library: L("Open Library", "打开资料库")
        case .pause: L("Pause history", "暂停记录")
        case .skip: L("Ignore next copy", "忽略下一次复制")
        case .settings: L("Settings…", "设置…")
        case .edit: L("Annotate", "标注")
        case .preview: L("Quick Look", "快速预览")
        case .pin: L("Pin on screen", "悬浮固定")
        case .pasteNext: L("Paste next", "粘贴下一条")
        }
    }
    var icon: String {
        switch self {
        case .shelf: "rectangle.bottomthird.inset.filled"
        case .region: "viewfinder"
        case .window: "macwindow"
        case .display: "display"
        case .scroll: "arrow.up.and.down.square"
        case .record: "record.circle"
        case .text: "text.viewfinder"
        case .translate: "character.bubble"
        case .selection: "selection.pin.in.out"
        case .input: "keyboard"
        case .library: "square.grid.2x2"
        case .pause: "pause.circle"
        case .skip: "forward.end"
        case .settings: "slider.horizontal.3"
        case .edit: "pencil"
        case .preview: "eye"
        case .pin: "pin"
        case .pasteNext: "list.number"
        }
    }
}

enum ItemAction {
    case paste, plain, copy, edit, pin, translate, ocr, save, preview, delete, share
}

enum Filter: Hashable {
    case all, captures, clipboard, text, links, colors, files, recordings, translations, favorites
    case board(UUID), source(String), ocr

    var label: String {
        switch self {
        case .all: L("All", "全部")
        case .captures: L("Captures", "截图")
        case .clipboard: L("Clipboard", "剪贴板")
        case .text: L("Text", "文本")
        case .links: L("Links", "链接")
        case .colors: L("Colors", "颜色")
        case .files: L("Files", "文件")
        case .recordings: L("Recordings", "录屏")
        case .translations: L("Translations", "译文")
        case .favorites: L("Favorites", "收藏")
        case .source(let s): s
        case .ocr: L("Text in image", "含识别文字")
        case .board: L("Pinboard", "固定板")
        }
    }
}

@MainActor
final class Browser: ObservableObject {
    let store: History
    @Published var query = "" { didSet { if oldValue != query { reload(reset: true) } } }
    @Published var filter = Filter.all { didSet { if oldValue != filter { reload(reset: true) } } }
    @Published private(set) var items: [Entry] = []
    @Published var selection: UUID?
    @Published var boards: [Board] = []
    @Published private(set) var counts = [Filter: Int]()
    @Published var queue: [UUID] = []
    @Published var queuing = false
    @Published var multi = Set<UUID>()
    @Published var editingBoard: Board? {
        didSet { if editingBoard == nil { pinOnSave = nil } }
    }
    private var pinOnSave: UUID?
    private var boardInLibrary = false
    static let dragType = "com.hedeqiang.stash.entry"
    private let dragSession = UUID()
    private struct Drag: Codable {
        let session: UUID
        let item: UUID
        let origin: UUID?
    }
    @Published var hasMore = false
    @Published var message = ""
    var library = false
    var launch: (Action) -> Void = { _ in }
    var act: (ItemAction, Entry) -> Void = { _, _ in }
    var failed: (String) -> Void = { _ in }
    var onChange: () -> Void = {}
    var selected: Entry? { items.first { $0.id == selection } }
    var next: Entry? {
        while let first = queue.first {
            if let entry = try? store.item(first) { return entry }
            queue.removeFirst()
        }
        return selected
    }
    private var count = 100
    init(_ store: History) { self.store = store; reload(reset: true) }

    func reload(reset: Bool = false) {
        do {
            boards = try store.boards()
            let totals = try store.counts()
            if counts != totals { counts = totals }
            if reset { count = library ? 500 : 100; multi.removeAll() }
            let filtered = try store.list(query, limit: count + 1, filter: filter)
            hasMore = filtered.count > count
            items = Array(filtered.prefix(count))
            if !multi.isEmpty { multi.formIntersection(items.map(\.id)) }
            if reset || !items.contains(where: { $0.id == selection }) {
                selection = items.first(where: { multi.contains($0.id) })?.id ?? items.first?.id
            }
        } catch { failed(error.localizedDescription) }
    }

    func more() { count += 500; reload() }

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        multi.removeAll()
        guard let index = items.firstIndex(where: { $0.id == selection }) else {
            selection = items.first?.id
            return
        }
        if index + step >= items.count && hasMore { more() }
        selection = items[max(0, min(index + step, items.count - 1))].id
    }

    func choose(_ item: Entry) {
        library = false
        multi.removeAll()
        selection = item.id
        if queuing { enqueue(item) }
    }

    func chooseInLibrary(_ item: Entry, extending: Bool = NSEvent.modifierFlags.contains(.command)) {
        library = true
        guard extending else {
            selection = item.id
            multi = [item.id]
            return
        }
        if multi.isEmpty, let selection { multi.insert(selection) }
        if multi.remove(item.id) != nil {
            // Keep the detail pane and delete action on a remaining selection.
            if selection == item.id { selection = items.first(where: { multi.contains($0.id) })?.id }
        } else {
            multi.insert(item.id)
            selection = item.id
        }
    }

    func enqueue(_ item: Entry) {
        if queue.contains(item.id) { queue.removeAll { $0 == item.id } }
        else { queue.append(item.id) }
    }

    func modify(_ item: Entry, _ change: (inout Entry) -> Void) {
        do {
            guard var current = try store.item(item.id) else { return }
            change(&current)
            try store.update(current)
            reload()
            onChange()
        } catch { failed(error.localizedDescription) }
    }

    func startBoard(_ board: Board? = nil, pinning item: Entry? = nil, inLibrary: Bool) {
        pinOnSave = item?.id
        boardInLibrary = inLibrary
        editingBoard = board ?? Board(name: "", color: 0)
    }

    func boardEditor(inLibrary: Bool) -> Binding<Board?> {
        Binding(get: { self.boardInLibrary == inLibrary ? self.editingBoard : nil },
                set: { if self.boardInLibrary == inLibrary { self.editingBoard = $0 } })
    }

    func board(_ board: Board, remove: Bool = false) {
        do {
            if remove {
                try store.removeBoard(board.id)
                if filter == .board(board.id) { filter = .all }
            } else {
                try store.save(board, pinning: editingBoard?.id == board.id ? pinOnSave : nil)
            }
            editingBoard = nil
            reload()
        } catch { failed(error.localizedDescription) }
    }

    func drop(_ id: UUID, on board: Board?, removing sourceBoard: UUID? = nil) {
        guard board != nil || sourceBoard != nil else { return }
        if let board, !boards.contains(where: { $0.id == board.id }) { return }
        guard let item = try? store.item(id) else { return }
        modify(item) { current in
            if let board { current.boards.insert(board.id) }
            else if let sourceBoard { current.boards.remove(sourceBoard) }
        }
    }

    func acceptDrop(_ data: Data, on board: Board?) {
        guard let drag = try? JSONDecoder().decode(Drag.self, from: data), drag.session == dragSession else { return }
        drop(drag.item, on: board, removing: drag.origin)
    }

    func provider(_ item: Entry) -> NSItemProvider {
        let origin: UUID?
        if case .board(let id) = filter { origin = id } else { origin = nil }
        let drag = Drag(session: dragSession, item: item.id, origin: origin)
        let url = store.url(item)
        let provider: NSItemProvider
        if item.kind.isPicture || item.kind == .recording {
            provider = NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
            provider.suggestedName = item.title
        } else if item.kind == .file, let data = try? Data(contentsOf: url),
                  let file = (try? JSONDecoder().decode([URL].self, from: data))?.first {
            provider = NSItemProvider(object: file as NSURL)
        } else if item.kind == .link, let link = URL(string: item.text) {
            provider = NSItemProvider(object: link as NSURL)
        } else {
            provider = NSItemProvider(object: item.text as NSString)
            if item.kind == .rich {
                provider.registerDataRepresentation(forTypeIdentifier: UTType.rtf.identifier, visibility: .all) { done in
                    done(try? Data(contentsOf: url), nil)
                    return nil
                }
            }
        }
        provider.registerDataRepresentation(forTypeIdentifier: Self.dragType, visibility: .ownProcess) { done in
            do { done(try JSONEncoder().encode(drag), nil) } catch { done(nil, error) }
            return nil
        }
        return provider
    }
}
