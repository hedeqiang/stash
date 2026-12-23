import Foundation
import SwiftUI
import Testing
@testable import StashTranslation

@MainActor
private final class ScriptedEngine: TranslationEngine {
    var requests: [TranslationRequest] = []
    var fails = false
    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        requests.append(request)
        if fails { throw TranslationFailure.http(500) }
        receive("译文 \(requests.count)")
    }
}

@MainActor
private func preferences(_ engine: ScriptedEngine, suite: String) -> TranslationPreferences {
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    prefs.plugins = [
        TranslationPlugin(id: "first", name: "First", privacyNotice: "Local", engine: engine),
        TranslationPlugin(id: "second", name: "Second", privacyNotice: "Local", engine: engine)
    ]
    prefs.options.enabledPlugins = ["first", "second"]
    prefs.options.provider = "first"
    prefs.options.ask = false
    return prefs
}

@MainActor private func settle(_ workspace: TranslationWorkspace) async {
    for _ in 0..<80 where workspace.pending { await Task.yield() }
}

@MainActor @Test func appleStandsInOnlyForTheDefaultServiceInThePrimaryLane() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let remote = ScriptedEngine()
    remote.fails = true
    let prefs = preferences(remote, suite: suite)
    prefs.options.fallback = true
    let local = ScriptedEngine()
    let workspace = TranslationWorkspace(preferences: prefs, text: "Hello", isSelection: true, local: local) { _, _ in }
    workspace.source = "en"
    workspace.compareWith = "second"
    workspace.request()
    await settle(workspace)
    #expect(workspace.result.fallback)
    #expect(workspace.result.fallbackReason == TranslationFailure.http(500).localizedDescription)
    #expect(workspace.result.complete)
    #expect(!workspace.comparison.fallback)
    #expect(workspace.comparison.failure != nil)
    #expect(local.requests.count == 1)
    let status = try #require(workspace.fallbackStatus(workspace.result, provider: "first"))
    #expect(workspace.footerStatus == status)
    #expect(status.hasPrefix("First failed: ") || status.hasPrefix("First 失败："))
    #expect(status.contains("Translated on this Mac instead") || status.contains("已改用本机翻译"))

    // A service chosen for this window only is not the default. Show its error.
    workspace.compareWith = nil
    workspace.choose("second")
    await settle(workspace)
    #expect(!workspace.result.fallback)
    #expect(workspace.result.failure == TranslationFailure.http(500).localizedDescription)
    #expect(local.requests.count == 1)
}

@Test func languagesCompareByLanguageAndScript() {
    #expect(TranslationRequest.sameLanguage("en", "en-US"))
    #expect(TranslationRequest.sameLanguage("zh", "zh-Hans"))
    #expect(!TranslationRequest.sameLanguage("zh-Hans", "zh-Hant"))
    #expect(!TranslationRequest.sameLanguage("en", "fr"))
}

@MainActor @Test func textAlreadyInTheTargetLanguageIsShownAsIs() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let local = ScriptedEngine()
    let workspace = TranslationWorkspace(preferences: prefs, text: "Good morning", isSelection: true, local: local) { _, _ in
        Issue.record("Nothing was translated, so nothing is saved")
    }
    workspace.source = "en"
    workspace.target = "en-GB"
    workspace.request()
    await settle(workspace)
    #expect(local.requests.isEmpty)
    #expect(workspace.result.complete)
    #expect(workspace.result.failure == nil)
    #expect(workspace.result.text == "Good morning")
    #expect(workspace.result.alreadyIn == TranslationPreferences.name("en-GB"))
}

@MainActor @Test func typedTextStaysEditableAndReturnTranslatesARevision() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = ScriptedEngine()
    let prefs = preferences(engine, suite: suite)
    let workspace = TranslationWorkspace(preferences: prefs, text: "", isSelection: false) { _, _ in }
    #expect(workspace.isInput)
    var pasted = [String]()
    workspace.sourceText = "Hello"
    workspace.submit { pasted.append($0) }
    await settle(workspace)
    #expect(workspace.result.complete && !workspace.editing)
    workspace.sourceText = "Hello again"
    #expect(workspace.editing)
    workspace.submit { pasted.append($0) }
    await settle(workspace)
    #expect(pasted.isEmpty)
    #expect(engine.requests.map(\.text) == ["Hello", "Hello again"])
    workspace.submit { pasted.append($0) }
    #expect(pasted == ["译文 2"])

    let capture = TranslationWorkspace(preferences: prefs, text: "Recognized", isSelection: false) { _, _ in }
    capture.isScreenshot = true
    #expect(!capture.isInput)
    capture.request()
    await settle(capture)
    capture.sourceText = "Changed"
    #expect(!capture.editing)
}

@MainActor @Test func clearingInputRetiresBothTranslationsAndDisablesDelivery() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = ScriptedEngine()
    let prefs = preferences(engine, suite: suite)
    prefs.options.save = false
    let workspace = TranslationWorkspace(preferences: prefs, text: "Hello", isSelection: false) { _, _ in
        Issue.record("A stale translation was saved")
    }
    workspace.compareWith = "second"
    workspace.request()
    await settle(workspace)
    #expect(workspace.result.complete && workspace.comparison.complete)
    workspace.sourceText = ""
    #expect(workspace.editing && !workspace.hasDraft)
    #expect(!workspace.result.complete && workspace.result.text.isEmpty)
    #expect(!workspace.comparison.complete && workspace.comparison.text.isEmpty)
    workspace.save(workspace.result)
    workspace.submit { _ in Issue.record("Delivered with empty input") }
    workspace.sourceText = "  "
    workspace.submit { _ in Issue.record("Delivered with blank input") }
    #expect(engine.requests.count == 2)
}

