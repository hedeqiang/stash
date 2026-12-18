import SwiftUI
import Translation

/// TranslationSession can present Apple's language pack consent only when
/// attached to a live SwiftUI view. Each job owns a separate translationTask.
@MainActor @Observable
final class SystemEngine: TranslationEngine {
    struct Job: Identifiable {
        let id: UUID
        let text: String
        let source: Locale.Language
        let target: Locale.Language
        let needsDownload: Bool
    }

    private(set) var job: Job?
    @ObservationIgnored private var completion: CheckedContinuation<String, Error>?

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        let source = Locale.Language(identifier: request.source)
        let target = Locale.Language(identifier: request.target)
        let status = await LanguageAvailability().status(from: source, to: target)
        try Task.checkCancellation()
        guard status != .unsupported else { throw TranslationFailure.unsupportedPair }
        let id = UUID()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                if let previous = job { finish(previous, with: .failure(CancellationError())) }
                completion = continuation
                job = Job(id: id, text: request.text, source: source, target: target, needsDownload: status == .supported)
            }
        } onCancel: {
            Task { @MainActor in
                if let job = self.job, job.id == id { self.finish(job, with: .failure(CancellationError())) }
            }
        }
        try Task.checkCancellation()
        receive(result)
    }

    private func finish(_ job: Job, with result: Result<String, Error>) {
        guard self.job?.id == job.id else { return }
        self.job = nil
        completion?.resume(with: result)
        completion = nil
    }

    @ViewBuilder var sessionView: some View {
        if let job {
            Color.clear.frame(width: 1, height: 1)
                .translationTask(source: job.source, target: job.target) { session in
                    do {
                        if job.needsDownload { try await session.prepareTranslation() }
                        try Task.checkCancellation()
                        let output = try await session.translate(job.text)
                        self.finish(job, with: .success(output.targetText))
                    } catch {
                        self.finish(job, with: .failure(error))
                    }
                }
                .id(job.id)
        }
    }
}
