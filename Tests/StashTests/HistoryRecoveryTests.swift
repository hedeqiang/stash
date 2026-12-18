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

private func historyContainsBytes(_ value: String, at root: URL) throws -> Bool {
    for file in ["history.sqlite", "history.sqlite-wal"] {
        let url = root.appendingPathComponent(file)
        if FileManager.default.fileExists(atPath: url.path),
           try Data(contentsOf: url).range(of: Data(value.utf8)) != nil { return true }
    }
    return false
}

@Test func clearingHistoryRemovesDeletedTextFromFTSAndWAL() throws {
    try temporaryHistory { store in
        let marker = "private" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let board = Board(name: "Keep", color: 0)
        try store.save(board)
        // Multiple segments leave an old posting behind with ordinary FTS deletion.
        for index in 0..<401 {
            let target = index == 200
            try store.insert(Entry(kind: .text, text: target ? marker : "Other \(index)", source: "Test",
                                   boards: target ? [] : [board.id]))
        }
        try #require(try historyContainsBytes(marker, at: store.root))
        try store.clean(before: .distantFuture)
        #expect(try store.list(marker).isEmpty)
        #expect(try store.list("Other", limit: -1).count == 400)
        #expect(try !historyContainsBytes(marker, at: store.root))
    }
}

@Test func replacingOCRRemovesOldTextWithoutDroppingTheEntry() throws {
    try temporaryHistory { store in
        let marker = "private" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        var item = try store.insert(Entry(kind: .screenshot, text: "Page", source: "Test", ocr: marker))
        try #require(try historyContainsBytes(marker, at: store.root))
        item.ocr = "Revised contents"
        try store.update(item)
        #expect(try store.list("Revised") == [item])
        #expect(try !historyContainsBytes(marker, at: store.root))
    }
}

@Test func checkpointRetriesAfterAnEarlierReaderFinishes() throws {
    try temporaryHistory { store in
        let marker = "private" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let item = try store.insert(Entry(kind: .text, text: marker, source: "Test"))
        var reader: OpaquePointer?
        let open = sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &reader)
        defer { sqlite3_close(reader) }
        try #require(open == SQLITE_OK)
        try #require(sqlite3_exec(reader, "BEGIN; SELECT * FROM entries", nil, nil, nil) == SQLITE_OK)
        try store.delete([item.id])
        #expect(try store.item(item.id) == nil)
        try #require(sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        try store.insert(Entry(kind: .text, text: "Another", source: "Test"))
        #expect(try !historyContainsBytes(marker, at: store.root))
    }
}

@Test func upgradingAnExistingFTSIndexKeepsCurrentContentAndRemovesOldTokens() throws {
    try temporaryHistory { store in
        let item = try store.insert(Entry(kind: .text, text: "Current", source: "Test"))
        let marker = "legacy" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        var old: OpaquePointer?
        let open = sqlite3_open(store.root.appendingPathComponent("history.sqlite").path, &old)
        defer { sqlite3_close(old) }
        try #require(open == SQLITE_OK)
        let sql = """
            PRAGMA secure_delete=ON;
            INSERT INTO search(search,rank) VALUES('secure-delete',0);
            INSERT INTO search(rowid,body) VALUES(12345,'\(marker)');
            DELETE FROM search WHERE rowid=12345;
            """
        try #require(sqlite3_exec(old, sql, nil, nil, nil) == SQLITE_OK)
        let migrated = try History(root: store.root)
        #expect(try migrated.list("Current") == [item])
        #expect(try !historyContainsBytes(marker, at: store.root))
    }
}
