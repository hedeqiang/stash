import Foundation
import Testing
@testable import StashTranslation

@MainActor
private final class TestKeys {
    let suite = "Stash.Test.ServiceKeys." + UUID().uuidString
    var values: [String: String] = [:]
    var deniedWrites: Set<String> = []
    var deniedDeletes: Set<String> = []
    var reads: [String] = []
    var writes: [String] = []

    func preferences() -> TranslationPreferences {
        let store = ServiceKeys(read: { account in
            self.reads.append(account)
            return self.values[account] ?? ""
        }, write: { key, account in
            self.writes.append(account)
            if (key.isEmpty ? self.deniedDeletes : self.deniedWrites).contains(account) {
                throw TranslationFailure.keychain
            }
            self.values[account] = key.isEmpty ? nil : key
        })
        return TranslationPreferences(defaults: UserDefaults(suiteName: suite)!, keys: store)
    }
}

@MainActor struct ServiceKeyTests {
    private let keys = TestKeys()
    private let service = ModelService(name: "Synthetic", format: .openAI, baseURL: "https://a.invalid/v1",
                                       model: "sample", enabled: true)

    @Test func keylessServicesNeverLoadLeftoverCredentials() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: keys.suite) }
        let prefs = keys.preferences()
        keys.values[service.keyAccount] = "orphan"
        try prefs.update(service, key: nil)
        let reopened = keys.preferences()
        #expect(try reopened.savedKey(for: service) == "")
        _ = try reopened.engine(id: service.id, system: SampleTranslation())
        #expect(keys.reads.isEmpty)
        #expect(keys.writes.isEmpty)
    }

    @Test func failedRotationKeepsTheOriginalServiceAndRemovesTheNewSecret() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: keys.suite) }
        let prefs = keys.preferences()
        try prefs.update(service, key: "original")
        let approved = try #require(prefs.choices.first { $0.id == service.id })
        prefs.approve(approved)
        var next = service
        next.baseURL = "https://b.invalid/v1"
        keys.deniedWrites = [next.keyAccount]
        #expect(throws: TranslationFailure.self) { try prefs.update(next, key: "replacement") }
        #expect(keys.values == [service.keyAccount: "original"])
        keys.deniedWrites = []
        keys.deniedDeletes = [service.keyAccount]
        #expect(throws: TranslationFailure.self) { try prefs.update(next, key: "replacement") }
        #expect(keys.values == [service.keyAccount: "original"])
        let reopened = keys.preferences()
        #expect(reopened.choices.contains(approved))
        #expect(!reopened.needsConsent(approved))
        #expect(try reopened.savedKey(for: next) == "")
        #expect(try reopened.savedKey(for: service) == "original")

        keys.deniedDeletes = []
        try reopened.update(next, key: "replacement")
        let saved = keys.preferences()
        let destination = try #require(saved.choices.first { $0.id == service.id })
        #expect(saved.needsConsent(destination))
        #expect(keys.values == [next.keyAccount: "replacement"])
        #expect(try saved.savedKey(for: next) == "replacement")
        #expect(try saved.savedKey(for: service) == "")
    }

    @Test func legacyPresenceIsUnknownUntilAnExplicitKeyEdit() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: keys.suite) }
        let preset = try #require(ModelService.presets.first)
        #expect(keys.preferences().hasSavedKey(for: preset) == false)
        var legacy = TranslationOptions()
        legacy.keyAccounts = nil
        let defaults = try #require(UserDefaults(suiteName: keys.suite))
        defaults.set(try JSONEncoder().encode(legacy), forKey: "Stash.Translation.Options.v1")
        keys.values[preset.keyAccount] = "legacy"
        let prefs = keys.preferences()
        #expect(prefs.hasSavedKey(for: preset) == nil)
        #expect(keys.reads.isEmpty)
        #expect(try prefs.savedKey(for: preset) == "legacy")
        try prefs.update(preset, key: "")
        #expect(keys.preferences().hasSavedKey(for: preset) == false)
        #expect(keys.values.isEmpty)
        try prefs.update(preset, key: "synthetic-new-secret")
        #expect(keys.preferences().hasSavedKey(for: preset) == true)
        let data = try #require(defaults.data(forKey: "Stash.Translation.Options.v1"))
        #expect(!String(decoding: data, as: UTF8.self).contains("synthetic-new-secret"))
    }

    @Test func failedRollbackCannotReactivateAKeyOnALaterBlankSave() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: keys.suite) }
        let prefs = keys.preferences()
        try prefs.update(service, key: "original")
        var next = service
        next.format = .anthropic
        keys.deniedDeletes = [service.keyAccount, next.keyAccount]
        #expect(throws: TranslationFailure.self) { try prefs.update(next, key: "uncommitted") }
        #expect(keys.values[next.keyAccount] == "uncommitted")
        #expect(try prefs.savedKey(for: next) == "")

        keys.deniedDeletes = []
        try prefs.update(next, key: nil)
        let reopened = keys.preferences()
        #expect(try reopened.savedKey(for: next) == "")
        #expect(keys.values[service.keyAccount] == nil)
        #expect(keys.reads.isEmpty)
    }

    @Test func serviceRemovalAndEraseAreScopedAndCanBeRetried() throws {
        defer { UserDefaults.standard.removePersistentDomain(forName: keys.suite) }
        let prefs = keys.preferences()
        var other = service
        other.id = UUID().uuidString
        try prefs.update(service, key: "first")
        try prefs.update(other, key: "second")
        var edited = service
        edited.model = "new-model"
        try prefs.update(edited, key: nil)
        #expect(try prefs.savedKey(for: edited) == "first")

        keys.deniedDeletes = [service.keyAccount]
        #expect(throws: TranslationFailure.self) { try prefs.update(edited, key: "") }
        #expect(throws: TranslationFailure.self) { try prefs.remove(edited) }
        #expect(try keys.preferences().savedKey(for: edited) == "first")
        keys.deniedDeletes = []
        try prefs.remove(edited)
        #expect(!prefs.choices.contains { $0.id == edited.id })
        #expect(keys.values == [other.keyAccount: "second"])
        #expect(try keys.preferences().savedKey(for: other) == "second")
    }
}
