import AppKit
import Combine
import Foundation
import Testing
@testable import Stash

@MainActor @Test func librarySelectionStaysVisibleAndIndependentOfQueue() throws {
    try temporaryHistory { store in
        let first = try store.insert(Entry(kind: .text, text: "First", source: "Notes"))
        let second = try store.insert(Entry(kind: .text, text: "Second", source: "Notes"))
        let third = try store.insert(Entry(kind: .text, text: "Third", source: "Notes"))
        let model = Browser(store)
        model.queuing = true
        model.choose(first)
        model.chooseInLibrary(second, extending: false)
        model.chooseInLibrary(third, extending: true)
        #expect(model.multi == [second.id, third.id])
        model.chooseInLibrary(third, extending: true)
        #expect(model.selection == second.id)
        #expect(model.multi == [second.id])
        model.chooseInLibrary(second, extending: true)
        #expect(model.selected == nil)
        model.move(1)
        #expect(model.selection == third.id)
        model.chooseInLibrary(second, extending: true)
        try store.delete([second.id])
        model.reload()
        #expect(model.multi == [third.id])
        #expect(model.selection == third.id)
        #expect(model.queue == [first.id])
    }
}

@MainActor @Test func boardFilterAndOrderedQueue() throws {
    try temporaryHistory { store in
        let one = try store.insert(Entry(kind: .link, text: "https://example.org", source: "Browser"))
        let two = try store.insert(Entry(kind: .text, text: "Tomorrow", source: "Notes"))
        let model = Browser(store)
        #expect(model.selection == two.id)
        let board = Board(name: "Draft", color: 1)
        model.board(board)
        model.drop(one.id, on: board)
        model.filter = .board(board.id)
        #expect(model.selection == one.id)
        model.filter = .all
        model.queuing = true
        model.choose(one)
        model.choose(two)
        #expect(model.next?.id == one.id)
        model.filter = .text
        #expect(model.next?.id == one.id)
        try store.delete([one.id])
        #expect(model.next == nil)
        #expect(model.queue == [one.id, two.id])
        #expect(model.nextForTransfer() == nil)
        #expect(model.next?.id == two.id)
        model.query = "missing"
        #expect(model.items.isEmpty)
        #expect(model.selection == nil)
    }
}

@MainActor @Test func newBoardPinsItsOriginWithoutASecondClick() throws {
    try temporaryHistory { store in
        let note = try store.insert(Entry(kind: .text, text: "Keep", source: "Editor"))
        let model = Browser(store)
        model.startBoard(pinning: note, inLibrary: true)
        #expect(model.boardEditor(inLibrary: false).wrappedValue == nil)
        var board = try #require(model.boardEditor(inLibrary: true).wrappedValue)
        board.name = "Review"
        model.board(board)
        #expect(try store.item(note.id)?.boards == [board.id])
        try store.clean(before: .distantFuture)
        #expect(try store.item(note.id) != nil)
        model.startBoard(pinning: note, inLibrary: false)
        model.boardEditor(inLibrary: false).wrappedValue = nil
        model.startBoard(inLibrary: false)
        var other = try #require(model.editingBoard)
        other.name = "Empty"
        model.board(other)
        #expect(try store.item(note.id)?.boards == [board.id])
        try store.delete([note.id])
        #expect(throws: StorageError.self) {
            try store.save(Board(name: "No orphan", color: 1), pinning: note.id)
        }
        #expect(try store.boards().count == 2)
    }
}

@MainActor @Test func dropsUseTheDragOriginAndPreserveOtherPins() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try History(root: root)
    let a = Board(name: "A", color: 0), b = Board(name: "B", color: 1)
    try store.save(a)
    try store.save(b)
    let item = try store.insert(Entry(kind: .text, text: "Keep twice", source: "Editor", boards: [a.id, b.id]))
    let model = Browser(store)
    model.drop(item.id, on: nil)
    #expect(try store.item(item.id)?.boards == [a.id, b.id])
    model.filter = .board(a.id)
    let provider = model.provider(item)
    model.filter = .board(b.id)
    let data: Data? = await withCheckedContinuation { continuation in
        provider.loadDataRepresentation(forTypeIdentifier: Browser.dragType) { data, _ in
            continuation.resume(returning: data)
        }
    }
    let local = try #require(data)
    Browser(store).acceptDrop(local, on: nil)
    #expect(try store.item(item.id)?.boards == [a.id, b.id])
    model.acceptDrop(local, on: nil)
    #expect(try store.item(item.id)?.boards == [b.id])
}

