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
    /// The original service's error when Apple Translation stood in for it.
    private(set) var fallbackReason: String?
    /// The text is already in the target language. Nothing was translated or sent.
    private(set) var alreadyIn: String?
    private(set) var requestedDestination: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    /// Apple Translation can stand in only for the default service in the primary
    /// lane. A comparison lane shows its own failure instead of a second local copy.
    func run(_ request: TranslationRequest, preferences: TranslationPreferences, provider: String,
             allowFallback: Bool = true,
             sourceAllowed: @escaping @MainActor () -> Bool = { true },
             onSuccess: @escaping (String, String) -> Void) {
        reset()
        let id = generation
        let approved = preferences.choices.first { $0.id == provider }
        if provider == "apple", approved != nil, TranslationRequest.sameLanguage(request.source, request.target) {
            // Apple Translation has no identity pair. Show the text as it is.
            guard sourceAllowed() else { return }
            text = request.text
            alreadyIn = TranslationPreferences.name(request.target)
            complete = true
            return
        }
        pending = true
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
                    guard provider != "apple", allowFallback, provider == preferences.defaultID,
                          preferences.options.fallback else { throw error }
                    fallbackReason = Self.message(for: error, provider: provider)
                    fallback = true
                    text = ""
                    if TranslationRequest.sameLanguage(request.source, request.target) {
                        text = request.text
                        alreadyIn = TranslationPreferences.name(request.target)
                    } else {
                        try await local.translate(request, receive: append)
                    }
                }
                try Task.checkCancellation()
                guard id == generation, sourceAllowed() else { return }
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslationFailure.empty }
                complete = true
                guard alreadyIn == nil else { return }
                onTranslated()
                if id == generation, preferences.options.save, sourceAllowed() {
                    onSuccess(request.text, text)
                    saved = true
                }
            } catch {
                guard id == generation, !Task.isCancelled else { return }
                text = ""
                failure = Self.message(for: error, provider: fallback ? "apple" : provider)
            }
        }
    }

    private(set) var saved = false

    func markSaved() { saved = true }

    static func message(for error: Error, provider: String) -> String {
        if provider == "apple" { return SystemEngine.message(for: error) }
        return (error as? TranslationFailure)?.localizedDescription
            ?? localized("Service unavailable. Try again or switch services.", "服务不可用，请重试或切换服务。")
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
        fallbackReason = nil
        alreadyIn = nil
        saved = false
        requestedDestination = nil
    }
}

@Observable @MainActor
final class TranslationWorkspace {
    let preferences: TranslationPreferences
    let result: TranslationResult
    let comparison = TranslationResult()
    let isSelection: Bool
    /// Text recognized in a screenshot. Never typed into, so Return copies.
    var isScreenshot = false
    /// Typed text keeps its editor above the result, so it can be revised.
    var isInput: Bool { !isSelection && !isScreenshot }
    private var automaticLanguage: String
    var sourceText: String {
        didSet {
            guard sourceText != oldValue else { return }
            automaticLanguage = TranslationRequest.detect(sourceText)
            // Revising typed text makes the shown result stale. Return translates again.
            if isInput && !editing && !sourceText.isEmpty { editing = true }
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
    @ObservationIgnored private var spoken: String?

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

    func name(of id: String) -> String {
        if id == "apple" { return localized("Apple Translation", "系统翻译") }
        return preferences.choices.first { $0.id == id }?.name
            ?? preferences.options.services.first { $0.id == id }?.name ?? id
    }

    /// Apple Translation and services at a loopback address never leave this Mac.
    func isLocal(_ id: String) -> Bool {
        id == "apple" || preferences.options.services.first { $0.id == id }?.isLocal == true
    }

    var staysLocal: Bool { [provider, compareWith].compactMap { $0 }.allSatisfy(isLocal) }

    /// Say where one lane's text goes before it is sent, and where it went afterwards.
    func privacyStatus(_ lane: TranslationResult, provider: String) -> String {
        if let language = lane.alreadyIn {
            return localized("Already in \(language). Nothing was sent anywhere.", "原文已是\(language)，未向外部发送内容。")
        }
        if lane.fallback {
            let reason = (lane.fallbackReason ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".。 "))
            return localized("\(name(of: provider)) failed: \(reason). Translated on this Mac instead.",
                             "\(name(of: provider)) 失败：\(reason)。已改用本机翻译。")
        }
        if provider == "apple" { return localStatus }
        guard let service = preferences.options.services.first(where: { $0.id == provider }) else {
            return preferences.choices.first { $0.id == provider }?.destination ?? ""
        }
        if service.isLocal { return localized("On this Mac · ", "在此 Mac 上 · ") + service.name }
        let host = (try? service.endpoint().host) ?? service.baseURL
        guard lane.requestedDestination != nil else {
            return localized("Sends to \(host) · \(service.model)", "将发送至 \(host) · \(service.model)")
        }
        return preferences.hasSavedKey(for: service) == true
            ? localized("Sent to \(host) with your key · \(service.model)", "已使用你的密钥发送至 \(host) · \(service.model)")
            : localized("Sent to \(host) · \(service.model)", "已发送至 \(host) · \(service.model)")
    }

    var privacyStatus: String {
        guard let compareWith else { return privacyStatus(result, provider: provider) }
        // Name each lane. "Nothing was sent anywhere" would be false beside a remote comparison.
        func lane(_ lane: TranslationResult, _ id: String) -> String {
            if let language = lane.alreadyIn, !lane.fallback {
                return name(of: id) + localized(": already in \(language)", "：原文已是\(language)")
            }
            if id == "apple" && !lane.fallback { return localized("Apple Translation on this Mac", "系统翻译在本机完成") }
            let status = privacyStatus(lane, provider: id)
            return status.hasPrefix(name(of: id)) ? status : name(of: id) + localized(": ", "：") + status
        }
        return lane(result, provider) + "  |  " + lane(comparison, compareWith)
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
        result.run(request, preferences: preferences, provider: provider, allowFallback: true,
                   sourceAllowed: allowed, onSuccess: onSave)
        if let compareWith {
            comparison.run(request, preferences: preferences, provider: compareWith, allowFallback: false,
                           sourceAllowed: allowed, onSuccess: onSave)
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

    func save(_ lane: TranslationResult) {
        guard checkSource(), lane.complete, !lane.saved else { return }
        onSave(sourceText, lane.text)
        lane.markSaved()
        notice = localized("Saved to Shelf", "已存入 Shelf")
    }

    /// Reading the same text again stops it. Reading the other text switches to it.
    func speak(_ text: String, language: String) {
        guard checkSource() else { return }
        if let speech, speech.isSpeaking {
            speech.stopSpeaking(at: .immediate)
            if spoken == text { spoken = nil; return }
        }
        let synthesizer = speech ?? AVSpeechSynthesizer()
        speech = synthesizer
        spoken = text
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
