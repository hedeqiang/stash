import SwiftUI
import Translation

/// TranslationSession can present Apple's language pack consent only when
/// attached to a live SwiftUI view. Each job owns a separate translationTask.
@MainActor @Observable
final class SystemEngine: TranslationEngine {
    struct Job: Identifiable {
        enum Phase { case needsDownload, preparing, translating }
        let id: UUID
        let text: String
        let source: Locale.Language
        let target: Locale.Language
        var phase: Phase
    }

    typealias Availability = (Locale.Language, Locale.Language) async -> LanguageAvailability.Status
    private let availability: Availability
    private(set) var job: Job?
    @ObservationIgnored private var completion: CheckedContinuation<String, Error>?

    init(availability: @escaping Availability = { await LanguageAvailability().status(from: $0, to: $1) }) {
        self.availability = availability
    }

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        let source = Locale.Language(identifier: request.source)
        let target = Locale.Language(identifier: request.target)
        guard source != target else { throw TranslationFailure.unsupportedPair }
        let status = await availability(source, target)
        try Task.checkCancellation()
        guard status != .unsupported else { throw TranslationFailure.unsupportedPair }
        let id = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                if let previous = job { finish(previous, with: .failure(CancellationError())) }
                completion = continuation
                job = Job(id: id, text: request.text, source: source, target: target,
                          phase: status == .supported ? .needsDownload : .translating)
            }
        } onCancel: {
            Task { @MainActor in
                if let job = self.job, job.id == id { self.finish(job, with: .failure(CancellationError())) }
            }
        }
        try Task.checkCancellation()
        receive(result)
    }

    func requestDownload(_ id: UUID) {
        guard job?.id == id, job?.phase == .needsDownload else { return }
        job?.phase = .preparing
    }

    func perform(_ current: Job, prepare: () async throws -> Void,
                 translate: (String) async throws -> String) async {
        guard job?.id == current.id, job?.phase == current.phase, current.phase != .needsDownload else { return }
        do {
            try Task.checkCancellation()
            if current.phase == .preparing {
                try await prepare()
                try Task.checkCancellation()
                guard job?.id == current.id else { return }
                job?.phase = .translating
            }
            let result = try await translate(current.text)
            try Task.checkCancellation()
            finish(current, with: .success(result))
        } catch {
            if job?.id == current.id, job?.phase == .preparing {
                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled ||
                    (error as? CocoaError)?.code == .userCancelled
                finish(current, with: .failure(cancelled ? TranslationFailure.packCancelled : TranslationFailure.packUnavailable))
            } else {
                finish(current, with: .failure(error))
            }
        }
    }

    static func message(for error: Error) -> String {
        if let failure = error as? TranslationFailure { return failure.localizedDescription }
        switch error {
        case TranslationError.unsupportedLanguagePairing, TranslationError.unsupportedSourceLanguage,
             TranslationError.unsupportedTargetLanguage:
            return TranslationFailure.unsupportedPair.localizedDescription
        case TranslationError.unableToIdentifyLanguage:
            return localized("Choose the source language and try again.", "请选择原文语言后重试。")
        case TranslationError.nothingToTranslate:
            return localized("Enter some text to translate.", "请输入需要翻译的文字。")
        default:
            return localized("Apple Translation failed. Check language packs, retry or switch services.",
                             "系统翻译失败。请检查语言包后重试，或切换翻译服务。")
        }
    }

    private func finish(_ job: Job, with result: Result<String, Error>) {
        guard self.job?.id == job.id else { return }
        self.job = nil
        completion?.resume(with: result)
        completion = nil
    }

    @ViewBuilder var sessionView: some View {
        if let job, job.phase != .needsDownload {
            Color.clear.frame(width: 1, height: 1)
                .translationTask(source: job.source, target: job.target) { session in
                    await self.perform(job, prepare: { try await session.prepareTranslation() },
                                       translate: { try await session.translate($0).targetText })
                }
                .id(job.id)
        }
    }
}
