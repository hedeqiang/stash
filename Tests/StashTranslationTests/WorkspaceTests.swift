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
    let workspace = TranslationWorkspace(preferences: preferences, text: "Hello", isSelection: false,
                                         local: SyntheticEngine()) { _,_ in
        Issue.record("Unexpected save")
    }
    workspace.source = "en"
    workspace.request()
    for _ in 0..<20 where workspace.result.pending { await Task.yield() }
    #expect(workspace.result.failure != nil)
    #expect(!workspace.result.complete)
    preferences.disable("first")
    #expect(workspace.notice != nil)
    #expect(workspace.provider == "apple")
    #expect(!workspace.result.pending)
    #expect(engine.requests.count == 1)
    #expect(preferences.defaultID == "apple")
}

@MainActor @Test func serviceRevocationSurvivesReopeningWithoutSavingOtherEdits() throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let defaults = try #require(UserDefaults(suiteName: suite))
    let prefs = TranslationPreferences(defaults: defaults)
    let saved = ModelService(name: "Example", format: .openAI, baseURL: "https://example.invalid/v1",
                             model: "original", enabled: true)
    try prefs.update(saved, key: nil)
    prefs.options.provider = saved.id
    let choice = try #require(prefs.choices.first { $0.id == saved.id })
    prefs.approve(choice)
    let workspace = TranslationWorkspace(preferences: prefs, text: "sample", isSelection: true,
                                         local: SyntheticEngine(), onSave: { _, _ in Issue.record("Unexpected save") })
    var draft = saved
    draft.model = "unsaved"
    draft.baseURL = "unfinished"
    prefs.disable(draft.id)
    #expect(workspace.provider == "apple")
    #expect(!workspace.result.pending)
    #expect(!prefs.choices.contains(choice))
    prefs.approve(choice) // A stale prompt cannot restore permission.
    let reopened = TranslationPreferences(defaults: defaults)
    #expect(reopened.options.provider == "apple")
    #expect(reopened.options.approvedDestinations?[saved.id] == nil)
    let service = try #require(reopened.options.services.first { $0.id == saved.id })
    #expect(!service.enabled)
    #expect(service.model == saved.model)
    #expect(service.baseURL == saved.baseURL)
    try reopened.update(saved, key: nil)
    #expect(reopened.needsConsent(choice))
}

@MainActor @Test func disablingCancelsAnActiveRequestAndRejectsLateResults() async throws {
    final class WaitingEngine: TranslationEngine {
        var cancelled = false
        func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
            receive("early")
            while !Task.isCancelled { await Task.yield() }
            cancelled = true
            receive("late")
        }
    }
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let plugin = WaitingEngine()
    prefs.plugins = [TranslationPlugin(id: "sample", name: "Example", privacyNotice: "Local", engine: plugin)]
    prefs.options.enabledPlugins = ["sample"]
    let workspace = TranslationWorkspace(preferences: prefs, text: "sample", isSelection: true,
                                         local: SyntheticEngine(), onSave: { _, _ in })
    defer { workspace.reset() }
    workspace.compareWith = "sample"
    workspace.request()
    let consent = try #require(workspace.consent)
    workspace.allow(consent)
    for _ in 0..<60 where workspace.comparison.text.isEmpty { await Task.yield() }
    try #require(workspace.comparison.text == "early")
    prefs.disable("sample")
    for _ in 0..<60 where !plugin.cancelled { await Task.yield() }
    #expect(plugin.cancelled)
    #expect(workspace.compareWith == nil)
    #expect(workspace.comparison.text.isEmpty)
    #expect(!workspace.comparison.complete)
    prefs.options.enabledPlugins = ["sample"]
    workspace.allow(consent)
    #expect(prefs.needsConsent(consent))
}

