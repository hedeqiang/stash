import Foundation
import Security

struct ModelService: Codable, Identifiable, Equatable, Sendable {
    enum Format: String, Codable, CaseIterable {
        case openAI = "OpenAI"
        case anthropic = "Anthropic"
    }

    var id = UUID().uuidString
    var name: String
    var format: Format
    var baseURL: String
    var model = ""
    var enabled = false

    static let presets = [
        ModelService(id: "openai", name: "OpenAI", format: .openAI, baseURL: "https://api.openai.com/v1"),
        ModelService(id: "anthropic", name: "Anthropic", format: .anthropic, baseURL: "https://api.anthropic.com/v1"),
        ModelService(id: "deepseek", name: "DeepSeek", format: .openAI, baseURL: "https://api.deepseek.com"),
        ModelService(id: "ollama", name: "Ollama", format: .openAI, baseURL: "http://localhost:11434/v1")
    ]

    var preset: ModelService? { Self.presets.first { $0.id == id } }
    var keyAccount: String { "\(id)|\(format.rawValue)|\(baseURL)" }
    // Foundation versions differ in whether IPv6 hosts retain their brackets.
    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]
    var isLocal: Bool {
        guard let host = try? endpoint().host?.lowercased() else { return false }
        return Self.localHosts.contains(host)
    }
    var status: String {
        if enabled && !model.isEmpty { return localized("Ready · ", "可用 · ") + model }
        return model.isEmpty ? localized("Not configured", "未配置") : localized("Off", "已关闭")
    }

    func endpoint() throws -> URL {
        guard let url = URL(string: baseURL, encodingInvalidCharacters: false),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && Self.localHosts.contains(host))
        else { throw TranslationFailure.invalidEndpoint }
        return url
    }

    // IDs can migrate to preferences and cursors to query strings. Reject echoed
    // credentials, while short local placeholders like "k" can occur in model names.
    static func validModelField(_ value: String, key: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 1024,
              value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return false }
        guard !key.isEmpty, value.contains(key) else { return true }
        guard key.utf8.count < 8, value != key else { return false }
        return !value.components(separatedBy: CharacterSet(charactersIn: " :=/?&#")).contains(key)
    }

    func modelRequest(key: String, after cursor: String? = nil) throws -> URLRequest {
        var request = try request(for: nil, key: key)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cursor {
            // Only the opaque cursor comes from the provider. Never attach credentials
            // to a pagination URL supplied in a response or forward an echoed secret.
            guard format == .anthropic, !cursor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Self.validModelField(cursor, key: key), let url = request.url else {
                throw TranslationFailure.invalidResponse
            }
            request.url = url.appending(queryItems: [URLQueryItem(name: "after_id", value: cursor)])
        }
        return request
    }

    func request(for translation: TranslationRequest?, key: String) throws -> URLRequest {
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw TranslationFailure.invalidKey
        }
        let path = translation == nil ? "models" : (format == .openAI ? "chat/completions" : "messages")
        var request = URLRequest(url: try endpoint().appendingPathComponent(path), timeoutInterval: 45)
        switch format {
        case .openAI:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        case .anthropic:
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        }
        guard let translation else { return request }
        guard !model.isEmpty else { throw TranslationFailure.missingModel }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let message = ["role": "user", "content": translation.text]
        var body: [String: Any] = ["model": model, "stream": true]
        switch format {
        case .openAI:
            body["messages"] = [["role": "system", "content": translation.instruction], message]
        case .anthropic:
            body["system"] = translation.instruction
            body["messages"] = [message]
            body["max_tokens"] = 4096
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

/// Bind credentials to the full endpoint and format so editing a proxy can't forward
/// an existing key. The preferences record only public service metadata.
enum ModelKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.stash.translation",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func read(_ account: String) throws -> String {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8)
        else { throw TranslationFailure.keychain }
        return value
    }

    static func write(_ key: String, for account: String) throws {
        let query = query(account)
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw TranslationFailure.keychain }
            return
        }
        let attributes = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(key.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw TranslationFailure.keychain }
    }
}
