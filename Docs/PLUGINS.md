# Translation extensions

Stash provides a source-level plugin API. A host build links reviewed Swift code and registers an engine with its `TranslationController` before presenting settings. Plugins share the app process and its permissions. Review the implementation and license before including a plugin. Stash does not download or execute arbitrary bundles.

```swift
import StashTranslation

@MainActor
final class Glossary: TranslationEngine {
    func translate(_ request: TranslationRequest,
                   receive: @escaping @MainActor (String) -> Void) async throws {
        try Task.checkCancellation()
        guard request.source.hasPrefix("en"), request.target.hasPrefix("zh"),
              request.text.lowercased() == "clipboard" else {
            throw UnsupportedTerm()
        }
        receive("剪贴板")
    }

    struct UnsupportedTerm: Error {}
}

@MainActor
func registerGlossary(with controller: TranslationController) {
    controller.registerPlugin(id: "org.example.glossary", name: "Offline glossary",
                              privacyNotice: "Local lookup. No network requests.",
                              engine: Glossary())
}
```

The request contains the selected text, source and target language identifiers, and the resolved prompt. Emit only newly generated text in order, stop work on cancellation, and throw on failure. Returning without text is an error. The host can fall back to Apple Translation when enabled.

Use a stable unique ID, a clear display name and a privacy notice that identifies any network destination. A plugin must be explicitly enabled. Store credentials in Keychain, never in preferences, errors or logs. See the fake engines and consent, fallback and cancellation cases in [WorkspaceTests](../Tests/StashTranslationTests/WorkspaceTests.swift).
