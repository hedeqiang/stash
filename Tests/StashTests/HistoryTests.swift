import Foundation
import SQLite3
import Testing
@testable import Stash

func temporaryHistory(_ test: (History) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try test(History(root: root))
}

@Test func pinRetentionAndDeletion() throws {
    try temporaryHistory { store in
        let board = Board(name: "QA", color: 0)
        try store.save(board)
        var photo = Entry(kind: .screenshot, text: "Example", source: "Studio")
        photo.boards.insert(board.id)
        try store.insert(photo, payload: Data([1]), thumbnail: Data([2]))
        photo.ocr = "汉字识别 70% #abc"
        try store.update(photo)
        try store.clean(before: .distantFuture)
        #expect(try store.list("字识").first == photo)
        #expect(try store.list("%").count == 1)
        #expect(try store.list("\"").isEmpty)
        #expect(try store.boards() == [board])
        try store.removeBoard(board.id)
        try store.clean(before: .distantFuture)
        #expect(try store.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.directory(photo.id).path))
    }
}

@Test func favoritesSurviveRetentionAndBoardDeletionReportsWhatLosesProtection() throws {
    try temporaryHistory { store in
        let board = Board(name: "QA", color: 0), other = Board(name: "Keep", color: 1)
        try store.save(board)
        try store.save(other)
        let old = Date(timeIntervalSince1970: 1_000)
        var only = Entry(date: old, kind: .text, text: "only", source: "A")
        only.boards = [board.id]
        var both = Entry(date: old, kind: .text, text: "both", source: "A")
        both.boards = [board.id, other.id]
        var starred = Entry(date: old, kind: .text, text: "starred", source: "A")
        starred.boards = [board.id]
        starred.favorite = true
        let plain = Entry(date: old, kind: .text, text: "plain", source: "A")
        for entry in [only, both, starred, plain] { try store.insert(entry) }
        #expect(try store.unprotectedCount(removingBoard: board.id) == 1)
        #expect(try store.unprotectedCount(removingBoard: other.id) == 0)
        #expect(try store.expiredCount(before: .distantFuture) == 1)
        try store.removeBoard(board.id)
        #expect(try store.expiredCount(before: .distantFuture) == 2)
        #expect(try store.expiredCount(before: old) == 0)
        try store.clean(before: .distantFuture)
        #expect(Set(try store.list().map(\.text)) == ["both", "starred"])
        // Unfavoriting an item with no pinboard returns it to retention.
        starred.boards = []
        starred.favorite = false
        try store.update(starred)
        try store.clean(before: .distantFuture)
        #expect(try store.list().map(\.text) == ["both"])
    }
}

@Test func favoritesSavedByOlderVersionsAreProtectedOnOpen() throws {
    try temporaryHistory { store in
        var starred = Entry(date: Date(timeIntervalSince1970: 1_000), kind: .text, text: "starred", source: "A")
        starred.favorite = true
        try store.insert(starred)
        // Simulate a row written before favorites counted as protected.
        var db: OpaquePointer?
        #expect(sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE entries SET pinned=0", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        try store.clean(before: .distantFuture)
        #expect(try store.list().count == 1)
        let reopened = try History(root: store.root)
        var pinned = -1
        #expect(sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &db) == SQLITE_OK)
        sqlite3_exec(db, "SELECT pinned FROM entries", { context, _, values, _ in
            context?.assumingMemoryBound(to: Int.self).pointee = Int(atoi(values![0]!))
            return 0
        }, &pinned, nil)
        sqlite3_close(db)
        #expect(pinned == 1)
        try reopened.clean(before: .distantFuture)
        #expect(try reopened.list().count == 1)
    }
}

@Test func deduplicationAndPersistence() throws {
    try temporaryHistory { store in
        var item = Entry(kind: .translation, text: "Today", source: "Stash", original: "今天")
        item.favorite = true
        try store.insert(item)
        let copy = Entry(kind: .translation, text: "Today", source: "Other", original: "今天")
        let recent = try store.insert(copy)
        #expect(recent.favorite && recent.id == item.id)
        let other = try History(root: store.root)
        #expect(try other.list("今天") == [recent])
        #expect(try other.list("tod") == [recent])
        #expect(try other.list().count == 1)
    }
}

