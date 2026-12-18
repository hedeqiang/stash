import Foundation
import Testing
@testable import StashTranslation

private let request = TranslationRequest(text: "A \"quote\" 🎉", source: "en", target: "zh-Hans")

@Test func presetsNeverSendByDefault() throws {
    #expect(ModelService.presets.count == 4)
    for service in ModelService.presets {
        #expect(!service.enabled)
        #expect(service.model.isEmpty)
        #expect(try service.request(for: nil, key: "").url?.lastPathComponent == "models")
    }
}

@Test func credentialsStayAtTheirConfiguredEndpoint() throws {
    var service = ModelService.presets[0]
    let account = service.keyAccount
    service.baseURL = "https://proxy.example.invalid/v1"
    #expect(service.keyAccount != account)
    #expect(throws: TranslationFailure.invalidKey) { try service.request(for: nil, key: "key\r\nextra") }
    for input in ["http://service.invalid", "https://foo:pass@host", "https://test/v1?key=a",
                  "http://localhost.evil.invalid", "file:///tmp/file", "https://example.invalid#key"] {
        service.baseURL = input
        #expect(throws: TranslationFailure.invalidEndpoint) { try service.endpoint() }
    }
}

@Test func compatibleRequestFormats() throws {
    for preset in ModelService.presets {
        var service = preset
        service.model = "test"
        let call = try service.request(for: request, key: "synthetic")
        let data = try #require(call.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == request.text)
        #expect(body["stream"] as? Bool == true)
        #expect(call.httpMethod == "POST")
        if service.format == .openAI {
            #expect(messages.first?["content"] == request.instruction)
            #expect(call.url?.path.hasSuffix("/chat/completions") == true)
            #expect(call.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
        } else {
            #expect(body["system"] as? String == request.instruction)
            #expect(call.url?.path == "/v1/messages")
            #expect(call.value(forHTTPHeaderField: "x-api-key") == "synthetic")
        }
    }
}

@Test func partialResultsAreNeverSuccessful() throws {
    var stream = ServiceStream()
    #expect(try stream.consume(#"data: {"choices":[{"delta":{"content":"A "}}]}"#) == "A ")
    #expect(throws: TranslationFailure.interrupted) { try stream.validate() }
    #expect(throws: TranslationFailure.interrupted) {
        try stream.consume(#"data: {"choices":[{"finish_reason":"length"}]}"#)
    }
    #expect(throws: TranslationFailure.invalidResponse) { try stream.consume(#"data: {"error":"error"}"#) }
    #expect(throws: TranslationFailure.invalidResponse) { try stream.consume("data: invalid") }
    #expect(try stream.consume("data: [DONE]") == nil)
    try stream.validate()
}

/// A private URLProtocol exercises URLSession byte streaming with no network access.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let data: String
        switch url.lastPathComponent {
        case "models":
            data = #"{"data":[{"id":"M2"},{"id":"M1"},{"id":"M2"}]}"#
        case "messages":
            data = """
            event: content_block_delta
            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"你"}}

            data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"好"}}

            data: {"type":"message_stop"}

            """
        default:
            data = """
            data: {"choices":[{"delta":{"role":"assistant"}}]}

            data: {"choices":[{"delta":{"content":"你"}}]}

            data: {"choices":[{"delta":{"content":"好"}}]}

            data: [DONE]

            """
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for byte in data.utf8 { client?.urlProtocol(self, didLoad: Data([byte])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Test func modelDiscoveryAndStreaming() async throws {
    for preset in ModelService.presets {
        var service = preset
        service.baseURL = "https://service.invalid/v1"
        service.model = "M1"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let engine = ModelEngine(service: service, key: "synthetic", configuration: config)
        #expect(try await engine.models() == ["M1", "M2"])
        var received: [String] = []
        try await engine.translate(request) { received.append($0) }
        #expect(received == ["你", "好"])
    }
}

@Test func controlCharactersInServiceCredentialsAreRejected() {
    let service = ModelService.presets[0]
    #expect(throws: TranslationFailure.invalidKey) { try service.request(for: nil, key: "key\u{0}suffix") }
}
