import Foundation
import Testing
@testable import Stash

@Test func filteringPagesAfterSearchAndBeforeLimit() throws {
    try temporaryHistory { store in
        let board = Board(name: "Inbox", color: 0)
        try store.save(board)
        let source = "Browsing ')?"
        for (index, kind) in Kind.allCases.enumerated() {
            let entry = Entry(date: Date(timeIntervalSince1970: Double(index)), kind: kind,
                              text: "Sample screenshot \(index)", source: kind == .color ? source : "Editor",
                              ocr: kind == .image ? "中文识别" : "", favorite: kind == .rich,
                              boards: kind == .screenshot ? [board.id] : [])
            try store.insert(entry)
        }
        let cases: [(Filter, Set<Kind>)] = [
            (.captures, [.screenshot, .image]), (.text, [.text, .rich, .code]),
            (.clipboard, [.image, .text, .rich, .code, .link, .color, .file]),
            (.links, [.link]), (.colors, [.color]), (.files, [.file]),
            (.recordings, [.recording]), (.translations, [.translation]),
            (.ocr, [.image]), (.favorites, [.rich]), (.source(source), [.color]), (.board(board.id), [.screenshot])
        ]
        for (filter, expected) in cases {
            let entries = try store.list("sam", filter: filter)
            #expect(try store.counts()[filter] == expected.count)
            #expect(Set(entries.map(\.kind)) == expected)
            let page = try store.list("eensh", limit: 1, filter: filter)
            #expect(page == Array(entries.prefix(1)))
            #expect(try store.list("missing", filter: filter).isEmpty)
        }
        #expect(try store.list("文识", filter: .ocr).count == 1)
        try store.removeBoard(board.id)
        #expect(try store.counts()[.board(board.id)] == nil)
        #expect(try store.counts()[.all] == Kind.allCases.count)
        #expect(try store.list(filter: .board(board.id)).isEmpty)
    }
}

@Test func explicitReplicaIdentityAndCollisionProtection() throws {
    try temporaryHistory { store in
        let payload = Data([1, 2, 3])
        let original = try store.insert(Entry(kind: .image, text: "Photo", source: "Editor"), payload: payload)
        var replica = original
        replica.id = UUID()
        let inserted = try store.insert(replica, payload: payload, deduplicate: false)
        #expect(inserted.id == replica.id)
        #expect(try store.list().count == 2)
        #expect(throws: (any Error).self) {
            try store.insert(original, payload: Data([4]), deduplicate: false)
        }
        #expect(try Data(contentsOf: store.url(original)) == payload)
    }
}
