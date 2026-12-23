import AppKit
import Carbon
import SQLite3
import class SwiftUI.NSHostingView
import Testing
@testable import Stash

/// A hidden window supplies key-window state without stealing focus from another app.
private final class RoutingWindow: NSWindow {
    var routed = false
    override var isKeyWindow: Bool { routed }
    override func orderOut(_ sender: Any?) {
        routed = false
        super.orderOut(sender)
    }
}

@Suite(.serialized)
@MainActor
struct KeyboardTests {
    private final class Fixture {
        let app: App
        let window: RoutingWindow
        var alerts = [String]()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

        @MainActor init() throws {
            _ = NSApplication.shared
            window = RoutingWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 200),
                                   styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            app = App(isolated: true)
            app.store = try History(root: root)
            app.libraryWindow = window
            app.panels.notificationHandler = { [weak self] text in self?.alerts.append(text) }
            let rich = try #require("{\\rtf1\\ansi One}".data(using: .utf8))
            let items: [Entry] = [
                .init(kind: .rich, text: "One", source: "Editor"),
                .init(kind: .text, text: "Two", source: "Notes"),
                .init(kind: .link, text: "https://example.org/three", source: "Browser"),
                .init(kind: .screenshot, text: "Four", source: "App", ocr: "Text in picture")
            ]
            for (index, var entry) in items.enumerated() {
                entry.date = Date(timeIntervalSince1970: Double(1000 - index))
                try app.store.insert(entry, payload: index == 0 ? rich : nil)
            }
            // The routed window is the Library. The Shelf's browser owns the paste queue.
            app.model = Browser(app.store)
            app.libraryModel = Browser(app.store, library: true)
            app.connectBrowsers()
            window.routed = true
        }

        @MainActor func close() {
            window.routed = false
            window.close()
            app.clipboard.board.releaseGlobally()
            app.model = nil
            app.libraryModel = nil
            app.store = nil
            try? FileManager.default.removeItem(at: root)
        }

