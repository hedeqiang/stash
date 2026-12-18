import AppKit
import Testing
@testable import StashTranslation

@MainActor
private final class SyntheticEngine: TranslationEngine {
    var requests: [TranslationRequest] = []
    var responses: [@MainActor (String) -> Void] = []
    var respond = true

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        requests.append(request)
        responses.append(receive)
        guard respond else { receive("partial"); throw TranslationFailure.interrupted }
        receive("早")
        receive("上好。")
    }
}

@MainActor
private func configured(_ engine: SyntheticEngine, suite: String) -> TranslationPreferences {
    let preferences = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    preferences.plugins = [
        TranslationPlugin(id: "first", name: "First", privacyNotice: "Local", engine: engine),
        TranslationPlugin(id: "second", name: "Second", privacyNotice: "Local", engine: engine)
    ]
    preferences.options.enabledPlugins = ["first", "second"]
    preferences.options.provider = "first"
    return preferences
}

@MainActor @Test func optInRequiredForBothComparedServices() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let preferences = configured(engine, suite: suite)
    var saved: [(String, String)] = []
    let workspace = TranslationWorkspace(preferences: preferences, text: "Good morning!", isSelection: true) {
        saved.append(($0, $1))
    }
    workspace.compareWith = "second"
    workspace.source = "en"
    workspace.prompt = .polish
    preferences.options.prompts[Prompt.polish.rawValue] = "Edited in {target}."
    workspace.request()
    #expect(engine.requests.isEmpty)
    let first = try #require(workspace.consent)
    #expect(first.id == "first")
    workspace.allow(first)
    #expect(engine.requests.isEmpty)
    let second = try #require(workspace.consent)
    #expect(second.id == "second")
    workspace.allow(second)
    for _ in 0..<20 where workspace.result.pending || workspace.comparison.pending { await Task.yield() }
    #expect(workspace.result.complete)
    #expect(workspace.comparison.complete)
    #expect(workspace.result.text == "早上好。")
    #expect(saved.count == 2)
    #expect(saved.first?.0 == workspace.sourceText)
    #expect(saved.first?.1 == workspace.result.text)
    #expect(engine.requests.count == 2)
    #expect(engine.requests.first?.instruction.hasPrefix("Edited in Chinese") == true)
    #expect(engine.requests.first?.instruction.contains("Simplified") == true)
    workspace.reset()
    engine.responses.first?("late response")
    #expect(workspace.result.text.isEmpty)
    #expect(workspace.comparison.text.isEmpty)
}

@MainActor @Test func failureAndDisabledServiceNeverPersistResults() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let preferences = configured(engine, suite: suite)
    preferences.options.fallback = false
    preferences.options.ask = false
    engine.respond = false
    let workspace = TranslationWorkspace(preferences: preferences, text: "Hello", isSelection: false) { _,_ in
        Issue.record("Unexpected save")
    }
    workspace.source = "en"
    workspace.request()
    for _ in 0..<20 where workspace.result.pending { await Task.yield() }
    #expect(workspace.result.failure != nil)
    #expect(!workspace.result.complete)
    preferences.disable("first")
    workspace.request()
    #expect(workspace.notice != nil)
    #expect(engine.requests.count == 1)
    #expect(preferences.defaultID == "apple")
}

@MainActor @Test func panelStaysVisibleOnSecondaryDisplay() {
    let display = NSRect(x: -1280, y: -500, width: 1280, height: 700)
    let size = NSSize(width: 620, height: 350)
    for point in [NSPoint(x: -10, y: -490), NSPoint(x: -1275, y: 195)] {
        let origin = TranslationController.origin(pointer: point, size: size, screen: display)
        #expect(display.contains(NSRect(origin: origin, size: size)))
    }
}

@MainActor @Test func cancelledAndReconfiguredRequestsDoNotReachPlugins() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let preferences = configured(engine, suite: suite)
    preferences.options.ask = false
    let workspace = TranslationWorkspace(preferences: preferences, text: "Do not send", isSelection: true) { _, _ in }
    workspace.source = "en"
    workspace.request()
    workspace.reset()
    await Task.yield()
    #expect(engine.requests.isEmpty)

    // An endpoint can change while work is queued on the main actor.
    workspace.request()
    preferences.plugins[0] = TranslationPlugin(id: "first", name: "First", privacyNotice: "New endpoint", engine: engine)
    for _ in 0..<40 where workspace.result.pending { await Task.yield() }
    #expect(engine.requests.isEmpty)
    #expect(!workspace.result.complete)
}

@MainActor @Test func changedPluginDestinationNeedsFreshConsent() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let preferences = configured(engine, suite: suite)
    let workspace = TranslationWorkspace(preferences: preferences, text: "Hello", isSelection: true) { _, _ in }
    workspace.source = "en"
    workspace.request()
    let consent = try #require(workspace.consent)
    workspace.allow(consent)
    for _ in 0..<40 where workspace.result.pending { await Task.yield() }
    preferences.plugins[0] = TranslationPlugin(id: "first", name: "First", privacyNotice: "New endpoint", engine: engine)
    workspace.request()
    #expect(workspace.consent?.destination == "New endpoint")
    workspace.reset()
}

@MainActor @Test func fallbackReplacesPartialOutputAndIgnoresLateChunks() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let provider = SyntheticEngine()
    provider.respond = false
    let preferences = configured(provider, suite: suite)
    preferences.options.ask = false
    preferences.options.fallback = true

    final class FakeLocal: TranslationEngine {
        let provider: SyntheticEngine
        init(_ provider: SyntheticEngine) { self.provider = provider }
        func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
            receive("local")
            provider.responses.first?("stale")
            receive(" result")
        }
    }

    let lane = TranslationResult(local: FakeLocal(provider))
    var saves: [String] = []
    let request = TranslationRequest(text: "source", source: "en", target: "zh-Hans")
    lane.run(request, preferences: preferences, provider: "first") { _, text in saves.append(text) }
    for _ in 0..<40 where lane.pending { await Task.yield() }
    #expect(lane.complete)
    #expect(lane.fallback)
    #expect(lane.text == "local result")
    #expect(saves == ["local result"])
}
