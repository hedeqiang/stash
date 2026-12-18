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
            // A copied image is a capture, never also a clipboard item.
            (.captures, [.screenshot, .image, .recording]), (.text, [.text, .rich, .code]),
            (.clipboard, [.text, .rich, .code, .link, .color, .file]),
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

@Test func globalSearchKeepsPageOrderAcrossTokenInfixAndCardMatches() throws {
    try temporaryHistory { store in
        var entries = [Entry]()
        for index in 0..<32 {
            // The oldest link is inserted last. Groups of four share a timestamp.
            let stamp = Date(timeIntervalSince1970: Double(10 - index / 4))
            let detail = index % 2 == 0 ? "café \(index) 随手笔记" : ""
            let entry = Entry(date: stamp, kind: .link, text: "https://example.org/path/\(index)?q=one",
                              source: "Browser", detail: detail)
            entries.append(try store.insert(entry))
        }
        let ids = entries.map(\.id)
        let cards = [ids[31], ids[1], ids[0], ids[1]]
        let expected = ids.indices.filter { $0.isMultiple(of: 2) || $0 == 1 || $0 == 31 }.map { ids[$0] }
        for limit in [0, 1, 3, 7, 16, 17, 18, 101, 501, 1_501, -1] {
            // "cafe" uses FTS diacritic folding. "手笔" requires literal substring matching.
            for term in [" cafe ", "手笔"] {
                let page = try store.list(term, limit: limit, previewMatches: cards)
                #expect(page.map(\.id) == Array(expected.prefix(limit < 0 ? expected.count : limit)))
            }
        }
        #expect(try store.list("/31?q=one", limit: 2).map(\.id) == [ids[31]])
        #expect(try store.list("no\"result", limit: 3, previewMatches: cards).map(\.id) == [ids[0], ids[1], ids[31]])
        #expect(try store.list("no\"result", limit: 3, filter: .text, previewMatches: cards).isEmpty)
        var old = entries[31]
        old.date = Date(timeIntervalSince1970: 100)
        try store.insert(old)
        #expect(try store.list("手笔", limit: 2, previewMatches: cards).map(\.id) == [ids[31], ids[0]])
        // Push all matches beyond the recent sample. Both plans must return
        // the exact same order even with a mixture of FTS, substring and preview IDs.
        let before = try store.list("手笔", limit: 10, previewMatches: cards)
        for index in 0..<110 {
            try store.insert(Entry(kind: .text, text: "New \(index)", source: "Notes"))
        }
        #expect(try store.list("手笔", limit: 10, previewMatches: cards) == before)
        #expect(try store.list("cafe", limit: 10, previewMatches: cards) == before)
    }
}
