import Foundation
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