@MainActor @Test func savingIsAStateThatAutomaticSavesAlreadySatisfy() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = ScriptedEngine()
    let prefs = preferences(engine, suite: suite)
    var saves = 0
    prefs.options.save = true
    let automatic = TranslationWorkspace(preferences: prefs, text: "One", isSelection: true) { _, _ in saves += 1 }
    automatic.request()
    await settle(automatic)
    #expect(automatic.result.saved && saves == 1)
    automatic.save(automatic.result)
    #expect(saves == 1)

    prefs.options.save = false
    let manual = TranslationWorkspace(preferences: prefs, text: "Two", isSelection: true) { _, _ in saves += 1 }
    manual.request()
    await settle(manual)
    #expect(!manual.result.saved)
    manual.save(manual.result)
    manual.save(manual.result)
    #expect(manual.result.saved && saves == 2)
    manual.request()
    #expect(!manual.result.saved)
}

@MainActor @Test func serviceTooltipSaysWhereTextGoes() throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!,
                                       keys: ServiceKeys(read: { _ in "" }, write: { _, _ in }))
    let remote = ModelService(name: "Example", format: .openAI, baseURL: "https://api.example.invalid/v1",
                              model: "small", enabled: true)
    var ollama = try #require(ModelService.presets.first { $0.id == "ollama" })
    ollama.model = "llama"
    ollama.enabled = true
    try prefs.update(remote, key: nil)
    try prefs.update(ollama, key: nil)
    let workspace = TranslationWorkspace(preferences: prefs, text: "Hi", isSelection: true, local: ScriptedEngine()) { _, _ in }
    #expect(workspace.serviceDetail(remote.id) == "api.example.invalid · small")
    #expect(workspace.serviceDetail("ollama")?.hasSuffix("llama") == true)
    #expect(workspace.footerStatus == nil)
    #expect(workspace.isLocal("ollama") && workspace.isLocal("apple") && !workspace.isLocal(remote.id))
    workspace.provider = "ollama"
    #expect(workspace.staysLocal)
    workspace.compareWith = remote.id
    #expect(!workspace.staysLocal)
}

@MainActor @Test func serviceListNamesWhatEachServiceNeeds() throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!,
                                       keys: ServiceKeys(read: { _ in "" }, write: { _, _ in }))
    var openAI = try #require(prefs.options.services.first { $0.id == "openai" })
    #expect(prefs.status(of: openAI).warning)
    openAI.model = "small"
    try prefs.update(openAI, key: "synthetic-key-1234")
    #expect(!prefs.status(of: openAI).warning)
    #expect(["Hidden", "已隐藏"].contains(prefs.status(of: openAI).text))
    openAI.enabled = true
    try prefs.update(openAI, key: nil)
    #expect(prefs.status(of: openAI).text.hasSuffix("small"))
    let ollama = try #require(prefs.options.services.first { $0.id == "ollama" })
    #expect(!prefs.status(of: ollama).warning)
}

@Test func captureLinesPairOnlyWhenCountsAgree() {
    let pairs = TranslationCard.linePairs(source: "One\n\nTwo\n", result: "一\n二")
    #expect(pairs?.map(\.0) == ["One", "Two"])
    #expect(pairs?.map(\.1) == ["一", "二"])
    #expect(TranslationCard.linePairs(source: "One\nTwo", result: "一二") == nil)
    #expect(TranslationCard.linePairs(source: "One", result: "一") == nil)
}

@MainActor @Test func anUntouchedNewServiceHasNoEditsToLose() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!,
                                       keys: ServiceKeys(read: { _ in "" }, write: { _, _ in }))
    let draft = ModelService(name: "Custom service", format: .openAI, baseURL: "", enabled: true)
    var changes = [Bool]()
    for pristine in [draft, nil] {
        let view = ServiceEditor(preferences: prefs, draft: draft, editsChanged: { changes.append($0) },
                                 pristine: pristine, didFinish: { _ in })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(30))
        window.contentView = nil
        window.close()
        #expect(changes.last == (pristine == nil))
    }
}

@Test func connectionTestReportsTimeAndOutput() {
    let status = ServiceEditor.connectedStatus(milliseconds: 340, output: "你好\n")
    #expect(status == "Connected · 340 ms · “Hello” → “你好”" || status == "连接成功 · 340 毫秒 · “Hello” → “你好”")
    #expect(ServiceEditor.connectedStatus(milliseconds: 1, output: String(repeating: "a", count: 90)).contains("…"))
}

@Test func applePackListStartsWithTheConfiguredLanguages() {
    #expect(TranslationSettings.packLanguages(preferred: "zh-Hans", reverse: "en") == ["zh-Hans", "en", "ja", "ko"])
    #expect(TranslationSettings.packLanguages(preferred: "fr", reverse: "de").prefix(2) == ["fr", "de"])
}

/// A translation that worked leaves the footer empty, with or without a comparison.
@MainActor @Test func successfulTranslationsKeepTheFooterQuiet() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let remote = ScriptedEngine()
    let prefs = preferences(remote, suite: suite)
    prefs.options.provider = "apple"
    let workspace = TranslationWorkspace(preferences: prefs, text: "Hello", isSelection: true,
                                         local: ScriptedEngine()) { _, _ in }
    workspace.source = "en"
    workspace.target = "zh-Hans"
    workspace.request()
    await settle(workspace)
    try #require(workspace.result.complete)
    #expect(workspace.footerStatus == nil)
    workspace.compareWith = "second"
    workspace.refreshTranslation()
    await settle(workspace)
    try #require(workspace.comparison.complete)
    #expect(workspace.footerStatus == nil)
    workspace.flash("Copied the translation")
    #expect(workspace.footerStatus == "Copied the translation")
    for _ in 0..<60 where workspace.footerStatus != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(workspace.footerStatus == nil)
}
