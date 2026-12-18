import Foundation
import SQLite3
import Testing
@testable import Stash

@Test func interruptedMediaDeletionRecoversUsingSQLiteCommit() throws {
    try temporaryHistory { store in
        let files = FileManager.default
        let item = Entry(kind: .screenshot, text: "Document", source: "Viewer")
        try store.insert(item, payload: Data([1, 2]), thumbnail: Data([3]))
        let pending = store.root.appendingPathComponent(".pending-delete")
        let staged = pending.appendingPathComponent(item.id.uuidString)
        try files.createDirectory(at: pending, withIntermediateDirectories: false)
        try files.moveItem(at: store.directory(item.id), to: staged)
        let recovered = try History(root: store.root)
        #expect(try Data(contentsOf: recovered.url(item)) == Data([1, 2]))
        #expect(try Data(contentsOf: recovered.url(item, "thumb.png")) == Data([3]))
        #expect(try recovered.list("Document") == [item])
        #expect(!files.fileExists(atPath: staged.path))

        // Simulate a crash after SQLite committed, before the media directory was purged.
        try files.moveItem(at: store.directory(item.id), to: staged)
        try recovered.delete([item.id])
        #expect(files.fileExists(atPath: staged.path))
        let reopened = try History(root: store.root)
        #expect(try reopened.list("Document").isEmpty)
        #expect(!files.fileExists(atPath: staged.path))
        #expect(!files.fileExists(atPath: reopened.directory(item.id).path))
    }
}

@Test func failedRowDeletionRestoresStagedMediaAndIndex() throws {
    try temporaryHistory { store in
        let item = Entry(kind: .screenshot, text: "Document", source: "Viewer")
        try store.insert(item, payload: Data([1, 2]), thumbnail: Data([3]))
        var connection: OpaquePointer?
        let open = sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &connection)
        defer { sqlite3_close(connection) }
        try #require(open == SQLITE_OK)
        let sql = "CREATE TRIGGER prevent_delete BEFORE DELETE ON entries BEGIN SELECT RAISE(ABORT, 'busy'); END"
        let status = sqlite3_exec(connection, sql, nil, nil, nil)
        try #require(status == SQLITE_OK)
        #expect(throws: StorageError.self) { try store.delete([item.id]) }
        #expect(try Data(contentsOf: store.url(item)) == Data([1, 2]))
        #expect(try Data(contentsOf: store.url(item, "thumb.png")) == Data([3]))
        #expect(try store.list("Document") == [item])
    }
}
