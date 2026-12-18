import AVFoundation
import SwiftUI

/// A single result column. A new request always has a new generation, even
/// when a third-party source keeps emitting events after cancellation.
@Observable @MainActor
final class TranslationResult {
    var onTranslated: () -> Void = {}
    private let local: TranslationEngine
    var system: SystemEngine? { local as? SystemEngine }

    init(local: TranslationEngine? = nil) {
        self.local = local ?? SystemEngine()
    }
    private(set) var text = ""
    private(set) var pending = false
    private(set) var complete = false
    private(set) var failure: String?
    private(set) var fallback = false
    private(set) var requestedDestination: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    func run(_ request: TranslationRequest, preferences: TranslationPreferences, provider: String,
             sourceAllowed: @escaping @MainActor () -> Bool = { true },
             onSuccess: @escaping (String, String) -> Void) {
        reset()
        pending = true
        let id = generation
        let approved = preferences.choices.first { $0.id == provider }
        task = Task { [self] in
            defer { if id == generation { pending = false } }
            // Another UI event may close the panel or change the configured service
            // before this task first runs. Check again before reading the key or sending text.
            guard !Task.isCancelled, generation == id, sourceAllowed() else { return }
            guard let approved, preferences.choices.contains(approved), !preferences.needsConsent(approved) else {
                failure = localized("Service settings changed. Try again.", "服务配置已更改，请重试。")
                return
            }
            let append: @MainActor (String) -> Void = { [weak self] chunk in
                guard let self, self.generation == id, self.pending, !Task.isCancelled, sourceAllowed() else { return }
                self.text += chunk
            }
            do {
                do {
                    let engine = try preferences.engine(id: provider, system: local)
                    guard id == generation, !Task.isCancelled, sourceAllowed() else { return }
                    requestedDestination = approved.destination
                    try await engine.translate(request) { [weak self] chunk in
                        if self?.fallback == false { append(chunk) }
                    }
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.empty }
                } catch {
                    try Task.checkCancellation()
                    guard id == generation, sourceAllowed() else { return }
                    guard provider != "apple", preferences.options.fallback else { throw error }
                    fallback = true
                    text = ""
                    try await local.translate(request, receive: append)
                }
                try Task.checkCancellation()
                guard id == generation, sourceAllowed() else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.empty }
                complete = true
                onTranslated()
                if id == generation, preferences.options.save, sourceAllowed() { onSuccess(request.text, text) }
            } catch {
                guard id == generation, !Task.isCancelled else { return }
                text = ""
                if provider == "apple" || fallback {
                    failure = SystemEngine.message(for: error)
                } else {
                    failure = (error as? TranslationFailure)?.localizedDescription
                        ?? localized("Service unavailable. Try again or switch services.", "服务不可用，请重试或切换服务。")
                }
            }
        }
    }

    func reset() {
        generation = UUID()
        task?.cancel()
        task = nil
        text = ""
        failure = nil
        pending = false
        complete = false
        fallback = false
        requestedDestination = nil
    }
}

@Observable @MainActor
final class TranslationWorkspace {
    let preferences: TranslationPreferences
    let result: TranslationResult
    let comparison = TranslationResult()
    let isSelection: Bool
    private var automaticLanguage: String
    var sourceText: String {
        didSet {
            guard sourceText != oldValue else { return }
            automaticLanguage = TranslationRequest.detect(sourceText)
            if editing { notice = nil }
        }
    }
    var editing: Bool
    var source = ""
    var target = ""
    var provider: String
    var compareWith: String?
    var prompt = Prompt.translate
    // A new notice or the first edit retires the previous recovery action.
    var notice: String? { didSet { requestAccessibility = nil } }
    private(set) var requestAccessibility: (() -> Void)?
    var consent: TranslationPreferences.Choice?
    private(set) var usedOtherService = false
    private let onSave: (String, String) -> Void
    @ObservationIgnored var sourceAllowed: () -> Bool = { true }
    @ObservationIgnored private var speech: AVSpeechSynthesizer?

    init(preferences: TranslationPreferences, text: String, isSelection: Bool, local: TranslationEngine? = nil,
         onSave: @escaping (String, String) -> Void) {
        self.preferences = preferences
        result = TranslationResult(local: local)
        automaticLanguage = TranslationRequest.detect(text)
        sourceText = text
        editing = text.isEmpty
        self.isSelection = isSelection
        self.onSave = onSave
        provider = preferences.defaultID
        preferences.track(self)
    }