@Test func searchTenThousand() throws {
    try temporaryHistory { store in
        for i in 0..<10000 {
            try store.insert(Entry(kind: .text, text: "Line \(i) 搜索样本", source: "Test"))
        }
        let clock = ContinuousClock()
        for (term, filter, expected) in [("9999", Filter.all, 1), ("Line", .text, 100),
                                         ("索样", .all, 100), ("missing", .source("Test"), 0)] {
            let start = clock.now
            let results = try store.list(term, limit: 100, filter: filter)
            let duration = start.duration(to: clock.now)
            print("10k history, \(term), \(filter): \(duration)")
            #expect(results.count == expected)
            #expect(results.allSatisfy { $0.text.contains(term) })
        }
    }
}

private struct ImageDraft {
    let number: UInt8
    var rendered: Data { Data([1, number]) }
    var layers: Data { Data("{\"revision\":\(number)}".utf8) }
    var thumb: Data { Data([2, number]) }

    func save(_ store: History, _ id: UUID, replacing previous: ImageDraft?) throws -> Entry {
        try store.saveEdit(id, replacing: previous?.layers, rendered: rendered, layers: layers, thumbnail: thumb,
                           detail: "Revision \(number)")
    }

    func verify(_ store: History, _ item: Entry) throws {
        #expect(try store.item(item.id) == item)
        #expect(item.edited)
        #expect(try Data(contentsOf: store.url(item, item.filename)) == Data([7, 8, 9]))
        #expect(try Data(contentsOf: store.url(item)) == rendered)
        #expect(try store.editLayers(for: item) == layers)
        #expect(try Data(contentsOf: store.url(item, "thumb.png")) == thumb)
        #expect(try Data(contentsOf: store.url(item, "notes.bin")) == Data([6]))
        let pending = store.root.appendingPathComponent(".pending-import")
        #expect(try FileManager.default.contentsOfDirectory(atPath: pending.path).isEmpty)
    }
}

@Test func copyingTheOriginalAfterEditingKeepsBothImages() throws {
    try temporaryHistory { store in
        let bytes = Data([7, 8, 9])
        let board = Board(name: "Review", color: 1)
        try store.save(board)
        let image = Entry(kind: .image, text: "Image", source: "Canvas", favorite: true, boards: [board.id])
        try store.insert(image, payload: bytes, thumbnail: Data([0]))
        let draft = ImageDraft(number: 1)
        let edited = try draft.save(store, image.id, replacing: nil)
        let reopened = try History(root: store.root)
        let fresh = Entry(kind: .image, text: image.text, source: "New copy")
        let copy = try reopened.insert(fresh, payload: bytes, thumbnail: Data([3]))
        #expect(copy == fresh)
        #expect(try Data(contentsOf: reopened.url(copy)) == bytes)
        #expect(try reopened.item(image.id) == edited)
        #expect(try reopened.editLayers(for: edited) == draft.layers)
        #expect(try Data(contentsOf: reopened.url(edited)) == draft.rendered)
        #expect(try reopened.list(filter: .board(board.id)) == [edited])
        // A second copy must deduplicate with the fresh version, even when
        // the older annotated record is first in the original digest index.
        let again = Entry(kind: .image, text: image.text, source: "Third copy")
        let promoted = try reopened.insert(again, payload: bytes)
        #expect(promoted.id == fresh.id)
        #expect(promoted.source == again.source)
        #expect(try reopened.list() == [promoted, edited])
    }
}