@MainActor @Test func fileDragsPreserveEveryURLAndOneBoardMembership() throws {
    try temporaryHistory { store in
        let files = ["space name.txt", "图片 #2.png", "archive.zip"].map { store.root.appendingPathComponent($0) }
        for file in files { try Data("Synthetic".utf8).write(to: file) }
        let item = try store.insert(Entry(kind: .file, text: files.map(\.path).joined(separator: "\n"), source: "Finder"),
                                    payload: JSONEncoder().encode(files))
        let first = Board(name: "First", color: 0), second = Board(name: "Second", color: 1)
        try store.save(first)
        try store.save(second)
        let model = Browser(store)
        let writers = model.fileWriters(item)
        #expect(writers.count == files.count)
        #expect(writers.compactMap { $0.string(forType: .fileURL) } == files.map(\.absoluteString))
        #expect(item.displayTitle.hasPrefix("3"))
        let markers = writers.compactMap { $0.data(forType: .init(Browser.dragType)) }
        #expect(markers.count == 1)
        let token = try #require(markers.first)
        Browser(store).acceptDrop(token, on: first)
        #expect(try store.item(item.id)?.boards.isEmpty == true)
        model.acceptDrop(token, on: first)
        model.acceptDrop(token, on: second)
        #expect(try store.item(item.id)?.boards == [first.id])
        model.filter = .board(first.id)
        let remove = try #require(model.fileWriters(item).first?.data(forType: .init(Browser.dragType)))
        model.filter = .all
        model.acceptDrop(remove, on: nil)
        #expect(try store.item(item.id)?.boards.isEmpty == true)
        let single = [files[0]]
        try JSONEncoder().encode(single).write(to: store.url(item))
        #expect(model.fileWriters(item).count == 1)
        let remote = try #require(URL(string: "https://example.org/"))
        try JSONEncoder().encode(single + [remote]).write(to: store.url(item))
        #expect(model.fileWriters(item).isEmpty)
    }
}

@MainActor @Test func gridRemembersColumnAcrossDaysShortRowsAndRangeChanges() throws {
    try temporaryHistory { store in
        let today = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        for (day, count) in [5, 1, 7].enumerated() {
            let date = Calendar.current.date(byAdding: .day, value: -day, to: today)!
            for i in 0..<count {
                try store.insert(Entry(date: date.addingTimeInterval(-Double(i)), kind: .text,
                                       text: "Day \(day) • \(i)", source: "Notes"))
            }
        }
        let model = Browser(store, library: true)
        model.libraryColumns = 3
        let items = model.items
        model.selection = items[2].id
        for target in [4, 5, 8, 11, 12, 12] {
            model.move(1, vertical: true)
            #expect(model.selection == items[target].id)
        }
        for target in [11, 8, 5, 4, 2, 2] {
            model.move(-1, vertical: true)
            #expect(model.selection == items[target].id)
        }
        model.chooseInLibrary(items[7], extending: false, range: true)
        #expect(model.multi == Set(items[2...7].map(\.id)))
        model.chooseInLibrary(items[1], extending: false, range: true)
        #expect(model.multi == Set(items[1...2].map(\.id)))
        model.libraryColumns = 2
        model.move(1, vertical: true)
        #expect(model.selection == items[3].id)
        #expect(model.multi.isEmpty)
    }
}

@MainActor @Test func openingShelfPublishesOneFreshPageWithoutResettingQueuedItems() throws {
    try temporaryHistory { store in
        let link = try store.insert(Entry(kind: .link, text: "https://example.org/reading", source: "Safari"))
        let board = Board(name: "Reading", color: 2)
        try store.save(board, pinning: link.id)
        let model = Browser(store)
        model.pinboard = board.id
        model.filter = .links
        model.query = "reading"
        model.multi = [link.id]
        model.queue = [link.id]
        let newest = try store.insert(Entry(kind: .text, text: "Newest", source: "Notes"))
        var pages = [[UUID]]()
        let observe = model.$items.dropFirst().sink { pages.append($0.map(\.id)) }
        defer { observe.cancel() }
        model.openShelf()
        #expect(pages == [[newest.id, link.id]])
        #expect(model.queue == [link.id])
        #expect(model.multi.isEmpty)
        #expect(model.selection == newest.id)
        #expect(model.pinboard == nil && model.filter == .all && model.query.isEmpty)
        model.query = "reading"
        #expect(model.selection == link.id)
        #expect(pages.count == 2)
    }
}