    func selectionFailed(_ error: Error, requestAccess: (() -> Void)?) {
        notice = error.localizedDescription
        if error as? SelectionFailure == .inaccessible { requestAccessibility = requestAccess }
    }

    var detected: String { source.isEmpty ? automaticLanguage : source }
    var pending: Bool { result.pending || comparison.pending }

    /// The original application may have been added to the ignore list while
    /// the panel was waiting for consent, a service response or a language pack.
    func checkSource() -> Bool {
        guard !sourceAllowed() else { return true }
        reset()
        sourceText = ""
        editing = true
        notice = SelectionFailure.ignored.localizedDescription
        sourceAllowed = { true } // A new, explicitly typed draft carries no selection.
        return false
    }

    var localStatus: String {
        if usedOtherService {
            return localized("Apple Translation on this Mac · Another service was used earlier.",
                             "当前使用系统翻译，本次会话此前使用过其他服务。")
        }
        return result.complete ?
            localized("Translated on this Mac. Nothing was sent anywhere.", "翻译已在本机完成，未向外部发送内容。") :
            localized("On this Mac · Apple Translation", "系统翻译 · 仅在本机处理")
    }

    var destination: String {
        if !target.isEmpty { return target }
        let options = preferences.options
        return TranslationRequest.destination(from: detected, preferred: options.preferred, reverse: options.reverse, swap: options.swap)
    }

    /// The first Return submits the draft. Only a later, deliberate Return
    /// can paste a completed result. Never let Return approve a destination.
    func submit(paste: (String) -> Void) {
        guard checkSource(), !pending, consent == nil else { return }
        if result.complete, !editing {
            paste(result.text)
        } else if !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request()
        }
    }

    func request() {
        guard checkSource() else { return }
        reset()
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            editing = true
            return
        }
        editing = false
        let options = preferences.options
        let ids = [provider, compareWith].compactMap { $0 }
        for id in ids {
            guard let choice = preferences.choices.first(where: { $0.id == id }) else {
                notice = localized("Service disabled. Choose another service.", "该服务已关闭，请切换服务。")
                return
            }
            if preferences.needsConsent(choice) {
                consent = choice
                return
            }
        }
        let mode = provider == "apple" && compareWith == nil ? Prompt.translate : prompt
        let custom = options.prompts[mode.rawValue] ?? ""
        let instruction = custom.isEmpty ? mode.instruction : custom
        let request = TranslationRequest(text: sourceText, source: detected, target: destination, prompt: instruction)
        let allowed = { @MainActor [weak self] in self?.checkSource() == true }
        result.run(request, preferences: preferences, provider: provider, sourceAllowed: allowed, onSuccess: onSave)
        if let compareWith {
            comparison.run(request, preferences: preferences, provider: compareWith, sourceAllowed: allowed, onSuccess: onSave)
        }
    }

    func allow(_ choice: TranslationPreferences.Choice) {
        guard checkSource(), consent == choice, preferences.choices.contains(choice) else { return }
        preferences.approve(choice)
        request()
    }

    func serviceDisabled(_ id: String) {
        guard provider == id || compareWith == id else { return }
        reset()
        if provider == id { provider = "apple" }
        compareWith = nil
        notice = localized("Service disabled. Translate again to continue.", "服务已关闭，请重新翻译。")
    }

    func choose(_ id: String) {
        guard preferences.choices.contains(where: { $0.id == id }) else { return }
        provider = id
        if id == compareWith { compareWith = nil }
        refreshTranslation()
    }

    /// The editor promises Return to submit. Never send an unfinished draft
    /// merely because the user is choosing a service, language or prompt.
    func refreshTranslation() {
        if !editing { request() }
    }

    func save(_ text: String) {
        guard checkSource() else { return }
        onSave(sourceText, text)
        notice = localized("Saved to Shelf", "已存入 Shelf")
    }

    func speak(_ text: String, language: String) {
        guard checkSource() else { return }
        if let speech, speech.isSpeaking {
            speech.stopSpeaking(at: .immediate)
            return
        }
        let synthesizer = speech ?? AVSpeechSynthesizer()
        speech = synthesizer
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language)
        synthesizer.speak(utterance)
    }

    func reset() {
        if result.requestedDestination != nil || comparison.requestedDestination != nil {
            usedOtherService = true
        }
        consent = nil
        notice = nil
        result.reset()
        comparison.reset()
        speech?.stopSpeaking(at: .immediate)
    }
}