@Test func switchingServicesProtectsPendingEdits() {
    var selection = ServiceSelection()
    #expect(selection.current.id == ServiceSelection.overview.id)
    selection.select(.init(id: "openai"))
    selection.hasEdits = true
    selection.select(.init(id: "openai"))
    #expect(selection.pending == nil)
    selection.select(.init(id: "apple"))
    #expect(selection.current.id == "openai")
    #expect(selection.pending?.id == "apple")
    selection.pending = nil // Keep editing
    selection.select(ServiceSelection.overview)
    #expect(selection.pending?.id == ServiceSelection.overview.id)
    #expect(selection.current.id == "openai")
    selection.pending = nil
    #expect(selection.hasEdits)
    let custom = ModelService(name: "Draft", format: .openAI, baseURL: "")
    selection.select(.init(id: custom.id, draft: custom))
    #expect(selection.current.id == "openai")
    #expect(selection.pending?.draft == custom)
    if let destination = selection.pending { selection.finish(destination) }
    #expect(selection.current.draft == custom)
    #expect(!selection.hasEdits)
    selection.finish(.init(id: custom.id)) // Explicit save
    selection.select(.init(id: "anthropic"))
    #expect(selection.current.id == "anthropic")
    #expect(selection.pending == nil)
}

@MainActor @Test func onlyAnExplicitAccessibilityActionLeavesTheSelectionEditor() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let preferences = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let engine = SyntheticEngine()
    let input = TranslationWorkspace(preferences: preferences, text: "", isSelection: false,
                                     local: engine, onSave: { _, _ in })
    var events = [String]()
    let card = TranslationCard(workspace: input, copy: { _ in }, paste: { _ in }, manage: nil,
                               close: { events.append("close"); input.reset() })
    let request = { events.append("request") }
    input.selectionFailed(SelectionFailure.inaccessible, requestAccess: nil)
    #expect(input.requestAccessibility == nil)
    for failure in [SelectionFailure.ignored, .protected, .unavailable] {
        input.selectionFailed(SelectionFailure.inaccessible, requestAccess: request)
        input.selectionFailed(failure, requestAccess: request)
        #expect(input.requestAccessibility == nil)
        card.requestSelectionAccess()
    }
    input.selectionFailed(SelectionFailure.inaccessible, requestAccess: request)
    #expect(input.notice == SelectionFailure.inaccessible.localizedDescription)
    #expect(input.requestAccessibility != nil)
    input.submit { _ in Issue.record("Submitting an empty draft pasted text") }
    #expect(events.isEmpty)
    card.requestSelectionAccess()
    #expect(events == ["close", "request"])

    input.selectionFailed(SelectionFailure.inaccessible, requestAccess: request)
    input.sourceText = "Good morning"
    #expect(input.notice == nil)
    #expect(input.requestAccessibility == nil)
    card.requestSelectionAccess()
    #expect(events == ["close", "request"])
    #expect(engine.requests.isEmpty)
    input.submit { _ in Issue.record("Editing did not require a separate paste action") }
    for _ in 0..<40 where input.pending { await Task.yield() }
    #expect(engine.requests.map(\.text) == ["Good morning"])
    #expect(input.result.complete)
}

@MainActor @Test func changingOptionsDoesNotSubmitAnUnfinishedDraft() async {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let preferences = configured(engine, suite: suite)
    preferences.options.ask = false
    let workspace = TranslationWorkspace(preferences: preferences, text: "", isSelection: false) { _, _ in }
    workspace.sourceText = "Draft"
    workspace.choose("second")
    workspace.target = "fr"
    workspace.refreshTranslation()
    await Task.yield()
    #expect(workspace.editing)
    #expect(engine.requests.isEmpty)
    workspace.request()
    for _ in 0..<40 where workspace.result.pending { await Task.yield() }
    #expect(engine.requests.count == 1)
    #expect(engine.requests.first?.target == "fr")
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

@MainActor @Test func comparisonExpandsTheCard() {
    let screen = NSRect(x: -1280, y: -500, width: 1280, height: 700)
    let compact = TranslationController.panelSize(on: screen, comparing: false)
    #expect(compact == NSSize(width: 562, height: 222))
    let expanded = TranslationController.panelSize(on: screen, comparing: true)
    #expect(expanded.height > compact.height)
}

@MainActor @Test func longTranslationsKeepTheEdgeNearestTheSelectionOnScreen() {
    let screen = NSRect(x: -1280, y: -500, width: 1280, height: 700)
    let size = TranslationController.panelSize(on: screen, comparing: false)
    for upwards in [false, true] {
        let pointer = NSPoint(x: screen.midX, y: upwards ? screen.minY + 70 : screen.maxY - 70)
        let start = NSRect(origin: TranslationController.origin(pointer: pointer, size: size, screen: screen),
                           size: size)
        let long = TranslationController.resizedFrame(start, on: screen, upwards: upwards,
                                                      comparing: false, idealHeight: 12_000)
        #expect(long.width == start.width)
        #expect(long.height > start.height)
        #expect(long.height < screen.height * 0.8)
        #expect(screen.contains(long))
        #expect(upwards ? long.minY == start.minY : long.maxY == start.maxY)
        let short = TranslationController.resizedFrame(long, on: screen, upwards: upwards,
                                                       comparing: false, idealHeight: 222)
        #expect(short == start)
    }
}

@MainActor private final class PreviewEngine: TranslationEngine {
    let output: String
    init(_ output: String) { self.output = output }
    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        receive(output)
    }
}

