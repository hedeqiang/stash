import SwiftUI
import Testing
@testable import StashTranslation

@MainActor
struct ModelPickerTests {
    @Test func pastingImmediatelyAfterFocusAndPressingReturnStartsOneRequest() async throws {
        _ = NSApplication.shared
        let suite = "Stash.KeyPaste." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = TranslationPreferences(defaults: defaults, keys: .init(
            read: { _ in Issue.record("Unexpected key read"); return "" },
            write: { _, _ in Issue.record("Unexpected key save") }
        ))
        var attempts = 0
        var pending: CheckedContinuation<Void, Never>?
        let view = ServiceEditor(preferences: preferences, draft: ModelService.presets[0], editsChanged: { _ in },
                                 modelLoader: { _, _ in
            attempts += 1
            if attempts == 1 { await withCheckedContinuation { pending = $0 } }
            throw TranslationFailure.http(401)
        }, didFinish: { _ in Issue.record("Unexpected save") })
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { pending?.resume(); window.close() }
        host.layoutSubtreeIfNeeded()
        func keyField(_ view: NSView) -> NSSecureTextField? {
            if let field = view as? NSSecureTextField { return field }
            for child in view.subviews { if let field = keyField(child) { return field } }
            return nil
        }
        let field = try #require(keyField(host))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("synthetic-pasted-key", forType: .string)
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        try #require(editor.readSelection(from: board))
        for _ in 0..<150 where pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(attempts == 1)
        editor.insertNewline(nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(attempts == 1)
        #expect(!window.isVisible)
    }

    private func ready(_ catalog: ModelCatalog) async throws {
        for _ in 0..<250 where catalog.loading { try await Task.sleep(for: .milliseconds(4)) }
        try #require(!catalog.loading)
    }

    @Test func discoveryDoesNotStartWithPartialCredentialsOrAnInvalidEndpoint() async throws {
        let catalog = ModelCatalog()
        var visited: [String] = []
        let loader: ModelCatalog.Loader = { service, _ in visited.append(service.id); return ["local-sample"] }
        for service in ModelService.presets where service.id != "ollama" {
            #expect(ModelCatalog.requiresKey(service))
            catalog.load(service, key: "", loader: loader)
            #expect(catalog.problem == .key)
        }
        var proxy = ModelService.presets[0]
        proxy.baseURL = "http://untrusted.example"
        #expect(!ModelCatalog.requiresKey(proxy))
        catalog.load(proxy, key: "example", loader: loader)
        #expect(catalog.problem == .invalidAddress)
        #expect(visited.isEmpty)
        let local = try #require(ModelService.presets.first { $0.id == "ollama" })
        catalog.load(local, key: "", loader: loader)
        try await ready(catalog)
        #expect(visited == ["ollama"])
        #expect(catalog.names == ["local-sample"])
        proxy.baseURL = "https://proxy.invalid/v1"
        #expect(!ModelCatalog.requiresKey(proxy))
    }

    @Test func resettingOrChangingCredentialsNeverPublishesAnEarlierResult() async throws {
        let catalog = ModelCatalog()
        let service = ModelService.presets[0]
        var continuation: CheckedContinuation<[String], Never>?
        var opened = [String]()
        catalog.load(service, key: "before", loader: { _, _ in
            await withCheckedContinuation { continuation = $0 }
        }, completed: { opened.append("before") })
        for _ in 0..<100 where continuation == nil { await Task.yield() }
        let pending = try #require(continuation)
        catalog.load(service, key: "after", loader: { _, key in [key + "-model"] },
                     completed: { opened.append("after") })
        try await ready(catalog)
        pending.resume(returning: ["stale"])
        for _ in 0..<10 { await Task.yield() }
        #expect(opened == ["after"])
        #expect(catalog.names == ["after-model"])
        #expect(catalog.problem == nil)
        catalog.load(service, key: "replaced", loader: { _, _ in throw TranslationFailure.http(401) })
        #expect(catalog.names.isEmpty)
        try await ready(catalog)
        #expect(catalog.problem == .key)
        catalog.reset()
        #expect(catalog.names.isEmpty)
        #expect(catalog.problem == nil)
    }

    @Test func suggestionsAreSearchableAndNeverOverwriteTheStoredChoice() async throws {
        let catalog = ModelCatalog()
        var service = ModelService.presets[0]
        service.model = "retained-alias"
        let list = ["team/A-lite", "family/B:7b", "team/C-pro"]
        catalog.load(service, key: "sample", loader: { _, _ in list })
        try await ready(catalog)
        #expect(catalog.names == list)
        #expect(service.model == "retained-alias")
        #expect(ModelChoices.matches(list, query: " TEAM/ ") == ["team/A-lite", "team/C-pro"])
        #expect(ModelChoices.matches(list, query: ":7B") == ["family/B:7b"])
        #expect(ModelChoices.matches(list, query: "other").isEmpty)
        #expect(ModelChoices.matches(list, query: " ") == list)
        catalog.load(service, key: "sample", loader: { _, _ in [] })
        try await ready(catalog)
        #expect(catalog.names.isEmpty)
        #expect(catalog.problem == .empty)
        #expect(ModelCatalog.Problem(TranslationFailure.http(404)) == .unavailable)
        #expect(ModelCatalog.Problem(TranslationFailure.http(403)) == .access)
        #expect(ModelCatalog.Problem(URLError(.notConnectedToInternet)) == .offline)
    }

    @Test func aCancelledPasteDoesNotSendARequest() async throws {
        let service = ModelService.presets[0]
        let catalog = ModelCatalog()
        var sent = false
        catalog.load(service, key: "example", afterPaste: true, loader: { _, _ in sent = true; return ["sample"] })
        catalog.reset()
        try await Task.sleep(for: .milliseconds(480))
        #expect(!sent)
        #expect(catalog.names.isEmpty && !catalog.loading)
    }

    @Test func refreshingRetainsChoicesOnlyForTheSameAccountAndKey() async throws {
        let catalog = ModelCatalog()
        var service = ModelService.presets[0]
        let success: ModelCatalog.Loader = { _, _ in ["alpha", "beta"] }
        let limited: ModelCatalog.Loader = { _, _ in throw TranslationFailure.http(429) }
        catalog.load(service, key: "one", loader: success)
        try await ready(catalog)
        catalog.load(service, key: "one", loader: limited)
        #expect(catalog.names == ["alpha", "beta"])
        catalog.cancel()
        #expect(!catalog.loading && catalog.names == ["alpha", "beta"])
        catalog.load(service, key: "one", loader: limited)
        try await ready(catalog)
        #expect(catalog.problem == .rateLimit)
        #expect(catalog.names == ["alpha", "beta"])
        catalog.load(service, key: "two", loader: success)
        #expect(catalog.names.isEmpty)
        try await ready(catalog)
        service.baseURL = "https://proxy.invalid/v1"
        catalog.load(service, key: "two", loader: success)
        #expect(catalog.names.isEmpty)
        try await ready(catalog)
        service.format = .anthropic
        catalog.load(service, key: "two", loader: limited)
        try await ready(catalog)
        #expect(catalog.names.isEmpty)
    }

    @Test func savingAReplacementKeyRequiresAChosenModelAndNoAuthenticationFailure() async throws {
        let catalog = ModelCatalog()
        var service = ModelService.presets[0]
        #expect(!catalog.canSave(service, newKey: "replacement"))
        service.model = "alpha"
        catalog.load(service, key: "replacement", loader: { _, _ in ["alpha"] })
        #expect(!catalog.canSave(service, newKey: "replacement"))
        try await ready(catalog)
        #expect(catalog.canSave(service, newKey: "replacement"))
        for status in [401, 403] {
            catalog.load(service, key: "replacement", loader: { _, _ in throw TranslationFailure.http(status) })
            try await ready(catalog)
            #expect(catalog.names.isEmpty)
            #expect(!catalog.canSave(service, newKey: "replacement"))
            #expect(catalog.canSave(service, newKey: ""))
        }
        let list: ModelCatalog.Loader = { _, _ in ["alpha"] }
        catalog.load(service, key: "replacement", loader: list)
        catalog.cancel()
        #expect(!catalog.canSave(service, newKey: "replacement"))
        #expect(catalog.problem == .access)
        catalog.recordTest(error: TranslationFailure.http(401))
        catalog.load(service, key: "replacement", loader: list)
        try await ready(catalog)
        #expect(catalog.names == ["alpha"])
        #expect(!catalog.canSave(service, newKey: "replacement"))
        catalog.recordTest(error: URLError(.timedOut))
        #expect(!catalog.canSave(service, newKey: "replacement"))
        catalog.recordTest(error: nil)
        #expect(catalog.canSave(service, newKey: "replacement"))
        catalog.recordTest(error: TranslationFailure.http(403))
        catalog.load(service, key: "other", loader: list)
        try await ready(catalog)
        #expect(catalog.canSave(service, newKey: "other"))
    }
}