@MainActor @Test func daySectionsFollowTheLocalClockAcrossBothDaylightSavingChanges() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    #expect(Library.sections([], calendar: calendar).isEmpty)
    for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
        let midnight = try #require(calendar.date(from: DateComponents(year: 2024, month: month, day: day)))
        let seconds = hours * 3600
        let rows = [seconds, seconds - 1, 7200, 0, -1].map { offset in
            Entry(date: midnight.addingTimeInterval(Double(offset)), kind: .text, text: "Row", source: "Notes")
        }
        let result = Library.sections(rows, calendar: calendar)
        #expect(result.map { $0.items.count } == [1, 3, 1])
        #expect(result.flatMap { $0.items } == rows)
        #expect(result.map(\.id).contains(midnight))
    }
}

@MainActor @Test func doubleClicksRespectSelectionModifiersAndQueueMode() throws {
    try temporaryHistory { store in
        let item = try store.insert(Entry(kind: .link, text: "https://example.org/one", source: "Safari"))
        let browser = Browser(store)
        var transfers = [UUID]()
        browser.act = { action, entry in if case .paste = action { transfers.append(entry.id) } }
        for flags: NSEvent.ModifierFlags in [.command, .shift, .control, .option, [.shift, .command]] {
            browser.activate(item, inLibrary: true, modifiers: flags)
        }
        browser.queuing = true
        browser.activate(item, inLibrary: false, modifiers: [])
        #expect(transfers.isEmpty)
        browser.activate(item, inLibrary: true, modifiers: [])
        browser.queuing = false
        browser.activate(item, inLibrary: false, modifiers: .capsLock)
        #expect(transfers == [item.id, item.id])
        browser.query = "unmatched"
        browser.activate(item, inLibrary: true, modifiers: [])
        #expect(transfers.count == 2)
    }
}

@MainActor @Test func scrollingReanchorsOnlyOnAResetEvenWhenTheTopMatchIsUnchanged() throws {
    try temporaryHistory { store in
        let old = try store.insert(Entry(kind: .text, text: "Stash example", source: "Test"))
        let top = try store.insert(Entry(kind: .text, text: "Stash latest", source: "Test"))
        let browser = Browser(store)
        var point = browser.scrollTarget
        #expect(point.selection == top.id)
        browser.query = "Stash"
        #expect(browser.scrollTarget.selection == top.id && browser.scrollTarget.page != point.page)
        point = browser.scrollTarget
        browser.filter = .text
        #expect(browser.scrollTarget.selection == top.id && browser.scrollTarget.page != point.page)
        point = browser.scrollTarget
        browser.more()
        browser.reload()
        #expect(browser.scrollTarget == point)
        browser.selection = old.id
        #expect(browser.scrollTarget.selection == old.id && browser.scrollTarget.page == point.page)
        browser.openShelf()
        point = browser.scrollTarget
        browser.openShelf()
        #expect(browser.scrollTarget.selection == top.id && browser.scrollTarget.page != point.page)
    }
}

@MainActor @Test func shelfTypesFilterWithinThePinboardAndCountTheScope() throws {
    try temporaryHistory { store in
        let board = Board(name: "Bugs", color: 0)
        try store.save(board)
        let shot = try store.insert(Entry(kind: .screenshot, text: "Checkout shot", source: "Safari", boards: [board.id]))
        let movie = try store.insert(Entry(kind: .recording, text: "Checkout repro", source: "Safari", boards: [board.id]))
        let note = try store.insert(Entry(kind: .text, text: "Checkout steps", source: "Notes", favorite: true, boards: [board.id]))
        try store.insert(Entry(kind: .text, text: "Groceries", source: "Notes"))
        try store.insert(Entry(kind: .image, text: "Copied photo", source: "Preview"))
        let shelf = Browser(store)
        #expect(shelf.scopedCounts[.all] == 5 && shelf.scopedCounts[.captures] == 3 && shelf.scopedCounts[.clipboard] == 2)
        shelf.pinboard = board.id
        #expect(Set(shelf.items.map(\.id)) == [shot.id, movie.id, note.id])
        #expect(shelf.scopedCounts[.all] == 3 && shelf.scopedCounts[.captures] == 2 && shelf.scopedCounts[.text] == 1)
        #expect(shelf.scopedCounts[.favorites] == 1 && shelf.scopedCounts[.links] == nil)
        shelf.filter = .captures
        #expect(Set(shelf.items.map(\.id)) == [shot.id, movie.id])
        shelf.query = "repro"
        #expect(shelf.items.map(\.id) == [movie.id])
        #expect(shelf.scopedCounts[.all] == 1 && shelf.scopedCounts[.captures] == 1 && shelf.scopedCounts[.text] == nil)
        // Sidebar totals stay global.
        #expect(shelf.counts[.all] == 5 && shelf.counts[.board(board.id)] == 3)
        // Removing the board elsewhere returns the Shelf to its Inbox.
        try store.removeBoard(board.id)
        shelf.reload()
        #expect(shelf.pinboard == nil && shelf.items.map(\.id) == [movie.id])
    }
}