        @MainActor func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [], text: String = "",
                            repeated: Bool = false) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: repeated, keyCode: UInt16(code)
            ))
            return app.key(event)
        }

        @MainActor var library: Browser { app.libraryModel }
        @MainActor var shelf: Browser { app.model }
    }

    @Test func heldKeysAndUnrelatedModifiersCannotSendAnotherItem() throws {
        let f = try Fixture()
        defer { f.close() }
        let app = f.app
        let model = f.library
        model.transfer = .copy
        let first = model.items[0]
        f.shelf.enqueue(first)
        let stamp = app.clipboard.board.changeCount
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
            #expect(try f.key(code, repeated: true))
            #expect(try f.key(code, .option, repeated: true))
            #expect(try !f.key(code, .control))
            #expect(try !f.key(code, [.shift, .option]))
        }
        #expect(try f.key(kVK_ANSI_1, .command, text: "1", repeated: true))
        #expect(try !f.key(kVK_ANSI_1, [.control, .command], text: "1"))
        #expect(try !f.key(kVK_ANSI_1, [.option, .command], text: "1"))
        #expect(try !f.key(kVK_Space, .control))
        #expect(try !f.key(kVK_Delete, .option))
        #expect(app.clipboard.board.changeCount == stamp && f.alerts.isEmpty)
        #expect(f.shelf.queue == [first.id])
        #expect(try f.key(kVK_RightArrow, repeated: true))
        #expect(model.selected?.text == "Two")
        #expect(try f.key(kVK_LeftArrow))
        #expect(try f.key(kVK_Return, .numericPad))
        #expect(f.shelf.queue.isEmpty && f.alerts.count == 1)
    }

    @Test func navigationAndDismissal() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.library
        #expect(!f.window.isVisible)
        #expect(try !f.key(kVK_RightArrow, [.control, .option]))
        #expect(try !f.key(kVK_DownArrow, .option))
        #expect(model.selected?.text == "One")
        #expect(try f.key(kVK_RightArrow))
        #expect(model.selected?.text == "Two")
        #expect(try f.key(kVK_LeftArrow))
        #expect(model.selected?.text == "One")
        #expect(try f.key(kVK_ANSI_A, .command, text: "a"))
        #expect(model.multi.count == 4)
        #expect(try f.key(kVK_DownArrow))
        #expect(model.multi.isEmpty)
        model.editingBoard = Board(name: "Review", color: 1)
        #expect(try !f.key(kVK_Return))
        #expect(f.alerts.isEmpty)
        model.editingBoard = nil
        model.startFilter()
        #expect(try !f.key(kVK_Return))
        #expect(try !f.key(kVK_Escape))
        #expect(try !f.key(kVK_Delete))
        #expect(f.alerts.isEmpty)
        model.editingFilter = nil
        model.query = "two"
        #expect(try f.key(kVK_Escape))
        #expect(model.query.isEmpty)
        #expect(f.window.routed)
        #expect(try f.key(kVK_Escape))
        #expect(!f.window.routed)
        #expect(try !f.key(kVK_Return))
    }

    @Test func pasteRechecksDestinationSelectionAndClipboardAtEveryHandoff() async {
        var focus: PasteDelivery.Focus = .elsewhere
        var activations = 0, sends = 0, checks = 0, ticks = 0
        var trusted = true, unchanged = true
        var selectionValid: () -> Bool = { true }
        let delivery = PasteDelivery(
            focus: { focus }, unchanged: { unchanged }, allowed: { trusted },
            validate: { checks += 1; return selectionValid() },
            activate: { activations += 1 },
            send: { sends += 1; return true })
        #expect(await delivery.perform(wait: {}) == .targetChanged)
        #expect(activations == 0 && sends == 0 && checks == 0)
        focus = .stash
        selectionValid = { false }
        #expect(await delivery.perform(wait: {}) == .targetChanged)
        #expect(activations == 0)
        selectionValid = { true }
        #expect(await delivery.perform { ticks += 1 } == .targetChanged)
        #expect(ticks == 16 && activations == 1 && sends == 0)
        #expect(await delivery.perform { focus = .elsewhere } == .targetChanged)
        focus = .destination
        #expect(await delivery.perform { trusted = false } == .unavailable)
        trusted = true
        #expect(await delivery.perform { unchanged = false } == .contentChanged)
        unchanged = true
        #expect(await delivery.perform { focus = .stash } == .targetChanged)
        #expect(activations == 2 && sends == 0)
        focus = .destination
        #expect(await delivery.perform { selectionValid = { false } } == .targetChanged)
        checks = 0
        selectionValid = { if checks == 2 { focus = .elsewhere }; return true }
        #expect(await delivery.perform(wait: {}) == .targetChanged)
        #expect(checks == 2 && sends == 0 && activations == 2)
        selectionValid = { true }
        focus = .stash
        ticks = 0
        #expect(await delivery.perform {
            ticks += 1
            if ticks == 3 { focus = .destination }
        } == .sent)
        #expect(sends == 1 && activations == 3 && ticks == 3)
    }

    @Test func delayedPastePreservesQueueAndNeverOverwritesTheNextCopy() async throws {
        let f = try Fixture()
        defer { f.close() }
        let app = f.app
        let model = try #require(app.model)
        let first = model.items[0], second = model.items[1]
        model.enqueue(first)
        model.enqueue(second)
        let board = app.clipboard.board
        #expect(board.name != .general)
        var sends = 0
        func request() -> PasteDelivery {
            let stamp = board.changeCount
            return PasteDelivery(focus: { .destination }, unchanged: { board.changeCount == stamp },
                                 allowed: { true }, validate: { true }, activate: { Issue.record("Unexpected activation") },
                                 send: { sends += 1; return true })
        }
        #expect(app.clipboard.write(first, url: app.store.url(first), plain: true))
        app.deliver(request(), entry: first, consumeQueue: true)
        app.handle(.paste, item: second)
        #expect(board.string(forType: .string) == first.text)
        board.clearContents()
        board.setString("a new copy", forType: .string)
        await app.pendingPaste?.value
        #expect(sends == 0 && app.pendingPaste == nil)
        #expect(model.queue == [first.id, second.id])
        #expect(try app.store.item(first.id)?.pastes == 0)
        #expect(board.string(forType: .string) == "a new copy")
        #expect(app.clipboard.write(first, url: app.store.url(first), plain: true))
        app.deliver(request(), entry: first, consumeQueue: true)
        await app.pendingPaste?.value
        #expect(sends == 1 && model.queue == [second.id])
        #expect(try app.store.item(first.id)?.pastes == 1)
        #expect(app.clipboard.write(second, url: app.store.url(second), plain: true))
        app.deliver(request(), entry: second, consumeQueue: false)
        await app.pendingPaste?.value
        #expect(sends == 2 && model.queue == [second.id])
    }

    @Test func libraryGridMovesByRowAndShiftExtendsFromTheAnchor() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.library
        model.libraryColumns = 3
        let ids = model.items.map(\.id)
        model.selection = ids[2]
        #expect(try f.key(kVK_DownArrow))
        #expect(model.selection == ids[3])
        #expect(try f.key(kVK_UpArrow))
        #expect(model.selection == ids[2])
        #expect(try f.key(kVK_LeftArrow, .shift))
        #expect(model.multi == Set(ids[1...2]))
        #expect(try f.key(kVK_LeftArrow, .shift))
        #expect(model.multi == Set(ids[0...2]))
        #expect(try f.key(kVK_RightArrow, .shift))
        #expect(model.multi == Set(ids[1...2]))
        #expect(try f.key(kVK_DownArrow, .shift))
        #expect(model.multi == Set(ids[2...3]))
        #expect(try f.key(kVK_UpArrow))
        #expect(model.multi.isEmpty && model.selection == ids[1])
        model.libraryColumns = 1
        #expect(try f.key(kVK_DownArrow))
        #expect(model.selection == ids[2])
    }

    @Test func directAndPlainPasteFallBackToPrivateClipboard() throws {
        let f = try Fixture()
        defer { f.close() }
        let pasteboard = f.app.clipboard.board
        #expect(pasteboard.name != .general)
        #expect(try !f.key(kVK_ANSI_9, .command, text: "9"))
        #expect(try f.key(kVK_ANSI_3, .command, text: "3"))
        #expect(pasteboard.string(forType: .URL) == "https://example.org/three")
        #expect(try f.key(kVK_Return))
        #expect(pasteboard.data(forType: .rtf) != nil)
        #expect(try f.key(kVK_Return, .option))
        #expect(pasteboard.string(forType: .string) == "One")
        #expect(pasteboard.data(forType: .rtf) == nil)
        #expect(!f.app.clipboard.changed)
        f.library.selection = f.library.items.last?.id
        #expect(try f.key(kVK_Return, .option))
        #expect(pasteboard.string(forType: .string) == "Text in picture")
        #expect(f.alerts.count == 4)
        // Without Accessibility, each copy that stands in for a paste still counts.
        #expect(try f.app.store.list().map(\.pastes) == [2, 0, 1, 1])
    }

    @Test func emptyQueueFollowsTheFocusedSelectionAndNeverFallsBackFromEmptyResults() throws {
        let f = try Fixture()
        defer { f.close() }
        f.shelf.transfer = .copy
        f.library.transfer = .copy
        f.library.query = "Two"
        let board = f.app.clipboard.board
        #expect(f.shelf.selected?.text == "One")
        f.app.performAction(.pasteNext)
        #expect(board.string(forType: .string) == "Two")
        f.library.query = "no matching text"
        let stamp = board.changeCount
        f.app.performAction(.pasteNext)
        #expect(board.changeCount == stamp)
        f.window.routed = false
        f.app.performAction(.pasteNext)
        #expect(board.string(forType: .string) == "One")
    }

    @Test func explicitCopyCountsOnceWithoutConsumingTheQueue() throws {
        let f = try Fixture()
        defer { f.close() }
        f.library.transfer = .copy
        let entry = try #require(f.library.selected)
        f.shelf.enqueue(entry)
        #expect(try f.key(kVK_ANSI_C, .command, text: "c"))
        #expect(try f.app.store.item(entry.id)?.pastes == 1)
        #expect(f.shelf.queue == [entry.id])
        #expect(try f.key(kVK_Return))
        #expect(try f.app.store.item(entry.id)?.pastes == 2)
    }

    @Test func copyModeDescribesWhatReturnDoesAndAdvancesTheQueue() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = try #require(f.app.model)
        model.transfer = .copy
        let menu = StatusChoices(recent: [], paused: false, skip: false, history: true, pins: false,
                                 queued: true, transfer: model.transfer)
        #expect(menu.title(.action(.pasteNext)) == L("Copy next", "复制队首"))
        #expect(model.transfer.title() == L("Copy", "复制"))
        let item = model.items[1]
        model.enqueue(item)
        f.app.performAction(.pasteNext)
        #expect(model.queue.isEmpty)
        #expect(f.app.clipboard.board.string(forType: .string) == item.text)
        #expect(f.alerts.last == L("Copied · press ⌘V to paste", "已复制，按 ⌘V 粘贴"))
        #expect(try f.app.store.item(item.id)?.pastes == 1)
    }

    @Test func webPreviewShortcutOnlyVisitsTheSelectedLinkOnAnExplicitPress() async throws {
        let f = try Fixture()
        defer { f.close() }
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let app = f.app
        let model = f.library
        let link = try #require(model.items.first { $0.kind == .link })
        let first = model.items[0]
        f.shelf.enqueue(first)
        let previews = app.store.linkPreviews
        var urls = [URL]()
        previews.connect(defaults) { url in
            urls.append(url)
            return LinkMetadata(title: "Requested title")
        }
        let stamp = app.clipboard.board.changeCount
        #expect(try !f.key(kVK_ANSI_R, .command, text: "r"))
        model.selection = link.id
        #expect(try !f.key(kVK_ANSI_R, [.command, .shift], text: "R"))
        #expect(try f.key(kVK_ANSI_R, .command, text: "r", repeated: true))
        #expect(!previews.automatic && previews.state(for: link) == nil)
        #expect(try f.key(kVK_ANSI_R, .command, text: "r"))
        for _ in 0..<100 where previews.metadata(for: link) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(urls == [link.webURL])
        #expect(previews.metadata(for: link)?.title == "Requested title")
        #expect(app.clipboard.board.changeCount == stamp && f.shelf.queue == [first.id])
    }

    @Test func searchAllowsExplicitLinkPreviewButPreservesCompositionAndTextEditing() async throws {
        let f = try Fixture()
        defer { f.close() }
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = f.library
        let previews = f.app.store.linkPreviews
        var urls = [URL]()
        previews.connect(defaults) { url in
            urls.append(url)
            return LinkMetadata(title: "Search result")
        }
        model.query = "three"
        let link = try #require(model.selected)
        try #require(link.kind == .link)
        let inspector = NSTextView(frame: f.window.contentLayoutRect)
        inspector.isEditable = false
        inspector.isSelectable = true
        f.window.contentView = inspector
        try #require(f.window.makeFirstResponder(inspector))
        inspector.string = "One\nTwo"
        inspector.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(try !f.key(kVK_DownArrow, .shift))
        #expect(try !f.key(kVK_UpArrow))
        #expect(try !f.key(kVK_Return))
        #expect(f.window.firstResponder === inspector)
        #expect(inspector.selectedRange().length == 3)
        #expect(try !f.key(kVK_ANSI_R, .command, text: "r"))
        let search = NSHostingView(rootView: SearchBar(model: model, inLibrary: true))
        f.window.contentView = search
        search.layoutSubtreeIfNeeded()
        func searchField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = searchField(in: child) { return field }
            }
            return nil
        }
        let field = try #require(searchField(in: search))
        #expect(field.stringValue == "three")
        field.selectText(nil)
        let editor = try #require(f.window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor)
        #expect(try !f.key(kVK_DownArrow, .option))
        #expect(try !f.key(kVK_UpArrow, .shift))
        #expect(f.window.firstResponder === editor)
        editor.setMarkedText("thr", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        #expect(model.selected?.id == link.id)
        #expect(try !f.key(kVK_ANSI_R, .command, text: "r"))
        editor.unmarkText()
        editor.string = "three"
        model.query = "three"
        #expect(try !f.key(kVK_ANSI_C, .command, text: "c"))
        #expect(try !f.key(kVK_ANSI_A, .command, text: "a"))
        #expect(try !f.key(kVK_ANSI_R, [.command, .shift], text: "R"))
        #expect(try f.key(kVK_ANSI_R, .command, text: "r", repeated: true))
        #expect(previews.state(for: link) == nil)
        #expect(try f.key(kVK_ANSI_R, .command, text: "r"))
        for _ in 0..<100 where previews.metadata(for: link) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(urls == [link.webURL])
        #expect(f.window.firstResponder === editor)
        #expect(model.query == "three" && model.selected?.id == link.id)
    }

    @Test func deletedQueueHeadNeverTransfersTheSelectionOrFollowingEntry() throws {
        let f = try Fixture()
        defer { f.close() }
        let app = f.app
        let model = try #require(app.model)
        model.transfer = .copy
        let items = model.items
        model.enqueue(items[2])
        model.enqueue(items[1])
        model.enqueue(items[3])
        model.query = "One"
        app.observeDeletions()
        try app.store.delete([items[2].id, items[3].id])
        model.reload()
        #expect(model.selected?.id == items[0].id)
        #expect(model.queueHeadDeleted && model.next == nil)
        #expect(model.queue == [items[2].id, items[1].id])
        let board = app.clipboard.board
        let stamp = board.changeCount
        app.performAction(.pasteNext)
        #expect(board.changeCount == stamp && f.alerts.count == 1)
        #expect(!model.queueHeadDeleted && model.queue == [items[1].id])
        #expect(model.next?.id == items[1].id)
        // Also protect the path where the item disappears before a notification.
        app.store.didDelete = nil
        try app.store.delete([items[1].id])
        model.reload()
        #expect(model.next == nil && model.queue == [items[1].id])
        app.performAction(.pasteNext)
        #expect(board.changeCount == stamp && f.alerts.count == 2)
        #expect(model.queue.isEmpty)
        // A fresh shortcut with an initially empty queue uses the selection.
        app.performAction(.pasteNext)
        #expect(board.string(forType: .string) == items[0].text)
    }

    @Test func embeddedNullQueriesCannotTransferThePreviousSelection() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.library
        let board = f.app.clipboard.board
        let stamp = board.changeCount
        model.query = "One\0private"
        #expect(model.items.isEmpty && model.selected == nil)
        #expect(try f.key(kVK_Return))
        #expect(try !f.key(kVK_ANSI_1, .command, text: "1"))
        #expect(board.changeCount == stamp && f.alerts.isEmpty)
        let match = try f.app.store.insert(Entry(kind: .text, text: "one\0private", source: "Notes"))
        model.reload()
        #expect(model.items == [match])
        model.filter = .text
        #expect(model.items == [match])
    }

    @Test func failedSearchClearsStaleKeyboardTargetsButPreservesAnExplicitQueue() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.library
        let board = f.app.clipboard.board
        let stamp = board.changeCount
        let queued = model.items[1]
        f.shelf.enqueue(queued)
        model.selectAllLoaded()
        model.hasMore = true
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(f.root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, "ALTER TABLE boards RENAME TO unavailable", nil, nil, nil) == SQLITE_OK)
        model.query = "Three"
        #expect(model.items.isEmpty && model.selection == nil)
        #expect(model.multi.isEmpty && !model.hasMore)
        #expect(try f.key(kVK_Return))
        #expect(try !f.key(kVK_ANSI_1, .command, text: "1"))
        #expect(board.changeCount == stamp && f.alerts.count == 1)
        #expect(f.shelf.queue == [queued.id])
        try #require(sqlite3_exec(db, "ALTER TABLE unavailable RENAME TO boards", nil, nil, nil) == SQLITE_OK)
        model.reload()
        #expect(model.selected?.kind == .link)
        #expect(f.shelf.next?.id == queued.id)
    }

    @Test func unreadableQueueHeadCanBeRetriedWithoutWritingTheClipboard() throws {
        let f = try Fixture()
        defer { f.close() }
        let app = f.app
        let model = try #require(app.model)
        let head = model.items[1]
        model.enqueue(head)
        let board = app.clipboard.board
        let stamp = board.changeCount
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(f.root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, "ALTER TABLE entries RENAME TO unavailable", nil, nil, nil) == SQLITE_OK)
        #expect(model.next == nil && model.queue == [head.id])
        app.performAction(.pasteNext)
        #expect(board.changeCount == stamp && f.alerts.count == 1)
        #expect(model.queue == [head.id] && !model.queueHeadDeleted)
        try #require(sqlite3_exec(db, "ALTER TABLE unavailable RENAME TO entries", nil, nil, nil) == SQLITE_OK)
        app.performAction(.pasteNext)
        #expect(board.string(forType: .string) == head.text)
        #expect(model.queue.isEmpty)
    }

    @Test func unavailableFilesKeepTheEntireQueueAndClipboardIntact() throws {
        let f = try Fixture()
        defer { f.close() }
        let app = f.app
        let urls = ["Draft 1", "Draft 2"].map { f.root.appendingPathComponent($0) }
        for file in urls { try Data([1]).write(to: file) }
        let entry = try app.store.insert(Entry(kind: .file, text: urls.map(\.path).joined(separator: "\n"),
                                               source: "Finder"), payload: JSONEncoder().encode(urls))
        app.model.reload()
        app.model.selection = entry.id
        app.model.enqueue(entry)
        f.library.reload()
        f.library.selection = entry.id
        app.model.transfer = .copy
        let board = app.clipboard.board
        board.clearContents()
        board.setString("pending", forType: .string)
        app.clipboard.observe(source: "Notes", bundle: "example", ignored: false)
        let stamp = board.changeCount
        try FileManager.default.removeItem(at: urls[1])
        #expect(app.model.fileWriters(entry).isEmpty)
        app.performAction(.pasteNext)
        #expect(app.model.queue == [entry.id])
        #expect(board.changeCount == stamp)
        #expect(app.clipboard.consume()?.entry.text == "pending")
        try Data([1]).write(to: urls[1])
        #expect(app.model.fileWriters(entry).count == 2)
        let manifest = app.store.url(entry)
        for corrupt in [Data([0]), try JSONEncoder().encode([URL]()), try JSONEncoder().encode([URL(string: "https://example.org/")!])] {
            try corrupt.write(to: manifest)
            app.performAction(.pasteNext)
            #expect(app.model.queue == [entry.id])
            #expect(board.changeCount == stamp)
        }
        #expect(try f.key(kVK_Return, .option))
        #expect(board.string(forType: .string) == entry.text)
        #expect(app.model.queue.isEmpty)
    }

    @Test func queueAdvancesOnlyOnSuccessfulWrites() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.shelf
        let items = model.items
        model.enqueue(items[2])
        model.enqueue(items[1])
        model.enqueue(items[3])
        f.library.query = "One"
        // An active queue must not override the Library inspector's Return action.
        #expect(try f.key(kVK_Return))
        #expect(f.app.clipboard.board.data(forType: .rtf) != nil)
        #expect(try f.key(kVK_Return, .option))
        #expect(f.app.clipboard.board.string(forType: .string) == items[0].text)
        #expect(model.queue.count == 3)
        f.app.performAction(.pasteNext)
        #expect(f.app.clipboard.board.string(forType: .string) == items[2].text)
        f.app.performAction(.pasteNext)
        #expect(f.app.clipboard.board.string(forType: .string) == items[1].text)
        f.app.performAction(.pasteNext)
        #expect(model.queue == [items[3].id])
        #expect(f.app.clipboard.board.string(forType: .string) == items[1].text)
        f.library.query = "Four"
        #expect(try f.key(kVK_ANSI_KeypadEnter, .option))
        #expect(model.queue.isEmpty)
        #expect(f.app.clipboard.board.string(forType: .string) == "Text in picture")
    }
}

extension KeyboardTests {
    @Test func commandDTogglesTheFavoriteOfTheSelectionInTheLibraryOnly() throws {
        let f = try Fixture()
        defer { f.close() }
        let model = f.library
        let first = try #require(model.selected)
        #expect(try f.key(kVK_ANSI_D, .command, text: "d"))
        #expect(try f.app.store.item(first.id)?.favorite == true)
        #expect(f.shelf.items.first { $0.id == first.id }?.favorite == true)
        #expect(try f.key(kVK_ANSI_D, .command, text: "d", repeated: true))
        #expect(try f.app.store.item(first.id)?.favorite == true)
        #expect(try f.key(kVK_ANSI_D, .command, text: "d"))
        #expect(try f.app.store.item(first.id)?.favorite == false)
        #expect(f.shelf.query.isEmpty && f.shelf.filter == .all)
    }
}