/// Measure the real text views in a hidden panel. No language packs or screen capture.
@MainActor private func translationPreviewSize(_ workspace: TranslationWorkspace) async throws -> CGSize {
    _ = NSApplication.shared
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let size = TranslationController.panelSize(on: screen, comparing: workspace.compareWith != nil)
    let frame = NSRect(x: 200, y: 800 - size.height, width: size.width, height: size.height)
    let window = TranslationPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.contentView = nil; window.close() }
    let card = TranslationCard(workspace: workspace, copy: { _ in }, paste: { _ in }, manage: {}, close: {},
                               showEngines: {}, resize: { [weak window] comparing, height in
        guard let window else { return }
        let next = TranslationController.resizedFrame(window.frame, on: screen, upwards: false, comparing: comparing,
                                                      idealHeight: height)
        if next != window.frame { window.setFrame(next, display: true) }
    })
    let host = NSHostingView(rootView: card)
    host.sizingOptions = []
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    try #require(!window.isVisible)
    return window.frame.size
}

@MainActor @Test func translationHeightFollowsRenderedLinesAndLanguage() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    func height(_ text: String, output: String = "早上好。") async throws -> CGFloat {
        let workspace = TranslationWorkspace(preferences: prefs, text: text, isSelection: true,
                                             local: PreviewEngine(output), onSave: { _, _ in })
        workspace.request()
        defer { workspace.reset() }
        for _ in 0..<40 where workspace.pending { await Task.yield() }
        try #require(workspace.result.complete)
        return try await translationPreviewSize(workspace).height
    }
    let short = try await height("One\nTwo")
    let manual = try await height("One\nTwo\n三\n四\n五")
    let wrapped = try await height(String(repeating: "自动换行", count: 60))
    let longResult = try await height("Summary", output: String(repeating: "超长译文需要滚动。", count: 100))
    #expect(short == 222)
    #expect(manual > short)
    #expect(wrapped > short)
    #expect(longResult == 480)
}

@MainActor @Test func permissionAndLanguagePacksDoNotShowAReadyService() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = configured(SyntheticEngine(), suite: suite)
    let system = SystemEngine(availability: { _, _ in .supported })
    let workspace = TranslationWorkspace(preferences: prefs, text: "Good morning", isSelection: true,
                                         local: system, onSave: { _, _ in })
    defer { workspace.reset() }
    let card = TranslationCard(workspace: workspace, copy: { _ in }, paste: { _ in }, manage: nil, close: {})
    workspace.request()
    let choice = try #require(workspace.consent)
    #expect(card.engineSymbol == "exclamationmark.triangle")
    #expect(card.statusIndicator == nil)
    workspace.allow(choice)
    for _ in 0..<40 where workspace.pending { await Task.yield() }
    try #require(workspace.result.complete)
    // The service button marks a remote destination. The footer stays quiet.
    #expect(card.engineSymbol == "globe")
    #expect(card.statusIndicator == nil)
    workspace.choose("apple")
    for _ in 0..<80 where system.job == nil { await Task.yield() }
    try #require(system.job?.phase == .needsDownload)
    #expect(card.engineSymbol == "clock")
    #expect(card.statusIndicator == nil)
    workspace.notice = localized("Cancelled. Press Return to retry.", "已取消，按回车可重试。")
    #expect(card.statusIndicator == TranslationStyle.warning)
}

