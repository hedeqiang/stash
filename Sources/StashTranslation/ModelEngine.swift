import Foundation

/// Do not forward user text or credentials to a redirect destination.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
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

    func models() async throws -> [String] {
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        let (data, response) = try await session.data(for: service.request(for: nil, key: key))
        try check(response)
        let result = try JSONDecoder().decode(Listing.self, from: data)
        let names = Set(result.data.map(\.id).filter { !$0.isEmpty }).sorted()
        guard !names.isEmpty else { throw TranslationFailure.missingModel }
        return names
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

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw TranslationFailure.invalidResponse }
        guard 200..<300 ~= http.statusCode else { throw TranslationFailure.http(http.statusCode) }
    }
}
