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

enum TransferMode {
    case paste, copy

    func title(queued: Bool = false) -> String {
        switch self {
        case .paste: queued ? L("Paste next", "粘贴队首") : L("Paste", "粘贴")
        case .copy: queued ? L("Copy next", "复制队首") : L("Copy", "复制")
        }
    }
    var plain: String { self == .copy ? L("copy as plain text", "复制纯文本") : L("paste as plain text", "纯文本粘贴") }
    var quick: String { self == .copy ? L("quick copy", "快速复制") : L("quick paste", "快速粘贴") }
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
    private let fileSource = FileDragSource()
    private var fileDrop: (token: Data, drag: Drag)?
    @Published var hasMore = false
    @Published var transfer = TransferMode.paste
    var enablePaste: () -> Void = {}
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
        if let pending = fileDrop, data == pending.token {
            fileDrop = nil
            drop(pending.drag.item, on: board, removing: pending.drag.origin)
            return
        }
        guard let drag = try? JSONDecoder().decode(Drag.self, from: data), drag.session == dragSession else { return }
        drop(drag.item, on: board, removing: drag.origin)
    }

    private func drag(for item: Entry) -> Drag {
        let origin: UUID?
        if case .board(let id) = filter { origin = id } else { origin = nil }
        return Drag(session: dragSession, item: item.id, origin: origin)
    }

    /// AppKit represents each file in a group as a separate dragging item. Only an
    /// opaque one-use token crosses the process boundary, never the board or session ID.
    func fileWriters(_ item: Entry) -> [NSPasteboardItem] {
        fileDrop = nil
        guard item.kind == .file, let data = try? Data(contentsOf: store.url(item)),
              let files = try? JSONDecoder().decode([URL].self, from: data),
              !files.isEmpty, files.allSatisfy(\.isFileURL) else { return [] }
        let token = Data(UUID().uuidString.utf8)
        var writers = [NSPasteboardItem]()
        for file in files {
            let writer = NSPasteboardItem()
            guard writer.setString(file.absoluteString, forType: .fileURL) else { return [] }
            if writers.isEmpty {
                guard writer.setData(token, forType: .init(Self.dragType)) else { return [] }
            }
            writers.append(writer)
        }
        fileDrop = (token, drag(for: item))
        return writers
    }

    func dragFiles(_ item: Entry) {
        guard !fileSource.active else { return }
        guard let event = NSApp.currentEvent, event.type == .leftMouseDragged,
              let view = event.window?.contentView else { return }
        let writers = fileWriters(item)
        guard !writers.isEmpty, let token = fileDrop?.token else {
            failed(L("Unable to drag these files. Use Copy or Paste.", "无法拖出这些文件，请使用复制或粘贴。"))
            return
        }
        let point = view.convert(event.locationInWindow, from: nil)
        let rect = CGRect(x: point.x - 20, y: point.y - 20, width: 40, height: 40)
        let icon = NSImage(systemSymbolName: "doc.fill", accessibilityDescription: Kind.file.title)
        let items = writers.map { writer in
            let dragging = NSDraggingItem(pasteboardWriter: writer)
            dragging.setDraggingFrame(rect, contents: icon)
            return dragging
        }
        fileSource.active = true
        fileSource.ended = { [weak self] in
            // SwiftUI may finish loading the board's representation after mouse-up.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if self?.fileDrop?.token == token { self?.fileDrop = nil }
            }
        }
        let session = view.beginDraggingSession(with: items, event: event, source: fileSource)
        session.draggingFormation = .stack
    }

    func provider(_ item: Entry) -> NSItemProvider {
        let drag = drag(for: item)
        let url = store.url(item)
        let provider: NSItemProvider
        if item.kind.isPicture || item.kind == .recording {
            provider = NSItemProvider(contentsOf: url) ?? NSItemProvider(object: url as NSURL)
            provider.suggestedName = item.title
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

@MainActor
private final class FileDragSource: NSObject, NSDraggingSource {
    var active = false
    var ended: (() -> Void)?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        active = false
        ended?()
        ended = nil
    }
}

extension View {
    @MainActor @ViewBuilder
    func entryDrag(_ item: Entry, model: Browser) -> some View {
        if item.kind == .file {
            simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in model.dragFiles(item) })
                .help(L("Drag all files or press Return to paste them.", "拖出全部文件，或按回车粘贴全部文件。"))
        } else {
            onDrag { model.provider(item) }
        }
    }
}