@Test func annotationRevisionRollbackAndRetry() throws {
    try temporaryHistory { store in
        let item = Entry(kind: .screenshot, text: "Fixture", source: "Canvas", favorite: true,
                         pastes: 4, boards: [UUID()])
        try store.insert(item, payload: Data([7, 8, 9]), thumbnail: Data([0]))
        try Data([6]).write(to: store.url(item, "notes.bin"))
        let first = ImageDraft(number: 1), draft = ImageDraft(number: 2)
        var saved = try first.save(store, item.id, replacing: nil)
        saved.ocr = "IndexedFirstRevision"
        try store.update(saved)
        try first.verify(store, saved)

        // Failure while writing the second file must leave the live directory untouched.
        #expect(throws: CocoaError.self) {
            try store.importMedia(saved) { stage in
                try draft.rendered.write(to: stage.appendingPathComponent("rendered.png"))
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        try first.verify(store, saved)

        // Fail after swapping directories and updating FTS, just before the shared commit.
        var connection: OpaquePointer?
        let result = sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &connection)
        defer { sqlite3_close(connection) }
        try #require(result == SQLITE_OK)
        let trigger = """
          CREATE TRIGGER fail_revision BEFORE INSERT ON committed_imports
          BEGIN SELECT RAISE(ABORT, 'injected commit failure'); END
          """
        try #require(sqlite3_exec(connection, trigger, nil, nil, nil) == SQLITE_OK)
        #expect(throws: StorageError.self) { try draft.save(store, item.id, replacing: first) }
        try first.verify(store, saved)
        let reopened = try History(root: store.root)
        try first.verify(reopened, saved)
        #expect(try reopened.list("IndexedFirstRevision") == [saved])

        // Retry the same draft without reopening the editor or losing local metadata.
        try #require(sqlite3_exec(connection, "DROP TRIGGER fail_revision", nil, nil, nil) == SQLITE_OK)
        let updated = try draft.save(store, item.id, replacing: first)
        try draft.verify(store, updated)
        let latest = try History(root: store.root)
        try draft.verify(latest, updated)
        #expect(updated.ocr.isEmpty && updated.favorite && updated.pastes == 4 && updated.boards == item.boards)
        #expect(try latest.list("IndexedFirstRevision").isEmpty)
        #expect(try latest.list("Revision 2") == [updated])
    }
}

@Test func annotationStaleWindowsMissingLayersAndDeletion() throws {
    try temporaryHistory { store in
        let item = Entry(kind: .image, text: "Fixture", source: "Test")
        try store.insert(item, payload: Data([7, 8, 9]))
        try Data([6]).write(to: store.url(item, "notes.bin"))
        let first = ImageDraft(number: 1), draft = ImageDraft(number: 2)
        let saved = try first.save(store, item.id, replacing: nil)
        #expect(throws: StorageError.self) { try draft.save(store, item.id, replacing: nil) }
        try first.verify(store, saved)
        try FileManager.default.removeItem(at: store.url(saved, "layers.json"))
        #expect(throws: CocoaError.self) { try store.editLayers(for: saved) }
        #expect(throws: CocoaError.self) { try draft.save(store, item.id, replacing: first) }
        #expect(try Data(contentsOf: store.url(saved)) == first.rendered)
        try store.delete([item.id])
        #expect(throws: StorageError.self) { try draft.save(store, item.id, replacing: first) }
        #expect(try store.item(item.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.directory(item.id).path))
    }
}

@Test func titleSkipsEmptyLinesAndStopsAtTheFirstLineOr96Characters() {
    func title(_ text: String) -> String { Entry(kind: .code, text: text, source: "Test").title }
    #expect(title("") == Kind.code.title)
    #expect(title("\r\n\n\u{2028}\u{2029}") == Kind.code.title)
    #expect(title("\n\r\n  keep spaces \u{2028}next") == "  keep spaces ")
    #expect(title("first\r\n" + String(repeating: "tail\n", count: 200_000)) == "first")
    let prefix = String(repeating: "👩🏾‍💻", count: 96)
    #expect(title("\n" + prefix + "e\u{301} and more") == prefix)
}

@Test func successiveSearchesRecheckBytesAndMembershipEvenAcrossConnections() throws {
    try temporaryHistory { store in
        let writer = try History(root: store.root)
        var entry = try writer.insert(Entry(kind: .text, text: "Clipboard text", source: "Test"))
        #expect(try store.list("Clip") == [entry])
        #expect(try store.list("Clipboard") == [entry])
        entry.favorite = true
        try writer.update(entry)
        #expect(try store.list("Clipboard", filter: .favorites) == [entry])
        try writer.delete([entry.id])
        let replacement = try writer.insert(Entry(kind: .text, text: "Clipboard replacement", source: "Test"))
        #expect(try store.list("Clipboard") == [replacement])
        #expect(try store.list("Clipboard", filter: .favorites).isEmpty)
        try store.delete([replacement.id])
        #expect(try store.list().isEmpty)
    }
}