@MainActor @Test func shelfAndLibraryKeepIndependentScopes() throws {
    try temporaryHistory { store in
        let link = try store.insert(Entry(kind: .link, text: "https://example.org/a", source: "Safari"))
        let note = try store.insert(Entry(kind: .text, text: "Note", source: "Notes"))
        let shelf = Browser(store), library = Browser(store, library: true)
        library.filter = .links
        library.query = "example"
        library.chooseInLibrary(link, extending: false)
        shelf.filter = .text
        shelf.openShelf()
        #expect(library.filter == .links && library.query == "example" && library.multi == [link.id])
        #expect(shelf.selection == note.id && shelf.filter == .all)
        library.pasteQueue = shelf
        library.queueOwner.enqueue(link)
        #expect(shelf.queue == [link.id] && library.queue.isEmpty)
    }
}

@MainActor @Test func queueModeClicksToggleMembershipWithoutMovingTheSelection() throws {
    try temporaryHistory { store in
        let first = try store.insert(Entry(kind: .text, text: "First", source: "Notes"))
        let second = try store.insert(Entry(kind: .text, text: "Second", source: "Notes"))
        let shelf = Browser(store)
        #expect(shelf.selection == second.id)
        shelf.queuing = true
        shelf.choose(first)
        let head = Card(model: shelf, item: first, index: 1)
        let focused = Card(model: shelf, item: second, index: 0)
        #expect(head.position == 0 && !head.selected && !head.cursor)
        #expect(focused.position == nil && focused.selected && focused.cursor)
        shelf.choose(second)
        #expect(shelf.queue == [first.id, second.id] && shelf.selection == second.id)
        shelf.choose(first)
        #expect(shelf.queue == [second.id] && shelf.selection == second.id)
        let queued = Card(model: shelf, item: second, index: 0), unqueued = Card(model: shelf, item: first, index: 1)
        #expect(queued.selected && queued.position == 0 && queued.cursor)
        #expect(!unqueued.selected && !unqueued.cursor)
        shelf.queuing = false
        shelf.choose(first)
        #expect(shelf.selection == first.id)
    }
}

@Test func singleFileCardsUseTheSingularLabel() {
    #expect(Entry(kind: .file, text: "/tmp/a.pdf", source: "Finder").kindLabel == L("File", "文件"))
    #expect(Entry(kind: .file, text: "/tmp/a.pdf\n/tmp/b.pdf", source: "Finder").kindLabel == Kind.file.title)
    #expect(Entry(kind: .text, text: "x", source: "Notes").kindLabel == Kind.text.title)
}

@MainActor @Test func inspectorDescribesUsageAndShowsContentByType() throws {
    #expect(Detail.pasted(0) == L("Never", "从未") && Detail.pasted(1) == L("Once", "1 次"))
    #expect(Detail.pasted(5) == "5" + L(" times", " 次"))
    #expect(Detail.colorFormats("#5B8DEF") == "#5B8DEF\nrgb(91, 141, 239)\nhsl(220, 82%, 65%)")
    #expect(Detail.colorFormats("#FFFFFF80")?.hasSuffix("hsl(0, 0%, 100%) · 50%") == true)
    #expect(Detail.colorFormats("blue") == nil)
    let code = Detail.content(Entry(kind: .code, text: "git switch -c", source: "Terminal"))
    #expect(code.count == 1 && code[0].mono && code[0].text == "git switch -c")
    let translation = Detail.content(Entry(kind: .translation, text: "你好", source: "Stash", original: "Hello"))
    #expect(translation.map(\.text) == ["Hello", "你好"])
    let files = Detail.content(Entry(kind: .file, text: "/a.pdf\n/b.pdf", source: "Finder"))
    #expect(files.first?.title == L("Paths", "路径") && files.first?.mono == true)
    #expect(Detail.content(Entry(kind: .screenshot, text: "Shot", source: "App")).isEmpty)
    #expect(Detail.content(Entry(kind: .text, text: String(repeating: "a", count: 5000), source: "Notes"))[0].text.count == 4001)
}

