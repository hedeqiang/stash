import Foundation
import Testing
@testable import Stash

@Suite(.serialized)
@MainActor
struct LinkPreviewTests {
    private func link(_ text: String = "https://example.org/release-notes") -> Entry {
        Entry(kind: .link, text: text, source: "Browser")
    }

    @Test func cardAnnouncesQueuePositionAndFavoriteWithoutReadingTheFullURL() {
        var page = link("https://example.org/post?token=sensitive")
        page.favorite = true
        let card = CardDescription(item: page, previews: LinkPreviews(), queueIndex: 1)
        #expect(card.status.contains(L("Queue position 2", "队列第 2 项")))
        #expect(card.status.contains(L("Favorite", "已收藏")))
        #expect(!card.label.contains("sensitive") && !card.status.contains("sensitive"))
    }

    @Test func detailAndQuickLookShareOnlySafeDistinctSummaries() {
        let caption = LinkCaption(item: link(), metadata: nil)
        #expect(caption.summary(from: LinkMetadata(summary: "  Read\nabout the changes  ")) == "Read about the changes")
        for summary in ["", "release notes", "Example.org", "https://example.org/private",
                        "key%3A%2F%2Fsecret", "file?token=abc", "hello@example.org"] {
            #expect(caption.summary(from: LinkMetadata(summary: summary)) == nil)
        }
    }

