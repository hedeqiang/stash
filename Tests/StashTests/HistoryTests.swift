import Foundation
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
        let duration = try clock.measure {
            let results = try store.list("9999")
            #expect(results.map(\.text) == ["Line 9999 搜索样本"])
        }
        print("10k lookup:", duration)
    }
}
