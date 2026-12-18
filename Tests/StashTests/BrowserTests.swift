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
        let model = Browser(store)
        model.library = true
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
