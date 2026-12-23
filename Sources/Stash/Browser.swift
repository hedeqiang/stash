import Combine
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
        case .selection: "text.cursor"
        case .input: "keyboard"
        case .library: "square.grid.2x2"
        case .pause: "pause.circle"
        case .skip: "forward.end"
        case .settings: "slider.horizontal.3"
        case .edit: "pencil"
        case .preview: "eye"
        case .pin: "pip"
        case .pasteNext: "list.number"
        }
    }
}

enum ItemAction {
    case paste, plain, copy, edit, pin, translate, ocr, save, preview, delete, share
}

enum Filter: Hashable {
    case all, captures, clipboard, text, links, colors, files, recordings, translations, favorites
    case board(UUID), source(String), ocr, smart(SmartFilter)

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
        case .smart(let rule): rule.name
        case .ocr: L("Text in image", "含识别文字")
        case .board: L("Pinboard", "固定板")
        }
    }

    /// Captures are everything Stash or the screen produced as media: screenshots,
    /// recordings and copied images. Clipboard is every other copy except
    /// translations, so no item counts in both groups.
    static let captureKinds: [Kind] = [.screenshot, .image, .recording]
    static let typeFilters: [Filter] = [.captures, .clipboard, .text, .links, .colors, .files, .recordings, .translations]

    var kinds: [Kind]? {
        switch self {
        case .captures: Self.captureKinds
        case .clipboard: Kind.allCases.filter { !Self.captureKinds.contains($0) && $0 != .translation }
        case .text: Kind.allCases.filter(\.isText)
        case .links: [.link]
        case .colors: [.color]
        case .files: [.file]
        case .recordings: [.recording]
        case .translations: [.translation]
        default: nil
        }
    }

    /// Type totals from per-kind counts. Empty groups are left out.
    static func totals(_ kinds: [Kind: Int]) -> [Filter: Int] {
        var values = [Filter: Int]()
        let all = kinds.values.reduce(0, +)
        if all > 0 { values[.all] = all }
        for filter in typeFilters {
            let count = filter.kinds?.reduce(0) { $0 + kinds[$1, default: 0] } ?? 0
            if count > 0 { values[filter] = count }
        }
        return values
    }
}

enum TransferMode {
    case paste, copy

