import Foundation
import Testing
@testable import Stash

/// Runs the body with Simplified Chinese as the preferred language, then restores the arguments domain.
/// Every module reads `Locale.preferredLanguages` when a string is shown, so rendered views switch too.
/// The language is process-wide, so this only runs for `Scripts/preview.sh`, which runs tests serially.
@MainActor
func inChinese(_ body: () async throws -> Void) async rethrows {
    guard ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"]?.isEmpty == false else { return }
    let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    var domain = original
    domain["AppleLanguages"] = ["zh-Hans"]
    UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    defer { UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
    #expect(L("en", "zh") == "zh")
    try await body()
}

@Test func supportedLanguage() {
    #expect(["Shelf", "置物架"].contains(L("Shelf", "置物架")))
}