@MainActor @Test func librarySelectionActsOnEveryChosenItem() throws {
    try temporaryHistory { store in
        let old = try store.insert(Entry(kind: .text, text: "Old", source: "Notes", favorite: true))
        let middle = try store.insert(Entry(kind: .code, text: "let x = 1", source: "Xcode"))
        let new = try store.insert(Entry(kind: .link, text: "https://example.org", source: "Safari"))
        let shelf = Browser(store)
        let library = Browser(store, library: true)
        library.pasteQueue = shelf
        var announced = [String]()
        library.announce = { announced.append($0) }
        library.onChange = { shelf.reload() }
        #expect(library.chosenItems.isEmpty)
        library.chooseInLibrary(library.items[0], extending: false, range: false)
        library.chooseInLibrary(library.items[2], extending: false, range: true)
        // List order, newest first, whichever end the range started from.
        #expect(library.chosenItems.map(\.id) == [new.id, middle.id, old.id])

        // One favorite among them: the first toggle favorites all, the second clears all.
        library.toggleFavorite(library.chosenItems)
        #expect(try [old, middle, new].allSatisfy { try store.item($0.id)?.favorite == true })
        let shelfFavorites = shelf.items.allSatisfy { $0.favorite }
        #expect(shelfFavorites)
        library.toggleFavorite(library.chosenItems)
        #expect(try [old, middle, new].allSatisfy { try store.item($0.id)?.favorite == false })
        #expect(library.multi.count == 3)

        // Queue on the Shelf in list order, never twice.
        shelf.queue = [middle.id]
        library.queueSelection()
        #expect(shelf.queue == [middle.id, new.id, old.id])
        #expect(library.queue.isEmpty)
        library.queueSelection()
        #expect(shelf.queue == [middle.id, new.id, old.id])
        #expect(announced.count == 2)

        // A new pinboard takes the whole selection in one save.
        library.startBoard(pinning: library.chosenItems, inLibrary: true)
        var board = try #require(library.editingBoard)
        board.name = "Batch"
        library.board(board)
        #expect(try [old, middle, new].allSatisfy { try store.item($0.id)?.boards == [board.id] })
        library.modify(all: library.chosenItems) { $0.boards.remove(board.id) }
        #expect(try [old, middle, new].allSatisfy { try store.item($0.id)?.boards.isEmpty == true })

        library.collapseSelection()
        #expect(library.multi == [old.id] && library.chosenItems.isEmpty)
        #expect(library.selection == old.id)
    }
}

@Test func longPathsKeepTheirFileNameAndExtension() {
    let directory = "/tmp/" + String(repeating: "文件夹/", count: 36)
    var entry = Entry(kind: .file, text: directory + "QA-final.png", source: "Finder")
    #expect(entry.displayTitle == "QA-final.png")
    #expect(entry.subtitle == "PNG")
    entry.text += "\n/tmp/second.jpg"
    #expect(entry.displayTitle.hasSuffix("QA-final.png"))
    #expect(entry.subtitle == "PNG")
}

@MainActor @Test func pinboardNamesAreUniqueForEditsAndOldDuplicatesRemainDistinguishable() throws {
    try temporaryHistory { store in
        let original = Board(name: "Work", color: 0)
        let other = Board(name: "Other", color: 2)
        try store.save(original)
        try store.save(other)
        let model = Browser(store)
        model.failed = { _ in }
        model.board(Board(name: " work ", color: 0))
        var rename = other
        rename.name = "WORK"
        model.board(rename)
        #expect(try store.boards() == [original, other])
        var edit = original
        edit.name = "  work  "
        model.board(edit)
        #expect(try store.boards().map(\.name) == ["work", "Other"])
        try store.save(rename)
        model.reload()
        #expect(Set(model.boards.map(model.boardLabel)).count == 2)
    }
}

@MainActor @Test func thumbnailsFollowMediaReplacementAndDeletion() throws {
    func png(_ width: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: 20, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage().flatMap(Bitmap.png))
    }
    try temporaryHistory { store in
        let entry = try store.insert(Entry(kind: .screenshot, text: "Test", source: "Test"),
                                     payload: png(50), thumbnail: png(30))
        #expect(store.thumbnail(for: entry)?.representations.first?.pixelsWide == 30)
        let edited = try store.saveEdit(entry.id, replacing: nil, rendered: png(40), layers: Data([1]),
                                        thumbnail: png(25), detail: "Edited")
        #expect(store.thumbnail(for: edited)?.representations.first?.pixelsWide == 25)
        try store.delete([entry.id])
        #expect(store.thumbnail(for: edited) == nil)
    }
}