@MainActor @Test func translationTextContrastAcrossAppearances() {
    typealias Style = TranslationStyle
    for scheme in [ColorScheme.light, .dark] {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        func luminance(_ color: Color) -> Double {
            let value = color.resolve(in: environment)
            func linear(_ channel: Float) -> Double {
                let c = Double(channel)
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(value.red) + 0.7152 * linear(value.green) + 0.0722 * linear(value.blue)
        }
        func contrast(_ foreground: Color, _ background: Color) -> Double {
            let a = luminance(foreground), b = luminance(background)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        #expect((luminance(Style.base) > 0.5) == (scheme == .light))
        for foreground in [Style.label, Style.muted, Style.dim, Style.emphasis, Style.warning] {
            for background in [Style.base, Style.panel, Style.control, Style.selected] {
                #expect(contrast(foreground, background) >= 4.5)
            }
        }
        #expect(contrast(Style.onAccent, Style.accent) >= 4.5)
        #expect(contrast(Style.ready, Style.control) >= 3)
    }
}

@MainActor @Test func translationInputCaretFollowsAppearanceWhileEditing() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let preferences = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let input = TranslationWorkspace(preferences: preferences, text: "", isSelection: false,
                                     local: SyntheticEngine(), onSave: { _, _ in })
    input.sourceText = "Hello 中文"
    let card = TranslationCard(workspace: input, copy: { _ in }, paste: { _ in }, manage: nil, close: {})
    let host = NSHostingView(rootView: card.frame(width: 562, height: 222))
    let panel = TranslationPanel(contentRect: NSRect(x: 0, y: 0, width: 562, height: 222),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    defer { panel.contentView = nil; panel.close() }
    panel.contentView = host
    func editableView(_ view: NSView) -> NSView? {
        if let field = view as? NSTextField, field.isEditable { return field }
        if let editor = view as? NSTextView, editor.isEditable { return editor }
        for child in view.subviews {
            if let found = editableView(child) { return found }
        }
        return nil
    }
    for dark in [true, false, true] {
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let field = try #require(editableView(host))
        try #require(panel.makeFirstResponder(field))
        let editor = try #require(panel.firstResponder as? NSTextView)
        var text: NSColor?
        var caret: NSColor?
        editor.effectiveAppearance.performAsCurrentDrawingAppearance {
            text = editor.textColor?.usingColorSpace(.sRGB)
            caret = editor.insertionPointColor.usingColorSpace(.sRGB)
        }
        let foreground = try #require(text)
        let cursor = try #require(caret)
        #expect((foreground.redComponent > 0.5) == dark)
        #expect((cursor.greenComponent > 0.4) == dark)
        #expect(editor.string == input.sourceText)
        #expect(!panel.isVisible)
    }
}

/// Reproducible mock UI for release media. No real service, language pack or user settings.
@MainActor @Test func translationInterfacePreviews() async throws {
    guard let path = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !path.isEmpty else { return }
    _ = NSApplication.shared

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
    func capture<Content: View>(_ content: Content, size: CGSize, name: String) async throws {
        let host = NSHostingView(rootView: content.frame(width: size.width, height: size.height))
        let window = TranslationPanel(contentRect: NSRect(origin: .zero, size: size),
                                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        #expect(window.appearance == nil)
        // Reuse the mounted view, as when the user changes appearance with a card open.
        for dark in [true, false] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            try #require(!window.isVisible)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let edge = try #require(bitmap.colorAt(x: 5, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            #expect((edge.redComponent < 0.5) == dark)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let file = name + (dark ? "" : "Light") + ".png"
            try png.write(to: directory.appendingPathComponent(file), options: .atomic)
        }
        window.appearance = nil
        #expect(window.effectiveAppearance.name == NSApp.effectiveAppearance.name)
    }
    func render(_ workspace: TranslationWorkspace, name: String) async throws {
        let card = TranslationCard(workspace: workspace, copy: { _ in }, paste: { _ in }, manage: {}, close: {},
                                   showEngines: {})
        let size = try await translationPreviewSize(workspace)
        if name == "Translation" { #expect(size == NSSize(width: 562, height: 222)) }
        if name == "TranslationLong" { #expect(size.height > 222 && size.height <= 480) }
        try await capture(card, size: size, name: name)
    }
    for comparing in [false, true] {
        workspace.compareWith = comparing ? "sample" : nil
        workspace.request()
        if comparing { workspace.allow(try #require(workspace.consent)) }
        for _ in 0..<40 where workspace.pending { await Task.yield() }
        try #require(workspace.result.complete)
        if comparing { try #require(workspace.comparison.complete) }
        try await render(workspace, name: comparing ? "TranslationCompare" : "Translation")
    }
    let long = TranslationWorkspace(preferences: prefs, text: """
        \(SampleTranslation.source)
        Large files now upload in the background. You can close the document and keep working while the upload finishes.
        Shared folders show who is viewing a file. Comments stay with the file when you move it to a different folder.
        """, isSelection: true, local: PreviewEngine("""
        \(sample.output)
        现在，大文件可以在后台上传。上传期间，你可以关闭文档，继续处理其他工作，无需等待上传完成。
        共享文件夹会显示正在查看文件的成员。将文件移到其他文件夹时，相关评论也会随文件一起移动。
        """), onSave: { _, _ in })
    long.request()
    for _ in 0..<40 where long.pending { await Task.yield() }
    try #require(long.result.complete)
    try await render(long, name: "TranslationLong")
    let input = TranslationWorkspace(preferences: prefs, text: "", isSelection: false, local: sample, onSave: { _, _ in })
    input.selectionFailed(SelectionFailure.inaccessible, requestAccess: {})
    try await render(input, name: "TranslationAccessibility")
    input.selectionFailed(SelectionFailure.unavailable, requestAccess: nil)
    try await render(input, name: "TranslationInput")
    #expect(input.notice == SelectionFailure.unavailable.localizedDescription)
    input.sourceText = "New input\n中英文混合输入"
    #expect(input.notice == nil)
    try await render(input, name: "TranslationDraft")
    let system = SystemEngine(availability: { _, _ in .supported })
    let download = TranslationWorkspace(preferences: prefs, text: SampleTranslation.source, isSelection: true,
                                        local: system, onSave: { _, _ in })
    defer { download.reset() }
    download.request()
    for _ in 0..<80 where system.job == nil { await Task.yield() }
    try #require(system.job?.phase == .needsDownload)
    try await render(download, name: "TranslationDownload")
    let menu = EngineMenuState(workspace)
    try await capture(TranslationEngineMenu(menu: menu, choose: { _ in }, manage: {}),
                      size: CGSize(width: 314, height: menu.rows.count * 41 + 53), name: "TranslationEngines")
    prefs.options.approvedDestinations = nil
    workspace.choose("sample")
    try #require(workspace.consent != nil)
    try await render(workspace, name: "TranslationConsent")
    try await capture(TranslationSettings(preferences: prefs),
                      size: CGSize(width: 1024, height: 678), name: "TranslationSettings")
    // The whole page, so the Advanced card below the services is checked too.
    try await capture(TranslationSettings(preferences: prefs),
                      size: CGSize(width: 1024, height: 1000), name: "TranslationSettingsFull")
    prefs.requestedService = "openai"
    try await capture(TranslationSettings(preferences: prefs),
                      size: CGSize(width: 605, height: 500), name: "TranslationService")
    #expect(prefs.requestedService == nil)
    let candidates = ["sample/text-fast", "sample/text-balanced", "sample/text-large", "sample/text-long-context"]
    try await capture(ModelChoices(models: candidates, selected: candidates[1], select: { _ in }, dismiss: {}),
                      size: CGSize(width: 350, height: 177), name: "ModelChoices")

    // Screenshot text beside its translation, line by line, and a failed default service.
    let shot = TranslationWorkspace(preferences: prefs, text: """
        Storage almost full
        You have used 92% of your plan.
        Remove old versions or upgrade to keep syncing.
        Not now
        Manage storage
        """, isSelection: false, local: PreviewEngine("""
        存储空间即将用完
        你已使用套餐容量的 92%。
        删除旧版本或升级套餐，才能继续同步。
        暂不处理
        管理存储空间
        """), onSave: { _, _ in })
    shot.isScreenshot = true
    shot.request()
    for _ in 0..<40 where shot.pending { await Task.yield() }
    try #require(shot.result.complete)
    let fallbackSuite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: fallbackSuite) }
    let failing = TranslationPreferences(defaults: UserDefaults(suiteName: fallbackSuite)!)
    failing.plugins = [TranslationPlugin(id: "sample", name: "Demo", privacyNotice: "Local sample", engine: FailingPreviewEngine())]
    failing.options.enabledPlugins = ["sample"]
    failing.options.provider = "sample"
    failing.options.ask = false
    failing.options.fallback = true
    let fallback = TranslationWorkspace(preferences: failing, text: workspace.sourceText, isSelection: true,
                                        local: sample, onSave: { _, _ in })
    fallback.request()
    for _ in 0..<40 where fallback.pending { await Task.yield() }
    try #require(fallback.result.fallback && fallback.result.complete)
    try await render(shot, name: "TranslationScreenshot")
    try await render(fallback, name: "TranslationFallback")
    let compact = TranslationCard(workspace: fallback, copy: { _ in }, paste: { _ in }, manage: {}, close: {},
                                  showEngines: {})
    let compactSize = CGSize(width: 480, height: 222)
    let fitted = NSHostingController(rootView: compact).sizeThatFits(in: compactSize)
    #expect(fitted.width <= compactSize.width)
    try await capture(compact, size: compactSize, name: "TranslationFallbackCompact")
    // The same cards in Simplified Chinese, so clipped or crowded labels show up.
    try await inPreviewLanguage("zh-Hans") {
        try await render(workspace, name: "TranslationConsentZh")
        workspace.compareWith = nil
        workspace.choose("apple")
        for _ in 0..<40 where workspace.pending { await Task.yield() }
        try await render(workspace, name: "TranslationZh")
        let reference = TranslationWorkspace(preferences: prefs, text: "In the morning, mist rises along the river.",
            isSelection: true, local: PreviewEngine("清晨，薄雾沿着河流升起。"), onSave: { _, _ in })
        reference.request()
        for _ in 0..<40 where reference.pending { await Task.yield() }
        try #require(reference.result.complete)
        try await render(reference, name: "TranslationReferenceZh")
        prefs.requestedService = "openai"
        try await capture(TranslationSettings(preferences: prefs),
                          size: CGSize(width: 605, height: 500), name: "TranslationServiceZh")
        workspace.compareWith = "sample"
        workspace.refreshTranslation()
        if let consent = workspace.consent { workspace.allow(consent) }
        for _ in 0..<40 where workspace.pending { await Task.yield() }
        try await render(workspace, name: "TranslationCompareZh")
        try await render(shot, name: "TranslationScreenshotZh")
        // Errors are localized when the request fails, before SwiftUI renders the status.
        fallback.request()
        for _ in 0..<40 where fallback.pending { await Task.yield() }
        try #require(fallback.result.fallback && fallback.result.complete)
        #expect(fallback.result.fallbackReason == TranslationFailure.http(503).localizedDescription)
        try await render(fallback, name: "TranslationFallbackZh")
    }
}

@MainActor private final class FailingPreviewEngine: TranslationEngine {
    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        throw TranslationFailure.http(503)
    }
}

/// Render snapshots in another language. Only for the serial preview run: the override is process-wide.
@MainActor func inPreviewLanguage(_ language: String, _ body: @MainActor () async throws -> Void) async rethrows {
    let defaults = UserDefaults.standard
    let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    var next = previous
    next["AppleLanguages"] = [language]
    defaults.setVolatileDomain(next, forName: UserDefaults.argumentDomain)
    defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
    #expect(TranslationPreferences.name("en") == Locale(identifier: language).localizedString(forIdentifier: "en"))
    try await body()
}

@MainActor @Test func APIKeyPreviewNeverRevealsShortOrFullSecrets() {
    #expect(ServiceEditor.keyPreview("abc") == "••••••••")
    #expect(ServiceEditor.keyPreview("12345678  ") == "••••••••")
    #expect(ServiceEditor.keyPreview("synthetic-example-4F9x\n") == "•••••••• 4F9x")
}

@MainActor @Test func inputPanelReturnRespectsCompositionRepeatAndConsent() async throws {
    final class SyntheticInput: NSTextView {
        var composing = true
        override func hasMarkedText() -> Bool { composing }
    }
    _ = NSApplication.shared
    let panel = TranslationPanel(contentRect: .init(x: 0, y: 0, width: 562, height: 222),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    let suite = UUID().uuidString
    defer { panel.close(); UserDefaults.standard.removePersistentDomain(forName: suite) }
    let engine = SyntheticEngine()
    let prefs = configured(engine, suite: suite)
    let workspace = TranslationWorkspace(preferences: prefs, text: "", isSelection: false,
                                         local: SyntheticEngine()) { _, _ in }
    var pasted = [String]()
    panel.submit = { workspace.submit { pasted.append($0) } }
    let input = SyntheticInput(frame: panel.frame)
    panel.contentView = input
    try #require(panel.makeFirstResponder(input))
    #expect(!panel.isVisible)
    func enter(_ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
        struct MissingKeyEvent: Error {}
        let event: NSEvent? = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
            windowNumber: panel.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: repeating, keyCode: flags.contains(.numericPad) ? 76 : 36)
        guard let event else { throw MissingKeyEvent() }
        return event
    }
    workspace.sourceText = "Good morning!\nGood night."
    _ = panel.performKeyEquivalent(with: try enter())
    #expect(workspace.editing)
    input.composing = false
    _ = panel.performKeyEquivalent(with: try enter(.shift))
    #expect(workspace.editing)
    panel.sendEvent(try enter())
    let approval = try #require(workspace.consent)
    panel.sendEvent(try enter())
    #expect(workspace.consent == approval)
    #expect(engine.requests.isEmpty)
    workspace.allow(approval)
    panel.sendEvent(try enter())
    #expect(pasted.isEmpty)
    for _ in 0..<80 where workspace.pending { await Task.yield() }
    #expect(engine.requests.map(\.text) == [workspace.sourceText])
    panel.sendEvent(try enter(repeating: true))
    #expect(pasted.isEmpty)
    panel.sendEvent(try enter(.numericPad))
    #expect(pasted == ["早上好。"])
    workspace.choose("apple")
    for _ in 0..<80 where workspace.pending { await Task.yield() }
    #expect(workspace.result.complete)
    #expect(workspace.footerStatus == nil)
}

@MainActor @Test func changingDraftCancelsTheOldPackAndCanSubmitAnotherLanguage() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let engine = SystemEngine { source, _ in source == Locale.Language(identifier: "de") ? .supported : .installed }
    let input = TranslationWorkspace(preferences: prefs, text: "Guten Morgen", isSelection: false,
                                     local: engine) { _, _ in }
    defer { input.reset() }
    input.source = "de"
    input.target = "zh-Hans"
    input.request()
    for _ in 0..<80 where engine.job == nil { await Task.yield() }
    let old = try #require(engine.job)
    #expect(old.phase == .needsDownload)
    input.sourceText = "The train leaves at nine tomorrow morning."
    input.source = "en"
    #expect(input.hasDraft && !input.pending)
    input.submit { _ in Issue.record("Draft revision pasted an old result") }
    for _ in 0..<80 where engine.job == nil || engine.job?.id == old.id { await Task.yield() }
    let current = try #require(engine.job)
    #expect(current.id != old.id && current.text == input.sourceText && current.phase == .translating)
    await engine.perform(current, prepare: {}) { _ in "新译文" }
    for _ in 0..<80 where input.pending { await Task.yield() }
    #expect(input.result.text == "新译文")
}

@MainActor @Test func languagePackConsentAndPreparationUseOnlyTheCurrentJob() async throws {
    let engine = SystemEngine(availability: { _, _ in .supported })
    let request = TranslationRequest(text: "Good morning!", source: "en", target: "zh-Hans")
    var prepares = 0
    var results = [String]()
    let task = Task { try await engine.translate(request) { results.append($0) } }
    defer { task.cancel() }
    for _ in 0..<80 where engine.job == nil { await Task.yield() }
    let first = try #require(engine.job)
    #expect(first.phase == .needsDownload)
    await engine.perform(first, prepare: { prepares += 1 }) { _ in "premature" }
    engine.requestDownload(UUID())
    #expect(engine.job?.phase == .needsDownload)
    #expect(prepares == 0)
    engine.requestDownload(first.id)
    let ready = try #require(engine.job)
    #expect(ready.phase == .preparing)
    await engine.perform(ready, prepare: { prepares += 1 }) { text in
        #expect(text == request.text)
        #expect(engine.job?.phase == .translating)
        return "早上好。"
    }
    try await task.value
    #expect(engine.job == nil)
    #expect(results == ["早上好。"])
    #expect(prepares == 1)
}

@MainActor @Test func languagePackFailuresAndCancellationCanRetryWithoutPersistingPartialResults() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let prefs = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let engine = SystemEngine(availability: { _, _ in .supported })
    let workspace = TranslationWorkspace(preferences: prefs, text: "Good morning!", isSelection: true, local: engine) { _, _ in
        Issue.record("A failed translation was stored")
    }
    defer { workspace.reset() }
    workspace.source = "en"
    for cancelled in [true, false] {
        workspace.request()
        for _ in 0..<80 where engine.job == nil { await Task.yield() }
        let job = try #require(engine.job)
        engine.requestDownload(job.id)
        await engine.perform(try #require(engine.job), prepare: {
            if cancelled { throw CancellationError() }
            throw URLError(.notConnectedToInternet)
        }) { _ in Issue.record("Translated before preparation"); return "invalid" }
        for _ in 0..<80 where workspace.pending { await Task.yield() }
        let error: TranslationFailure = cancelled ? .packCancelled : .packUnavailable
        #expect(workspace.result.failure == error.localizedDescription)
        #expect(!workspace.result.complete)
        #expect(engine.job == nil)
    }
    workspace.request()
    for _ in 0..<80 where engine.job == nil { await Task.yield() }
    let stale = try #require(engine.job)
    workspace.reset()
    for _ in 0..<80 where engine.job != nil { await Task.yield() }
    engine.requestDownload(stale.id)
    #expect(engine.job == nil)
    #expect(!workspace.pending)
}

@MainActor @Test func installedAndUnsupportedLanguagePairsSkipDownload() async throws {
    let request = TranslationRequest(text: "Hello", source: "en", target: "fr")
    let unsupported = SystemEngine(availability: { _, _ in .unsupported })
    await #expect(throws: TranslationFailure.unsupportedPair) {
        try await unsupported.translate(request) { _ in Issue.record("Unsupported pair") }
    }
    #expect(unsupported.job == nil)
    let installed = SystemEngine(availability: { _, _ in .installed })
    var output = ""
    let task = Task { try await installed.translate(request) { output = $0 } }
    defer { task.cancel() }
    for _ in 0..<80 where installed.job == nil { await Task.yield() }
    let job = try #require(installed.job)
    #expect(job.phase == .translating)
    await installed.perform(job, prepare: { Issue.record("Unexpected download") }) { _ in "Bonjour" }
    try await task.value
    #expect(output == "Bonjour")
}

