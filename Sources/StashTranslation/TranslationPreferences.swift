import SwiftUI

enum Prompt: String, Codable, CaseIterable {
    case translate, polish, explain

    var title: String {
        switch self {
        case .translate: localized("Translate", "翻译")
        case .polish: localized("Polish", "润色")
        case .explain: localized("Explain", "解释")
        }
    }

    var instruction: String {
        switch self {
        case .translate: TranslationRequest.defaultPrompt
        case .polish: "Rewrite this {source} text in clear, idiomatic {target}. Preserve tone and meaning. Return only the edited text."
        case .explain: "Explain the meaning and context of this {source} text concisely in {target}."
        }
    }
}

struct TranslationOptions: Codable {
    var preferred = "zh-Hans"
    var reverse = "en"
    var swap = true
    var save = true
    var fallback = true
    var ask = true
    var provider = "apple"
    var services = ModelService.presets
    var prompts: [String: String] = [:]
    var approvedDestinations: [String: String]?
    var enabledPlugins: Set<String> = []
    // Public account name -> whether a key was saved. A missing entry is
    // unknown for legacy settings. Fresh presets intentionally start keyless.
    var keyAccounts: [String: Bool]? = Dictionary(uniqueKeysWithValues: ModelService.presets.map {
        ($0.keyAccount, false)
    })
}

struct ServiceKeys {
    let read: (String) throws -> String
    let write: (String, String) throws -> Void

    static let keychain = ServiceKeys(read: ModelKeychain.read, write: ModelKeychain.write)
}

struct TranslationPlugin: Identifiable {
    let id: String
    let name: String
    let privacyNotice: String
    let engine: TranslationEngine
}

