import Foundation
import Testing
import StashSync
@testable import Stash

@Test func savedRulesApplyBeforePagingAndStayLocal() throws {
    try temporaryHistory { history in
        let source = "Designer's Mac \"✓\""
        let first = Entry(date: Date(timeIntervalSince1970: 10), kind: .image, text: "First", source: source,
                          ocr: "预算审批", favorite: true)
        var second = Entry(date: Date(timeIntervalSince1970: 15), kind: .image, text: "Second", source: source,
                           ocr: "报价", favorite: true)
        try history.insert(first, payload: Data([1]))
        try history.insert(second, payload: Data([2]))
        for index in 0..<120 {
            let item = Entry(kind: .image, text: "New \(index)", source: source, ocr: index % 2 == 0 ? "" : "预算",
                             favorite: index % 2 == 0)
            try history.insert(item, payload: Data([3]))
        }
        try history.insert(Entry(kind: .screenshot, text: "Other kind", source: source, ocr: "预算", favorite: true),
                           payload: Data([4]))
        try history.insert(Entry(kind: .image, text: "Other source", source: "Browser", ocr: "预算", favorite: true),
                           payload: Data([5]))
        let before = try history.snapshot()
        let rule = try history.saveFilter(SmartFilter(name: "  Design  ", source: source, kind: .image,
                                                      requiresOCR: true, favoritesOnly: true))
        #expect(rule.name == "Design")
        #expect(try history.snapshot().map(\.id) == before.map(\.id))
        #expect(try history.counts()[.smart(rule)] == 2)
        #expect(try history.list(limit: 1, filter: .smart(rule)) == [second])
        #expect(try history.list("算审", limit: 1, filter: .smart(rule)) == [first])
        #expect(try history.list("missing", filter: .smart(rule), previewMatches: [second.id, first.id]) == [second, first])
        second.favorite = false
        try history.update(second)
        #expect(try history.counts()[.smart(rule)] == 1)
        let reopened = try History(root: history.root)
        #expect(try reopened.smartFilters() == [rule])
        var edit = rule
        edit.name = "All images"
        edit.favoritesOnly = false
        try reopened.saveFilter(edit)
        #expect(try reopened.smartFilters() == [edit])
        #expect(try reopened.counts()[.smart(rule)] == nil)
        #expect(try reopened.counts()[.smart(edit)] == 62)
        let ordered = try reopened.list(limit: -1)
        try reopened.removeFilter(rule.id)
        #expect(try reopened.smartFilters().isEmpty)
        #expect(try reopened.counts()[.smart(edit)] == nil)
        #expect(try reopened.list(limit: -1) == ordered)
    }
}

@Test func savedRuleNamesConditionsAndLegacyImport() throws {
    let domain = "Stash.SmartRules." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    try temporaryHistory { history in
        let key = "smartSources"
        defaults.set("Safari\nNotes\nSafari\n", forKey: key)
        let collision = try history.saveFilter(SmartFilter(name: SmartFilter.from("Safari").name, kind: .link))
        try history.importSourceFilters(defaults)
        #expect(defaults.object(forKey: key) == nil)
        let rules = try history.smartFilters()
        #expect(rules.count == 3)
        #expect(rules.compactMap(\.source) == ["Safari", "Notes"])
        defaults.set("Safari\nNotes", forKey: key)
        try history.importSourceFilters(defaults)
        #expect(try history.smartFilters() == rules)
        #expect(throws: StorageError.self) { try history.saveFilter(SmartFilter(name: " ", kind: .text)) }
        #expect(throws: StorageError.self) { try history.saveFilter(SmartFilter(name: "No conditions")) }
        #expect(throws: StorageError.self) { try history.saveFilter(SmartFilter(name: "Invalid", kind: .link, requiresOCR: true)) }
        #expect(throws: StorageError.self) { try history.saveFilter(SmartFilter(name: collision.name.uppercased(), source: "A")) }
        #expect(try history.counts()[.smart(collision)] == 0)
        let link = try history.insert(Entry(kind: .link, text: "https://example.org", source: "Safari"))
        #expect(try history.counts()[.smart(collision)] == 1)
        #expect(try history.list(filter: .smart(collision)) == [link])
        try history.delete([link.id])
        #expect(try history.counts()[.smart(collision)] == 0)
        #expect(try history.smartFilters() == rules)
    }
}

@MainActor @Test func savedRulesCanBeEditedReopenedAndRemovedWithoutTouchingItems() throws {
    try temporaryHistory { store in
        let link = Entry(kind: .link, text: "https://example.org/reading", source: "Safari")
        try store.insert(link)
        try store.insert(Entry(kind: .text, text: "Read next", source: "Notes"))
        let library = Browser(store)
        library.library = true
        library.startFilter(source: "Safari")
        let source = try #require(library.editingFilter)
        try library.saveFilter(source)
        #expect(library.editingFilter == nil)
        #expect(library.filter == .smart(source))
        #expect(library.selection == link.id)
        library.startFilter(source: "Safari")
        #expect(library.editingFilter?.id == source.id)
        var rule = source
        rule.name = "Reading list"
        rule.kind = .link
        rule.favoritesOnly = true
        try library.saveFilter(rule)
        #expect(library.savedFilters == [rule])
        #expect(library.items.isEmpty)
        #expect(library.counts[.smart(rule)] == 0)
        #expect(library.counts[.smart(source)] == nil)
        library.modify(link) { $0.favorite = true }
        #expect(library.items.map(\.id) == [link.id])

        let reopened = Browser(try History(root: store.root))
        #expect(reopened.savedFilters == [rule])
        #expect(reopened.sources(including: "Mail") == ["Mail", "Notes", "Safari"])
        reopened.filter = .favorites
        reopened.startFilter()
        let draft = try #require(reopened.editingFilter)
        #expect(draft.favoritesOnly)
        #expect(throws: StorageError.self) { try reopened.saveFilter(draft) }
        #expect(reopened.editingFilter == draft)
        reopened.filter = .smart(rule)
        reopened.query = "reading"
        try reopened.removeFilter(rule)
        #expect(reopened.query == "reading")
        #expect(reopened.savedFilters.isEmpty)
        #expect(reopened.filter == .all)
        reopened.query = ""
        #expect(reopened.items.count == 2)
        #expect(try store.smartFilters().isEmpty)
    }
}
