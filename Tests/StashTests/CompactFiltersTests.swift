import Foundation
import Testing
@testable import Stash

@MainActor
struct CompactFiltersTests {
    @Test func narrowShelfShowsLinksInsteadOfEmptyCategories() throws {
        try temporaryHistory { store in
            let link = try store.insert(Entry(kind: .link, text: "https://example.org", source: "Browser"))
            let model = Browser(store)
            let shelf = ScopeBar(model: model, layout: ShelfLayout(.init(width: 900, height: 352)), showPausedEmptyState: false)
            #expect(shelf.compactFilters(limit: 3) == [.all, .links])
            #expect(shelf.compactFilters(limit: 2) == [.all, .links])
            #expect(shelf.filters.contains(.captures))
            model.filter = .links
            try store.delete([link.id])
            model.reload()
            #expect(shelf.compactFilters(limit: 3) == [.all, .links])
            #expect(shelf.compactFilters(limit: 1) == [.links])
            model.filter = .all
            #expect(shelf.compactFilters(limit: 3) == [.all])
        }
    }

    @Test func compactStripKeepsTheMenuOrderAndActiveTypeAtEachWidth() throws {
        try temporaryHistory { store in
            try store.insert(Entry(kind: .text, text: "Draft", source: "Notes"))
            try store.insert(Entry(kind: .link, text: "https://example.org", source: "Browser"))
            try store.insert(Entry(kind: .translation, text: "译文", source: "Stash"))
            let model = Browser(store)
            let shelf = ScopeBar(model: model, layout: ShelfLayout(.init(width: 900, height: 352)), showPausedEmptyState: false)
            #expect(shelf.compactFilters(limit: 4) == [.all, .text, .links, .translations])
            model.filter = .links
            #expect(shelf.compactFilters(limit: 3) == [.all, .text, .links])
            #expect(shelf.compactFilters(limit: 2) == [.all, .links])
            model.filter = .favorites
            #expect(shelf.compactFilters(limit: 3) == [.all, .text, .favorites])
            #expect(shelf.compactFilters(limit: 1) == [.favorites])
        }
    }

    @Test func repositoryCardsKeepTheOwnerAndDescriptiveTitles() {
        let item = Entry(kind: .link, text: "https://github.com/hedeqiang/stash/?token=hidden#readme", source: "Browser")
        #expect(item.displayTitle == "hedeqiang/stash")
        #expect(LinkCaption(item: item, metadata: nil).label == "hedeqiang/stash · github.com")
        let title = "GitHub - hedeqiang/stash"
        #expect(LinkCaption(item: item, metadata: LinkMetadata(title: title)).title == "hedeqiang/stash")
        let described = title + ": A clipboard manager for Mac"
        #expect(LinkCaption(item: item, metadata: LinkMetadata(title: described)).title == described)
        var named = item
        named.detail = "My clipboard tool"
        #expect(named.displayTitle == named.detail)
        for address in ["https://name:pass@github.com/owner/stash", "https://example.org/owner/stash",
                        "https://github.com/private%40team/stash", "https://github.com/owner//stash",
                        "https://github.com/owner/stash/raw"] {
            #expect(Entry.repositoryReference(URL(string: address)!) == nil)
        }
    }
}