    @Test func titlesRemainSearchableAcrossRepeatedCopies() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try History(root: root)
        var item = link()
        let first = try store.insert(item)
        #expect(item.displayTitle == "Release Notes")
        item.detail = "发布清单"
        let named = try store.insert(item)
        #expect(named.id == first.id)
        #expect(named.displayTitle == item.detail)
        #expect(try store.list("发布清单").map(\.id) == [first.id])
        let again = try store.insert(link())
        #expect(again.displayTitle == item.detail)
        #expect(again.text == first.text)
    }

    @Test func previewDoesNotDiscloseCredentialsOrQueryStrings() {
        let item = link("https://person:passwd@example.org/release-notes?key=hidden#id")
        #expect(item.previewAddress == "https://example.org/release-notes …")
        #expect(item.displayTitle == "Release Notes")
        #expect(link("https://test%40secret.net/").webURL == nil)
        #expect(link("https://test%3Ftoken%3Dabc.example.net/").webURL == nil)
        #expect(Entry.safeLabel("https://person@example.org/?secret=123") == nil)
        #expect(Entry.safeLabel("Release notes") == "Release notes")
    }

    @Test func numberedRepositoryLinksAreDistinctWithoutRequestingMetadata() {
        let first = link("https://github.com/team-a/notes/issues/42?token=private#anchor")
        let second = link("https://github.com/team-b/notes/issues/42")
        let review = link("https://github.com/team-b/notes/pull/42/")
        #expect(first.displayTitle == "team-a/notes · Issue #42")
        #expect(second.displayTitle == "team-b/notes · Issue #42")
        #expect(review.displayTitle == "team-b/notes · PR #42")
        #expect(link("https://person:pass@github.com/private/notes/issues/42").displayTitle == "42")
        #expect(link("https://github.com/team%40private/notes/issues/42").displayTitle == "42")
        #expect(link("https://example.com/private/notes/issues/42").displayTitle == "42")
        #expect(link("https://github.com/team-a/notes/unlisted/42").displayTitle == "42")
        var named = first
        named.detail = "Keyboard shortcuts"
        #expect(named.displayTitle == named.detail)
        let root = link("https://www.example.org/?secret=123")
        #expect(LinkCaption(item: root, metadata: nil).label == "example.org")
        #expect(LinkCaption(item: first, metadata: LinkMetadata(title: first.text)).label == "team-a/notes · Issue #42 · github.com")
    }

    @Test func previewSearchFollowsTheVisibleCardAndNeverWritesMetadataToHistory() async throws {
        let name = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try History(root: root)
        let item = try store.insert(link("https://example.org/%E5%B0%81%E9%9D%A2"))
        #expect(try store.list("封面").first?.id == item.id)
        var requests = 0
        store.linkPreviews.connect(defaults) { _ in
            requests += 1
            return LinkMetadata(title: "独家访谈", summary: "Typography Guide")
        }
        let shelf = Browser(store), library = Browser(store)
        let description = CardDescription(item: item, previews: store.linkPreviews)
        #expect(description.label == "\(item.kind.title) · 封面 · example.org · Browser")
        library.filter = .links
        library.query = "  tYpography "
        shelf.query = "访谈"
        #expect(requests == 0 && shelf.items.isEmpty && library.items.isEmpty)
        store.linkPreviews.request(item, manual: true)
        #expect(!description.status.isEmpty)
        for _ in 0..<100 where shelf.items.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(description.label == "\(item.kind.title) · 独家访谈 · example.org · Browser")
        #expect(description.status.isEmpty)
        #expect(shelf.selected?.text == item.text)
        #expect(library.items.map(\.id) == [item.id])
        #expect(try store.list("访谈").isEmpty)
        #expect(try store.item(item.id)?.detail == item.detail)
        let other = try store.insert(Entry(kind: .text, text: "独家访谈", source: "Notes"))
        shelf.reload()
        #expect(shelf.items.map(\.id) == [other.id, item.id])
        #expect(try store.list("访谈", limit: 1, previewMatches: [item.id]).first?.id == other.id)
        shelf.filter = .text
        #expect(shelf.items.map(\.id) == [other.id])
        store.linkPreviews.clear()
        #expect(description.label == "\(item.kind.title) · 封面 · example.org · Browser")
        #expect(library.items.isEmpty && library.selection == nil)
        #expect(requests == 1)
    }

    @Test func networkOffByDefaultAndOnlyVisibleEligibleLinksLoadOnce() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let pages = LinkPreviews()
        var requests = [URL]()
        let item = link()
        #expect(!pages.canRequest(item))
        pages.connect(defaults) { url in
            requests.append(url)
            return LinkMetadata(title: "Release notes")
        }
        pages.request(item)
        #expect(pages.state(for: item) == nil)
        pages.setAutomatic(true)
        let signed = link("https://example.org/release?invite=private")
        let fragment = link("https://example.org/release#token")
        for candidate in [signed, fragment, link("https://localhost/admin"), link("http://example.org/")] {
            pages.request(candidate)
            #expect(pages.state(for: candidate) == nil)
        }
        pages.request(item)
        pages.request(item)
        for _ in 0..<100 where pages.metadata(for: item) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pages.metadata(for: item)?.title == "Release notes")
        pages.request(item)
        #expect(requests == [item.webURL])
        pages.request(signed, manual: true)
        for _ in 0..<100 where pages.metadata(for: signed) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(requests.count == 2)
        pages.discard([signed.id])
        #expect(pages.state(for: signed) == nil)
        #expect(pages.metadata(for: item)?.title == "Release notes")
        pages.setAutomatic(false)
        #expect(pages.state(for: item) == nil)
    }

    @Test func missingMetadataRequiresExplicitRetryAndNeverReplacesTheLink() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let item = link()
        let pages = LinkPreviews()
        var count = 0
        pages.connect(defaults) { _ in
            count += 1
            return count == 1 ? LinkMetadata() : LinkMetadata(title: "Website title")
        }
        pages.setAutomatic(true)
        pages.request(item)
        for _ in 0..<100 {
            if case .failed = pages.state(for: item) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .failed = pages.state(for: item) else { Issue.record("Expected retry state"); return }
        pages.request(item)
        if case .loading = pages.state(for: item) { Issue.record("Retried automatically") }
        pages.request(item, manual: true)
        for _ in 0..<100 where pages.metadata(for: item) == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(pages.metadata(for: item)?.title == "Website title")
        #expect(item.text == "https://example.org/release-notes")
        #expect(item.detail.isEmpty)
        #expect(count == 2)
    }

    @Test func automaticPreviewsWaitingForASlotFollowTheirVisibleCards() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let pages = LinkPreviews()
        var visits = [String]()
        pages.connect(defaults) { url in
            visits.append(url.lastPathComponent)
            return LinkMetadata(title: "Title")
        }
        pages.setAutomatic(true)
        // Fill the three slots without yielding the main actor to the loader.
        for i in 0..<3 { pages.request(link("https://example.org/active-\(i)")) }
        let shared = link("https://example.org/shared")
        let hidden = link("https://example.org/hidden")
        let manual = link("https://example.org/manual")
        let deleted = link("https://example.org/deleted")
        let shelf = UUID(), library = UUID()
        for item in [shared, hidden, manual, deleted] {
            pages.request(item, viewer: shelf)
            pages.request(item, viewer: library)
        }
        pages.request(manual, manual: true)
        for item in [shared, hidden, manual, deleted] { pages.hide(item.id, viewer: shelf) }
        pages.hide(hidden.id, viewer: library)
        pages.hide(manual.id, viewer: library)
        pages.discard([deleted.id])
        for _ in 0..<100 where pages.metadata(for: shared) == nil || pages.metadata(for: manual) == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(visits.sorted() == ["active-0", "active-1", "active-2", "manual", "shared"])
        #expect(pages.state(for: hidden) == nil && pages.state(for: deleted) == nil)
    }

    @Test func pendingAndRunningLoadsStopWhenDisabled() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var started = 0
        var cancelled = 0
        let pages = LinkPreviews()
        pages.connect(defaults) { _ in
            started += 1
            do { try await Task.sleep(for: .seconds(10)) } catch { cancelled += 1 }
            return LinkMetadata(title: "Late completion")
        }
        pages.setAutomatic(true)
        let links = (0..<8).map { link("https://example.org/\($0)") }
        for item in links { pages.request(item) }
        for _ in 0..<100 where started < 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(started == 3)
        pages.setAutomatic(false)
        for _ in 0..<100 where cancelled != 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(cancelled == 3)
        #expect(started == 3)
        #expect(links.allSatisfy { pages.state(for: $0) == nil })
    }

    @Test func refreshingKeepsTheSelectedSearchResultUntilFreshDataArrives() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try History(root: root)
        let item = try store.insert(link())
        let browser = Browser(store)
        let pages = store.linkPreviews
        let original = LinkMetadata(title: "旅行清单", summary: "Northern lights", image: Data([0x01]))
        var count = 0
        pages.connect(defaults) { _ in
            count += 1
            switch count {
            case 1: return original
            case 2: throw URLError(.timedOut)
            case 3: return LinkMetadata()
            case 4: return LinkMetadata(title: "Arctic itinerary")
            default: return LinkMetadata(image: Data([0x02]))
            }
        }
        func waitForRequest() async throws {
            for _ in 0..<100 {
                if case .loading = pages.state(for: item) {
                    try await Task.sleep(for: .milliseconds(5))
                } else { return }
            }
            Issue.record("Preview request failed to finish")
        }
        pages.request(item, manual: true)
        try await waitForRequest()
        browser.query = "旅行"
        #expect(browser.selection == item.id)
        for _ in 0..<2 {
            pages.request(item, manual: true)
            pages.request(item, manual: true)
            #expect(pages.metadata(for: item) == original && browser.selection == item.id)
            try await waitForRequest()
            guard case .failed = pages.state(for: item) else { Issue.record("Missing retry action"); return }
            let description = CardDescription(item: item, previews: pages)
            #expect(description.label.contains("旅行清单 · example.org"))
            #expect(description.status == L("Refresh failed. Showing the previous preview.", "刷新失败，保留上次预览。"))
            #expect(pages.matches("northern") == [item.id] && browser.selection == item.id)
            #expect(pages.metadata(for: item) == original)
        }
        #expect(count == 3)
        pages.request(item, manual: true)
        try await waitForRequest()
        #expect(browser.items.isEmpty && pages.matches("northern").isEmpty)
        browser.query = "arctic"
        #expect(browser.selection == item.id)
        pages.request(item, manual: true)
        try await waitForRequest()
        #expect(browser.selection == nil && pages.matches("arctic").isEmpty)
        #expect(pages.metadata(for: item)?.image == Data([0x02]))
        #expect(try store.item(item.id)?.text == item.text)
    }

    @Test func refreshingDoesNotBypassTheCacheBudgetOrRecoverClearedContent() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let pages = LinkPreviews()
        let first = link("https://example.org/one")
        let second = link("https://example.org/two")
        var visits = 0
        pages.connect(defaults) { url in
            visits += 1
            if visits == 2 {
                try? await Task.sleep(for: .seconds(5))
                return LinkMetadata(title: "Should not return")
            }
            return LinkMetadata(title: url.lastPathComponent, image: Data(count: 7 * 1024 * 1024))
        }
        pages.request(first, manual: true)
        for _ in 0..<100 where pages.metadata(for: first) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pages.metadata(for: first)?.title == "one")
        pages.request(first, manual: true)
        for _ in 0..<100 where visits < 2 { try await Task.sleep(for: .milliseconds(5)) }
        pages.request(second, manual: true)
        for _ in 0..<100 where pages.metadata(for: second) == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(pages.metadata(for: second)?.title == "two")
        #expect(pages.metadata(for: first) == nil && pages.matches("one").isEmpty)
        pages.clear()
        await Task.yield()
        #expect(pages.metadata(for: first) == nil && pages.matches("two").isEmpty)
    }
}
