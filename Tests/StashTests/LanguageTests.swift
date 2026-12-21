import Foundation
import StashUI
import Testing
@testable import Stash
@testable import StashCapture
@testable import StashEditor
@testable import StashShare
@testable import StashSync
@testable import StashTranslation

/// Exercise the same override as Settings. Previews run serially because the language is process-wide.
@MainActor
func inChinese(_ body: () async throws -> Void) async rethrows {
    guard ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"]?.isEmpty == false else { return }
    let original = InterfaceLanguage.current
    defer { InterfaceLanguage.current = original }
    InterfaceLanguage.current = .simplifiedChinese
    #expect(Stash.L("en", "zh") == "zh")
    try await body()
}

@Test @MainActor func supportedLanguage() {
    let original = InterfaceLanguage.current
    let languages = Locale.preferredLanguages
    let target = TranslationPreferences().options.preferred
    defer { InterfaceLanguage.current = original }

    for language in [InterfaceLanguage.english, .simplifiedChinese] {
        InterfaceLanguage.current = language
        #expect(UserDefaults.standard.string(forKey: "interfaceLanguage") == language.rawValue)
        let chinese = language == .simplifiedChinese
        #expect(Page.general.title == (chinese ? "通用" : "General"))
        #expect(CaptureMode.window.label == (chinese ? "窗口" : "Window"))
        #expect(ImageError.failed.errorDescription == (chinese ? "图像渲染失败。" : "Could not render this image."))
        #expect(ShareFailure.invalidFile.errorDescription == (chinese ? "请选择已导出的图像或录屏。" : "Choose an exported image or recording."))
        #expect(SyncError.busy.errorDescription == (chinese ? "正在同步。" : "A sync is already in progress."))
        #expect(TranslationPreferences.name("ja") == Locale(identifier: language.rawValue).localizedString(forIdentifier: "ja"))
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(Library.dayName(date) == date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: language.locale)))
        #expect(TranslationPreferences().options.preferred == target)
        #expect(Locale.preferredLanguages == languages)
    }

    InterfaceLanguage.current = .system
    #expect(UserDefaults.standard.object(forKey: "interfaceLanguage") == nil)
    #expect(InterfaceLanguage.current.usesChinese == (languages.first?.hasPrefix("zh") == true))
}
