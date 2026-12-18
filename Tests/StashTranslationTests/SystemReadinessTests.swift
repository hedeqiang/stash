import Foundation
import Testing
import Translation
@testable import StashTranslation

/// Exercise the system's actual language availability, without installing any
/// assets, accessing another application or sending a user's selection.
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["STASH_TEST_SYSTEM_LANGUAGES"] == "1"))
func localSystemLanguageReadiness() async throws {
    let availability = LanguageAvailability()
    for (source, target, text) in [("en", "zh-Hans", "Good morning."), ("zh-Hans", "en", "早上好。")] {
        let from = Locale.Language(identifier: source), to = Locale.Language(identifier: target)
        let status = await availability.status(from: from, to: to)
        let engine = SystemEngine()
        let request = TranslationRequest(text: text, source: source, target: target)
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { try await engine.translate(request) { _ in Issue.record("Unexpected translation") } }
        defer { task.cancel() }
        if status == .unsupported {
            await #expect(throws: TranslationFailure.self) { try await task.value }
            #expect(engine.job == nil)
            print("Apple Translation", source, target, "unsupported")
            continue
        }
        for _ in 0..<500 where engine.job == nil { try await Task.sleep(for: .milliseconds(10)) }
        let job = try #require(engine.job)
        #expect(job.phase == (status == .installed ? .translating : .needsDownload))
        print("Apple Translation", source, target, job.phase, "availability to job", start.duration(to: clock.now))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(engine.job == nil)
    }
}
