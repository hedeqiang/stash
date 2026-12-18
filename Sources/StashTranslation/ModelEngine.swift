import Foundation

/// Do not forward user text or credentials to a redirect destination.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct ModelPage {
    let names: [String]
    let next: String?

    init(data: Data, format: ModelService.Format, key: String) throws {
        guard data.count <= 8 * 1024 * 1024,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["error"] == nil || json["error"] is NSNull,
              let rows = json["data"] as? [Any] else { throw TranslationFailure.invalidResponse }
        names = rows.compactMap { row in
            guard let model = row as? [String: Any], let raw = model["id"] as? String else { return nil }
            let id = raw.trimmingCharacters(in: .whitespaces)
            guard ModelService.validModelField(id, key: key), Self.supportsText(id, model) else { return nil }
            return id
        }
        if format == .anthropic, let more = json["has_more"] {
            guard let hasMore = more as? Bool else { throw TranslationFailure.invalidResponse }
            if hasMore {
                guard !rows.isEmpty, let cursor = json["last_id"] as? String else { throw TranslationFailure.invalidResponse }
                next = cursor
                return
            }
        }
        next = nil
    }

    // Keep unknown IDs from compatible providers unless their metadata or
    // a recognizable model family rules out text chat.
    private static let nonChat: Set<String> = [
        "embed", "embedding", "embeddings", "rerank", "reranker", "moderation",
        "realtime", "tts", "stt", "whisper", "transcribe", "transcription", "sora"
    ]
    private static func supportsText(_ id: String, _ model: [String: Any]) -> Bool {
        if model["lifecycle"] as? String == "retired" { return false }
        for field in ["input_modalities", "output_modalities"] {
            if let modes = model[field] as? [String], !modes.isEmpty, !modes.contains("text") { return false }
        }
        let name = id.split(separator: "/").last?.lowercased() ?? ""
        let words = name.split(whereSeparator: { "-_.:".contains($0) })
        guard !name.isEmpty, !words.contains(where: { nonChat.contains(String($0)) }) else { return false }
        return !["dall-e", "gpt-image", "chatgpt-image", "text-to-image", "text-to-speech", "speech-to-text"]
            .contains(where: name.hasPrefix)
    }
}

struct ServiceStream {
    private(set) var finished = false
    private(set) var hasText = false

    mutating func consume(_ line: String) throws -> String? {
        guard !finished, line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" {
            finished = true
            return nil
        }
        guard !payload.isEmpty else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              object["error"] == nil, object["type"] as? String != "error"
        else { throw TranslationFailure.invalidResponse }
        let choice = (object["choices"] as? [[String: Any]])?.first
        let delta = (object["delta"] ?? choice?["delta"]) as? [String: Any]
        if let reason = (choice?["finish_reason"] ?? delta?["stop_reason"]) as? String {
            guard ["stop", "end_turn", "stop_sequence"].contains(reason) else { throw TranslationFailure.interrupted }
            finished = true
        }
        if object["type"] as? String == "message_stop" { finished = true }
        guard let chunk = (delta?["content"] ?? delta?["text"]) as? String else { return nil }
        hasText = hasText || !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return chunk
    }

    func validate() throws {
        guard finished else { throw TranslationFailure.interrupted }
        guard hasText else { throw TranslationFailure.empty }
    }
}

final class ModelEngine: TranslationEngine {
    private let service: ModelService
    private let key: String
    private let session: URLSession

    init(service: ModelService, key: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.service = service
        self.key = key
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    // Gateways can expose thousands of models. Parse and sort off the UI actor.
    nonisolated func models() async throws -> [String] {
        var names = Set<String>(), cursors = Set<String>()
        var cursor: String?
        // Bound work even when a gateway emits a different cursor forever.
        for _ in 0..<32 {
            try Task.checkCancellation()
            let request = try service.modelRequest(key: key, after: cursor)
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            try check(response)
            let page = try ModelPage(data: data, format: service.format, key: key)
            try Task.checkCancellation()
            names.formUnion(page.names)
            guard let next = page.next else {
                guard !names.isEmpty else { throw TranslationFailure.missingModel }
                return names.sorted()
            }
            guard cursors.insert(next).inserted else { throw TranslationFailure.invalidResponse }
            cursor = next
        }
        throw TranslationFailure.invalidResponse
    }

    func translate(_ request: TranslationRequest, receive: @escaping @MainActor (String) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: service.request(for: request, key: key))
        try check(response)
        var stream = ServiceStream()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if let chunk = try stream.consume(line) { receive(chunk) }
            if stream.finished { break }
        }
        try stream.validate()
    }

    private nonisolated func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw TranslationFailure.invalidResponse }
        guard 200..<300 ~= http.statusCode else { throw TranslationFailure.http(http.statusCode) }
    }
}