@MainActor @Test func ignoringASelectionOriginInvalidatesPendingConsentAndQueuedRequests() async throws {
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let plugin = SyntheticEngine()
    let preferences = configured(plugin, suite: suite)
    var allowed = true
    let workspace = TranslationWorkspace(preferences: preferences, text: "Selection", isSelection: true) { _, _ in
        Issue.record("Ignored selection should not be saved")
    }
    workspace.sourceAllowed = { allowed }
    workspace.request()
    let pending = try #require(workspace.consent)
    allowed = false
    workspace.allow(pending)
    #expect(preferences.needsConsent(pending))
    #expect(workspace.consent == nil)
    #expect(workspace.editing && workspace.sourceText.isEmpty)
    #expect(workspace.notice == SelectionFailure.ignored.localizedDescription)
    allowed = true
    preferences.options.ask = false
    workspace.sourceText = "Second selection"
    workspace.sourceAllowed = { allowed }
    workspace.request()
    allowed = false
    for _ in 0..<80 where workspace.pending { await Task.yield() }
    #expect(plugin.requests.isEmpty)
    #expect(workspace.sourceText.isEmpty)
    #expect(!workspace.pending)
}

@MainActor @Test func revocationDuringAStreamDropsBothTheTextAndAnyAutomaticSave() async throws {
    final class RevokingEngine: TranslationEngine {
        var allowed = true
        func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
            receive("early")
            allowed = false
            receive("late")
        }
    }
    let suite = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let preferences = TranslationPreferences(defaults: UserDefaults(suiteName: suite)!)
    let engine = RevokingEngine()
    let workspace = TranslationWorkspace(preferences: preferences, text: "Selection", isSelection: true, local: engine) {
        _, _ in Issue.record("Revoked selection should not be saved")
    }
    workspace.sourceAllowed = { engine.allowed }
    workspace.request()
    for _ in 0..<80 where workspace.pending { await Task.yield() }
    #expect(!engine.allowed)
    #expect(workspace.result.text.isEmpty && workspace.sourceText.isEmpty)
    #expect(!workspace.result.complete)
    workspace.submit { _ in Issue.record("Revoked selection should not be pasted") }
}
