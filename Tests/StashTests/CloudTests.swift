import Foundation
import SQLite3
import StashSync
import Testing
@testable import Stash

@Test func syncedHistoryRoundtrip() throws {
    try temporaryHistory { a in
        try temporaryHistory { b in
            let board = Board(name: "QA", color: 2)
            try a.save(board)
            let photo = Entry(kind: .screenshot, text: "Label", source: "Sketch", boards: [board.id])
            try a.insert(photo, payload: Data([2, 4]), thumbnail: Data([5]))
            try a.insert(Entry(kind: .file, text: "/private/example", source: "Finder"))
            let initial = try a.snapshot()
            #expect(initial.count == 2)
            for value in initial { try b.accept(.put(value)) }
            #expect(try b.boards() == [board])
            #expect(try b.list() == [photo])
            try a.delete([photo.id])
            #expect(try Data(contentsOf: b.url(photo)) == Data([2, 4]))
            #expect(try Data(contentsOf: b.url(photo, "thumb.png")) == Data([5]))
            let missing = SyncItem(id: photo.id, kind: .entry, data: try JSONEncoder().encode(photo))
            #expect(throws: StorageError.self) { try b.accept(.put(missing)) }
            #expect(try Data(contentsOf: b.url(photo)) == Data([2, 4]))
            try b.accept(.remove(.entry, photo.id))
            #expect(!FileManager.default.fileExists(atPath: b.directory(photo.id).path))
        }
    }
}

private func runSQL(_ sql: String, in store: History) throws {
    var db: OpaquePointer?
    let result = sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &db)
    defer { sqlite3_close(db) }
    try #require(result == SQLITE_OK)
    let status = sqlite3_exec(db, sql, nil, nil, nil)
    try #require(status == SQLITE_OK)
}

@Test(arguments: [true, false])
func interruptedReplacementKeepsMatchingMetadataAndPixels(committed: Bool) throws {
    try temporaryHistory { store in
        let files = FileManager.default
        let original = Entry(kind: .screenshot, text: "Before", source: "Canvas")
        try store.insert(original, payload: Data([1]), thumbnail: Data([2]))
        var updated = original
        updated.text = "After"
        let stage = store.root.appendingPathComponent(".pending-import/\(original.id.uuidString)")
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        let target = store.directory(original.id)
        try files.moveItem(at: target, to: stage.appendingPathComponent("old"))
        try files.createDirectory(at: target, withIntermediateDirectories: false)
        try Data([3]).write(to: store.url(updated))
        try Data([4]).write(to: store.url(updated, "thumb.png"))
        if committed {
            try store.update(updated)
            try runSQL("INSERT INTO committed_imports(id) VALUES('\(original.id.uuidString)')", in: store)
        }
        for _ in 0..<2 {
            let reopened = try History(root: store.root)
            let expected = committed ? updated : original
            #expect(try reopened.list(expected.text) == [expected])
            #expect(try reopened.list(committed ? "Before" : "After").isEmpty)
            #expect(try Data(contentsOf: reopened.url(expected)) == Data([committed ? 3 : 1]))
            #expect(try Data(contentsOf: reopened.url(expected, "thumb.png")) == Data([committed ? 4 : 2]))
            #expect(!files.fileExists(atPath: stage.path))
        }
    }
}

@Test func interruptedNewImportRemovesUncommittedMedia() throws {
    try temporaryHistory { store in
        let files = FileManager.default
        let entry = Entry(kind: .recording, text: "Draft", source: "App")
        let stage = store.root.appendingPathComponent(".pending-import/\(entry.id.uuidString)")
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        try Data().write(to: stage.appendingPathComponent("new"))
        try files.createDirectory(at: store.directory(entry.id), withIntermediateDirectories: false)
        try Data([1, 2]).write(to: store.url(entry))
        let reopened = try History(root: store.root)
        #expect(try reopened.item(entry.id) == nil)
        #expect(!files.fileExists(atPath: stage.path))
        #expect(!files.fileExists(atPath: store.directory(entry.id).path))
    }
}

@Test func mediaImportRollbackAndRetryWithPrivateDownload() throws {
    try temporaryHistory { store in
        let files = FileManager.default
        let old = Entry(kind: .recording, text: "Old", source: "App")
        try store.insert(old, payload: Data([1]))
        var next = old
        next.text = "New"
        let directory = store.root.appendingPathComponent("Sync/downloads", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(UUID().uuidString)
        try Data([3, 4]).write(to: temporary)
        let item = SyncItem(id: old.id, kind: .entry, data: try JSONEncoder().encode(next), files: ["clip.mp4": temporary])
        try runSQL("CREATE TRIGGER block_replace BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT,'busy'); END", in: store)
        #expect(throws: StorageError.self) { try store.accept(.put(item)) }
        #expect(try store.list("Old") == [old])
        #expect(try Data(contentsOf: store.url(old)) == Data([1]))
        try runSQL("DROP TRIGGER block_replace", in: store)
        try store.accept(.put(item))
        let source = try files.attributesOfItem(atPath: temporary.path)
        let installed = try files.attributesOfItem(atPath: store.url(next).path)
        #expect(source[.systemFileNumber] as? NSNumber == installed[.systemFileNumber] as? NSNumber)
        try files.removeItem(at: temporary)
        #expect(try store.list("New") == [next])
        #expect(try Data(contentsOf: store.url(next)) == Data([3, 4]))
        let pending = store.root.appendingPathComponent(".pending-import")
        #expect(try files.contentsOfDirectory(atPath: pending.path).isEmpty)
    }
}
