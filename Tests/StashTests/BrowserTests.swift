import Foundation
import Testing
@testable import Stash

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
        #expect(model.next?.id == two.id)
        model.query = "missing"
        #expect(model.items.isEmpty)
        #expect(model.selection == nil)
    }
}