    func title(queued: Bool = false, deleted: Bool = false) -> String {
        if deleted { return L("Remove deleted item", "移除失效队首") }
        return switch self {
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
    private var switchingScope = false
    @Published var query = "" { didSet { if !switchingScope && oldValue != query { reload(reset: true) } } }
    @Published var filter = Filter.all { didSet { if !switchingScope && oldValue != filter { reload(reset: true) } } }
    /// The Shelf's pinboard scope. Its type segments filter within this board.
    @Published var pinboard: UUID? { didSet { if !switchingScope && oldValue != pinboard { reload(reset: true) } } }
    @Published private(set) var items: [Entry] = []
    @Published var selection: UUID?

    // The first result can survive a search or a Shelf reopen. Observing
    // selection alone would leave it highlighted outside the viewport.
    struct ScrollTarget: Equatable {
        let page: UInt
        let selection: UUID?
    }
    private var pageRevision: UInt = 0
    var scrollTarget: ScrollTarget { ScrollTarget(page: pageRevision, selection: selection) }
    @Published var boards: [Board] = []
    @Published private(set) var counts = [Filter: Int]()
    /// Shelf segment totals for the current pinboard and search.
    @Published private(set) var scopedCounts = [Filter: Int]()
    @Published var queue: [UUID] = [] {
        didSet { if queueHeadDeleted && oldValue.first != queue.first { queueHeadDeleted = false } }
    }
    @Published private(set) var queueHeadDeleted = false
    @Published var queuing = false
    @Published var searchFocused = false
    @Published var multi = Set<UUID>()
    private var rangeAnchor: UUID?
    private var preferredColumn: Int?
    var libraryColumns = 1 {
        didSet { if oldValue != libraryColumns { preferredColumn = nil } }
    }
    @Published var editingFilter: SmartFilter?
    @Published var editingBoard: Board? {
        didSet { if editingBoard == nil { pinOnSave = [] } }
    }
    private var pinOnSave = [UUID]()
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
    @Published var historyPaused = false
    var resumeHistory: () -> Void = {}
    var enablePaste: () -> Void = {}
    /// Fixed per instance. The Shelf and the Library each own one Browser.
    var library: Bool
    /// The Library's context menu queues items on the Shelf's paste queue.
    weak var pasteQueue: Browser?
    var queueOwner: Browser { pasteQueue ?? self }
    var shortcutLabel: (Action) -> String? = { _ in nil }
    var launch: (Action) -> Void = { _ in }
    var act: (ItemAction, Entry) -> Void = { _, _ in }
    var failed: (String) -> Void = { _ in }
    /// Confirms a command that has no visible result in this window.
    var announce: (String) -> Void = { _ in }
    var onChange: () -> Void = {}
    var selected: Entry? { items.first { $0.id == selection } }
    // Keep a deleted head as a placeholder until the next explicit gesture.
    // Otherwise a global paste shortcut could silently send a different item.
    func itemsDeletedFromQueue(_ ids: Set<UUID>) {
        guard let head = queue.first else { return }
        if ids.contains(head) { queueHeadDeleted = true }
        queue.removeAll { $0 != head && ids.contains($0) }
    }

    // Resolving the footer label must never advance the paste queue.
    var next: Entry? { try? lookupNext() }

    private func lookupNext() throws -> Entry? {
        guard let head = queue.first else { return selected }
        return queueHeadDeleted ? nil : try store.item(head)
    }

    /// Shared by Return and the window's primary button. Quick Look owns a separate target.
    func performDefault(plain: Bool = false) {
        if library && multi.count > 1 {
            if !plain { queueSelection() }
        } else if let target = library ? selected : nextForTransfer() {
            act(plain ? .plain : .paste, target)
        }
    }

    func nextForTransfer() -> Entry? {
        do {
            let entry = try lookupNext()
            if !queue.isEmpty && entry == nil {
                queue.removeFirst()
                failed(L("The first queued item was deleted. Nothing was copied or pasted.",
                         "队首条目已删除，本次未复制或粘贴。"))
            }
            return entry
        } catch {
            failed(error.localizedDescription)
            return nil
        }
    }
    private var count = 100
    private var previewSearch: AnyCancellable?
    init(_ store: History, library: Bool = false) {
        self.store = store
        self.library = library
        reload(reset: true)
        previewSearch = store.linkPreviews.searchChanged.sink { [weak self] in
            guard let self, !query.isEmpty else { return }
            let matches = self.store.linkPreviews.matches(query)
            if matches != previewMatches { reload() }
        }
    }
    private var previewMatches = [UUID]()

    // Shelf starts from the newest page. Changing both fields independently
    // would first fetch an intermediate scope the user never sees.
    func openShelf() {
        switchingScope = true
        if filter != .all { filter = .all }
        if pinboard != nil { pinboard = nil }
        if !query.isEmpty { query = "" }
        switchingScope = false
        reload(reset: true)
    }

    func reload(reset: Bool = false) {
        do {
            let savedBoards = try store.boards()
            if boards != savedBoards { boards = savedBoards }
            // Another window can remove the board this one is showing.
            switchingScope = true
            if let id = pinboard, !savedBoards.contains(where: { $0.id == id }) { pinboard = nil }
            if case .board(let id) = filter, !savedBoards.contains(where: { $0.id == id }) { filter = .all }
            switchingScope = false
            let totals = try store.counts()
            if counts != totals { counts = totals }
            previewMatches = store.linkPreviews.matches(query)
            if !library {
                let scoped = query.isEmpty && pinboard == nil
                    ? totals : try store.scopedCounts(query, board: pinboard, previewMatches: previewMatches)
                if scopedCounts != scoped { scopedCounts = scoped }
            }
            if reset {
                count = library ? 500 : 100
                if !multi.isEmpty { multi.removeAll() }
                resetNavigation()
            }
            let filtered = try store.list(query, limit: count + 1, filter: filter, board: pinboard,
                                          previewMatches: previewMatches)
            if hasMore != (filtered.count > count) { hasMore = filtered.count > count }
            if reset { pageRevision &+= 1 }
            items = Array(filtered.prefix(count))
            if !multi.isEmpty { multi.formIntersection(items.map(\.id)) }
            if reset || !items.contains(where: { $0.id == selection }) {
                resetNavigation()
                let next = multi.isEmpty ? items.first?.id : items.first(where: { multi.contains($0.id) })?.id
                if selection != next { selection = next }
            }
        } catch {
            switchingScope = false
            // Return and the numbered shortcuts must never send results from
            // an earlier query. An explicitly ordered paste queue is separate.
            resetNavigation()
            previewMatches.removeAll()
            pageRevision &+= 1
            items = []
            selection = nil
            multi.removeAll()
            hasMore = false
            failed(error.localizedDescription)
        }
    }

    func more() { count += 500; reload() }

    private func resetNavigation() {
        rangeAnchor = nil
        preferredColumn = nil
    }

    func selectAllLoaded() {
        resetNavigation()
        multi = Set(items.map(\.id))
        if selection == nil { selection = items.first?.id }
    }

    private func extendSelection(to index: Int) {
        let origin = items.firstIndex { $0.id == (rangeAnchor ?? selection) }
            ?? items.firstIndex { $0.id == selection } ?? index
        rangeAnchor = items[origin].id
        multi = Set(items[min(index, origin)...max(index, origin)].map(\.id))
        selection = items[index].id
    }

    // Each date starts a new grid. Keep the user's column while crossing
    // short final rows so moving back up returns to the original card.
    private func adjacentRow(from index: Int, direction: Int) -> Int {
        let calendar = Calendar.current
        func startOfSection(_ index: Int) -> Int {
            var start = index
            let date = items[index].date
            while start > 0 && calendar.isDate(items[start - 1].date, inSameDayAs: date) { start -= 1 }
            return start
        }
        let section = startOfSection(index)
        let column = (index - section) % libraryColumns
        if preferredColumn == nil { preferredColumn = column }
        let row = index - column
        let start: Int
        if direction < 0 {
            guard row > 0 else { return index }
            let previous = row == section ? startOfSection(row - 1) : section
            start = previous + ((row - 1 - previous) / libraryColumns) * libraryColumns
        } else {
            start = (index + 1..<min(row + libraryColumns, items.count)).first {
                !calendar.isDate(items[index].date, inSameDayAs: items[$0].date)
            } ?? row + libraryColumns
            guard start < items.count else { return index }
        }
        var target = start
        while target - start < (preferredColumn ?? column), target + 1 < items.count,
              calendar.isDate(items[start].date, inSameDayAs: items[target + 1].date) {
            target += 1
        }
        return target
    }

    func move(_ step: Int, vertical: Bool = false, extending: Bool = false) {
        guard !items.isEmpty else { return }
        let grid = vertical && library && libraryColumns > 1
        if !extending { multi.removeAll(); rangeAnchor = nil }
        if !grid { preferredColumn = nil }
        if step > 0, hasMore, let current = items.firstIndex(where: { $0.id == selection }),
           current + (grid ? 2 * libraryColumns : step) >= items.count { more() }
        guard let index = items.firstIndex(where: { $0.id == selection }) else {
            resetNavigation()
            selection = items.first?.id
            return
        }
        let target = grid ? adjacentRow(from: index, direction: step) : max(0, min(index + step, items.count - 1))
        if extending && library { extendSelection(to: target) }
        else { selection = items[target].id }
    }

    func activate(_ item: Entry, inLibrary: Bool, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags) {
        // Double-clicks used to select a range or build a queue must never
        // send a clipboard item to another application.
        guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
              inLibrary || !queuing, items.contains(where: { $0.id == item.id }) else { return }
        act(.paste, item)
    }

    /// In queue mode a click only toggles queue membership. The keyboard
    /// selection stays where it was, so Space and the arrows keep their place.
    func choose(_ item: Entry) {
        resetNavigation()
        multi.removeAll()
        if queuing { enqueue(item); return }
        selection = item.id
    }

    func chooseInLibrary(_ item: Entry, extending: Bool = NSEvent.modifierFlags.contains(.command),
                         range: Bool = NSEvent.modifierFlags.contains(.shift)) {
        preferredColumn = nil
        if range, let index = items.firstIndex(where: { $0.id == item.id }) {
            extendSelection(to: index)
            return
        }
        rangeAnchor = nil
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

    /// Keeps only the focused item of a multiple selection.
    func collapseSelection() {
        resetNavigation()
        guard let focused = selection ?? items.first(where: { multi.contains($0.id) })?.id else { multi.removeAll(); return }
        selection = focused
        multi = [focused]
    }

    func enqueue(_ item: Entry) {
        if queue.contains(item.id) { queue.removeAll { $0 == item.id } }
        else { queue.append(item.id) }
    }

    /// The Library's multiple selection in list order. Empty while one item is selected.
    var chosenItems: [Entry] { multi.count > 1 ? items.filter { multi.contains($0.id) } : [] }

    /// Change several items in one transaction, then refresh both windows once.
    func modify(all entries: [Entry], _ change: (inout Entry) -> Void) {
        do {
            var changed = [Entry]()
            for entry in entries {
                guard var current = try store.item(entry.id) else { continue }
                change(&current)
                changed.append(current)
            }
            guard !changed.isEmpty else { return }
            try store.update(changed)
            reload()
            onChange()
        } catch { failed(error.localizedDescription) }
    }

    /// Favorites every item unless all of them already are favorites.
    func toggleFavorite(_ entries: [Entry]) {
        let on = !entries.allSatisfy(\.favorite)
        modify(all: entries) { $0.favorite = on }
    }

    /// Appends items the queue doesn't hold yet to the Shelf's paste queue, in list order.
    @discardableResult
    func queueForPasting(_ entries: [Entry]) -> Int {
        let owner = queueOwner
        var added = 0
        for entry in entries where !owner.queue.contains(entry.id) {
            owner.queue.append(entry.id)
            added += 1
        }
        return added
    }

    /// Queues the Library's selection and says how to paste it.
    func queueSelection() {
        let entries = chosenItems
        guard !entries.isEmpty else { return }
        let added = queueForPasting(entries)
        var message = added == 0 ? L("Already in the paste queue", "已在粘贴队列中")
            : L(added == 1 ? "1 item queued for pasting" : "\(added) items queued for pasting", "已加入粘贴队列 \(added) 项")
        if let key = shortcutLabel(.pasteNext) {
            message += " · " + key + " " + queueOwner.transfer.title(queued: true)
        }
        announce(message)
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
        startBoard(board, pinning: item.map { [$0] } ?? [], inLibrary: inLibrary)
    }
    func startBoard(_ board: Board? = nil, pinning items: [Entry], inLibrary: Bool) {
        pinOnSave = items.map(\.id)
        boardInLibrary = inLibrary
        editingBoard = board ?? Board(name: "", color: 0)
    }

    func boardEditor(inLibrary: Bool) -> Binding<Board?> {
        Binding(get: { self.boardInLibrary == inLibrary ? self.editingBoard : nil },
                set: { if self.boardInLibrary == inLibrary { self.editingBoard = $0 } })
    }

    // Older stores and boards from other devices can already have duplicate names.
    func boardLabel(_ board: Board) -> String {
        let matches = boards.filter { $0.hasSameName(as: board) }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == board.id }) else { return board.name }
        return "\(board.name) (\(index + 1))"
    }

    func boardNameError(_ board: Board) -> String? {
        guard boards.contains(where: { $0.id != board.id && $0.hasSameName(as: board) }) else { return nil }
        return L("A pinboard with this name already exists.", "已有同名固定板，请换个名称。")
    }

    func board(_ board: Board, remove: Bool = false) {
        do {
            if remove {
                try store.removeBoard(board.id)
                if filter == .board(board.id) { filter = .all }
                if pinboard == board.id { pinboard = nil }
            } else {
                var board = board
                board.name = board.trimmedName
                guard !board.name.isEmpty else { return }
                if let message = boardNameError(board) { failed(message); return }
                try store.save(board, pinning: editingBoard?.id == board.id ? pinOnSave : [])
            }
            editingBoard = nil
            reload()
            onChange()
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
        if case .board(let id) = filter { origin = id } else { origin = pinboard }
        return Drag(session: dragSession, item: item.id, origin: origin)
    }

    /// AppKit represents each file in a group as a separate dragging item. Only an
    /// opaque one-use token crosses the process boundary, never the board or session ID.
    func fileWriters(_ item: Entry) -> [NSPasteboardItem] {
        fileDrop = nil
        guard item.kind == .file, let files = ClipboardValue.files(at: store.url(item)) else { return [] }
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
            failed(L("Check the original files. Use ⌥Return to copy their paths.", "请检查原文件。可按 ⌥Return 使用文件路径。"))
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
            if item.kind == .color, let data = ClipboardColor(hex: item.text)?.encoded {
                provider.registerDataRepresentation(forTypeIdentifier: NSPasteboard.PasteboardType.color.rawValue,
                                                    visibility: .all) { done in
                    done(data, nil)
                    return nil
                }
            }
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
