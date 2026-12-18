import AppKit
import SwiftUI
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
    #expect(lane.requestedDestination == "Local")
    #expect(lane.text == "local result")
    #expect(saves == ["local result"])
}

@MainActor @Test func menuShortcutsSkipDisabledServicesAndRespectConsent() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let plugin = SyntheticEngine()
    let preferences = configured(plugin, suite: suite)
    let local = SyntheticEngine()
    let workspace = TranslationWorkspace(preferences: preferences, text: "Good morning!", isSelection: true,
                                         local: local, onSave: { _, _ in })
    let menu = EngineMenuState(workspace)
    #expect(menu.rows.prefix(menu.enabledCount).map(\.id) == ["apple", "first", "second"])
    #expect(menu.rows.dropFirst(menu.enabledCount).allSatisfy { !$0.enabled })
    #expect(menu.focus == 1)
    workspace.choose("openai")
    #expect(workspace.provider == "first")
    workspace.compareWith = "second"
    workspace.choose("second")
    #expect(workspace.compareWith == nil)
    #expect(workspace.consent?.id == "second")
    #expect(plugin.requests.isEmpty)
    workspace.choose("apple")
    #expect(workspace.consent == nil)
    for _ in 0..<40 where workspace.result.pending { await Task.yield() }
    #expect(workspace.result.complete)
    #expect(local.requests.count == 1)
    #expect(plugin.requests.isEmpty)
    #expect(workspace.result.requestedDestination == nil)
    workspace.choose("first")
    workspace.allow(try #require(workspace.consent))
    for _ in 0..<40 where workspace.result.pending { await Task.yield() }
    #expect(plugin.requests.count == 1)
    preferences.plugins[0] = TranslationPlugin(id: "first", name: "First", privacyNotice: "Changed", engine: plugin)
    #expect(workspace.result.requestedDestination == "Local")
    workspace.choose("first")
    #expect(workspace.consent?.destination == "Changed")
    #expect(workspace.result.requestedDestination == nil)
}

@Test func serviceGroupingUsesTheActualEndpoint() {
    var service = ModelService.presets[0]
    #expect(!service.isLocal)
    for url in ["http://localhost:11434/v1", "http://127.0.0.1:9000", "http://[::1]/v1"] {
        service.baseURL = url
        #expect(service.isLocal)
    }
    service.baseURL = "https://localhost.example.invalid"
    #expect(!service.isLocal)
}

@MainActor @Test func comparisonExpandsWithoutCoveringTheModeBar() {
    let screen = NSRect(x: -1280, y: -500, width: 1280, height: 700)
    let compact = TranslationController.panelSize(on: screen, comparing: false)
    #expect(compact == NSSize(width: 562, height: 222))
    let expanded = TranslationController.panelSize(on: screen, comparing: true)
    #expect(expanded.height > compact.height)
    let panel = NSRect(origin: screen.origin, size: expanded)
    let size = NSSize(width: 269, height: 48)
    let origin = TranslationController.modeBarOrigin(frame: panel, size: size, on: screen)
    let bar = NSRect(origin: origin, size: size)
    #expect(screen.contains(bar))
    #expect(!panel.intersects(bar))
}

/// Reproducible mock UI for release media. No real service, language pack or user settings.
@MainActor @Test func translationInterfacePreviews() async throws {
    guard let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty else { return }
    _ = NSApplication.shared
    final class PreviewEngine: TranslationEngine {
        let output: String
        init(_ output: String) { self.output = output }
        func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
            receive(output)
        }
    }

    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let sample = PreviewEngine("重新联网后，离线编辑会自动合并。如果两个人修改了同一行，以较新的修改为准，较早的修改会保留在版本历史中。")
    let alternative = PreviewEngine("恢复连接时，系统会自动合并离线编辑。若两人都改动了同一行，最新改动生效，旧版本保留在版本历史中。")
    prefs.plugins = [TranslationPlugin(id: "sample", name: "Demo", privacyNotice: "Local sample", engine: alternative)]
    prefs.options.enabledPlugins = ["sample"]
    let workspace = TranslationWorkspace(preferences: prefs,
        text: "Offline edits now merge automatically when you reconnect. If two people changed the same line, the newer edit wins and the older one is kept in version history.",
        isSelection: true, local: sample, onSave: { _, _ in })
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for comparing in [false, true] {
        workspace.compareWith = comparing ? "sample" : nil
        workspace.request()
        if comparing { workspace.allow(try #require(workspace.consent)) }
        for _ in 0..<40 where workspace.result.pending || workspace.comparison.pending { await Task.yield() }
        try #require(workspace.result.complete)
        if comparing { try #require(workspace.comparison.complete) }
        let card = TranslationCard(workspace: workspace, copy: { _ in }, paste: { _ in }, manage: {}, close: {},
                                   showEngines: {})
        let size = TranslationController.panelSize(on: CGRect(x: 0, y: 0, width: 1440, height: 900), comparing: comparing)
        let host = NSHostingView(rootView: card.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        try #require(!window.isVisible)
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent(comparing ? "TranslationCompare.png" : "Translation.png"), options: .atomic)
    }
}

@MainActor @Test func APIKeyPreviewNeverRevealsShortOrFullSecrets() {
    #expect(ServiceEditor.keyPreview("abc") == "••••••••")
    #expect(ServiceEditor.keyPreview("12345678  ") == "••••••••")
    #expect(ServiceEditor.keyPreview("synthetic-example-4F9x\n") == "•••••••• 4F9x")
}