@MainActor @Observable
final class TranslationPreferences {
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
        let destination: String?
    }

    private static let storageKey = "Stash.Translation.Options.v1"
    private let defaults: UserDefaults
    private let keys: ServiceKeys
    @ObservationIgnored private let workspaces = NSHashTable<TranslationWorkspace>.weakObjects()
    var options: TranslationOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options) { defaults.set(data, forKey: Self.storageKey) }
        }
    }

    var plugins: [TranslationPlugin] = []
    /// A service the translate window asked Settings to show. Settings clears it.
    var requestedService: String?

    init(defaults: UserDefaults = .standard, keys: ServiceKeys = .keychain) {
        self.defaults = defaults
        self.keys = keys
        if let data = defaults.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode(TranslationOptions.self, from: data) {
            self.options = stored
        } else {
            self.options = TranslationOptions()
        }
    }

    var choices: [Choice] {
        [Choice(id: "apple", name: localized("Apple Translation", "系统翻译"), destination: nil)] +
        options.services.filter { $0.enabled && !$0.model.isEmpty }.map {
            Choice(id: $0.id, name: $0.name, destination: $0.baseURL)
        } + plugins.filter { options.enabledPlugins.contains($0.id) }.map {
            Choice(id: $0.id, name: $0.name, destination: $0.privacyNotice)
        }
    }

    var defaultID: String { choices.contains { $0.id == options.provider } ? options.provider : "apple" }

    func needsConsent(_ choice: Choice) -> Bool {
        guard let destination = choice.destination else { return false }
        return options.ask && options.approvedDestinations?[choice.id] != destination
    }

    func approve(_ choice: Choice) {
        guard choices.contains(choice), let destination = choice.destination else { return }
        var approved = options.approvedDestinations ?? [:]
        approved[choice.id] = destination
        options.approvedDestinations = approved
    }

    func engine(id: String, system: TranslationEngine) throws -> TranslationEngine {
        guard choices.contains(where: { $0.id == id }) else { throw TranslationFailure.missingModel }
        if id == "apple" { return system }
        if let plugin = plugins.first(where: { $0.id == id }) { return plugin.engine }
        guard let service = options.services.first(where: { $0.id == id }) else { throw TranslationFailure.missingModel }
        return ModelEngine(service: service, key: try savedKey(for: service))
    }

    /// The settings form can ask this without unlocking the Keychain.
    func hasSavedKey(for service: ModelService) -> Bool? {
        guard options.services.contains(where: { $0.id == service.id && $0.keyAccount == service.keyAccount })
        else { return false }
        return options.keyAccounts?[service.keyAccount]
    }

    /// The service list's status line. A warning needs the user's action.
    func status(of service: ModelService) -> (text: String, warning: Bool) {
        if service.enabled && !service.model.isEmpty {
            return (localized("Ready · ", "可用 · ") + service.model, false)
        }
        if ModelCatalog.requiresKey(service), hasSavedKey(for: service) == false {
            return (localized("Needs an API key", "需要 API 密钥"), true)
        }
        if !service.model.isEmpty { return (localized("Hidden", "已隐藏"), false) }
        return (localized("Not configured", "未配置"), false)
    }

    func savedKey(for service: ModelService) throws -> String {
        guard hasSavedKey(for: service) != false else { return "" }
        return try keys.read(service.keyAccount)
    }

    func update(_ service: ModelService, key: String?) throws {
        let existing = options.services.first { $0.id == service.id }
        _ = try service.request(for: nil, key: key ?? "")
        var updated = options
        var accounts = updated.keyAccounts ?? [:]
        if let key, !key.isEmpty || hasSavedKey(for: service) != false {
            try keys.write(key, service.keyAccount)
        }
        if let existing, existing.keyAccount != service.keyAccount {
            if hasSavedKey(for: existing) != false {
                do {
                    try keys.write("", existing.keyAccount)
                } catch {
                    // Undo only the credential staged for this save. If even
                    // cleanup is denied, the new account is still unbound.
                    if let key, !key.isEmpty { try? keys.write("", service.keyAccount) }
                    throw error
                }
            }
            accounts.removeValue(forKey: existing.keyAccount)
            updated.approvedDestinations?.removeValue(forKey: service.id)
        }
        if key != nil || existing?.keyAccount != service.keyAccount {
            accounts[service.keyAccount] = key?.isEmpty == false
        }
        updated.keyAccounts = accounts
        if let index = updated.services.firstIndex(where: { $0.id == service.id }) {
            updated.services[index] = service
        } else {
            updated.services.append(service)
        }
        options = updated
        if !service.enabled { disable(service.id) }
    }

    func remove(_ service: ModelService) throws {
        guard service.preset == nil,
              options.services.contains(where: { $0.id == service.id && $0.keyAccount == service.keyAccount })
        else { return }
        var updated = options
        if hasSavedKey(for: service) != false {
            try keys.write("", service.keyAccount)
        }
        updated.keyAccounts?.removeValue(forKey: service.keyAccount)
        updated.services.removeAll { $0.id == service.id }
        options = updated
        disable(service.id)
    }

    func track(_ workspace: TranslationWorkspace) {
        workspaces.add(workspace)
    }

    /// Revocation is independent of saving edits. Never persist a draft URL, key
    /// or model just because the user switched off an existing service.
    func disable(_ id: String) {
        guard id != "apple" else { return }
        var updated = options
        if let index = updated.services.firstIndex(where: { $0.id == id }) {
            updated.services[index].enabled = false
        }
        updated.approvedDestinations?.removeValue(forKey: id)
        updated.enabledPlugins.remove(id)
        if updated.provider == id { updated.provider = "apple" }
        options = updated
        for workspace in workspaces.allObjects { workspace.serviceDisabled(id) }
    }

    static let languages = [
        "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "pt", "it", "ru", "ar",
        "nl", "tr", "uk", "th", "vi", "id", "hi", "pl", "sv", "da", "fi", "he", "el", "cs", "ms", "ro"
    ]

    static func name(_ tag: String) -> String {
        switch tag {
        case "zh-Hans": localized("Chinese (Simplified)", "简体中文")
        case "zh-Hant": localized("Chinese (Traditional)", "繁体中文")
        // macOS regional formatting can differ from the preferred interface language.
        default: Locale(identifier: localized("en", "zh-Hans")).localizedString(forIdentifier: tag) ?? tag
        }
    }
}

// The command-line SDK may declare the optional State macro without its plugin.
// Refer to the public SwiftUI property wrapper explicitly.
typealias ViewState<Value> = SwiftUI.State<Value>
