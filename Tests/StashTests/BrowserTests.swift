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
        #expect(model.next?.id == two.id)
        model.query = "missing"
        #expect(model.items.isEmpty)
        #expect(model.selection == nil)
    }
}
