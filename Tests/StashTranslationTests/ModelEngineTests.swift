import Darwin
import Foundation
import Testing
@testable import StashTranslation

private let request = TranslationRequest(text: "A \"quote\" 🎉", source: "en", target: "zh-Hans")

@Test func presetsNeverSendByDefault() throws {
    let locations = [
        "openai": "https://api.openai.com/v1/models",
        "anthropic": "https://api.anthropic.com/v1/models",
        "deepseek": "https://api.deepseek.com/models",
        "ollama": "http://localhost:11434/v1/models"
    ]
    #expect(ModelService.presets.count == locations.count)
    for service in ModelService.presets {
        #expect(!service.enabled)
        #expect(service.model.isEmpty)
        let call = try service.modelRequest(key: service.isLocal ? "" : "sample-token")
        #expect(call.url?.absoluteString == locations[service.id])
        #expect(call.httpMethod == "GET" && call.httpBody == nil)
        #expect(call.value(forHTTPHeaderField: "Accept") == "application/json")
        let bearer = service.format == .openAI && !service.isLocal ? "Bearer sample-token" : nil
        #expect(call.value(forHTTPHeaderField: "Authorization") == bearer)
        #expect(call.value(forHTTPHeaderField: "x-api-key") == (service.format == .anthropic ? "sample-token" : nil))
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

/// Respond entirely in memory, including to unexpected pagination targets.
private final class CatalogProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let cursor = items.first?.value
        let data: String
        var status = 200
        guard request.httpMethod == "GET", request.httpBody == nil, url.path == "/proxy/v1/models",
              !url.absoluteString.contains("sample-token"), items.count <= 1,
              items.allSatisfy({ $0.name == "after_id" }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch url.host {
        case "gateway.invalid":
            data = #"""
                {"data":[
                  {"id":"  新服务/译文:32b "},{"id":"新服务/译文:32b"},{"id":"my-vision-chat"},
                  {"id":"namespace/custom.latest:8b"},{"id":"future-language","output_modalities":["text","image"]},
                  {"id":"text-embedding-3-small"},{"id":"nomic-embed-text:latest"},{"id":"org/kit-reranker-v1"},
                  {"id":"gpt-image-1"},{"id":"dall-e-3"},{"id":"tts-1"},{"id":"whisper-1"},
                  {"id":"gpt-4o-mini-transcribe"},{"id":"omni-moderation-latest"},{"id":"gpt-realtime"},
                  {"id":"voice","output_modalities":["audio"]},{"id":"stt","input_modalities":["audio"]},
                  {"id":"old","lifecycle":"retired"},{"id":null},{"id":42},{"id":" "},
                  {"id":"bad\nrow"},{"id":"sample-token"},{"id":"echo:sample-token"}
                ],"has_more":true,"next":"https://other.invalid/private"}
                """#
        case "messages.invalid":
            guard request.value(forHTTPHeaderField: "x-api-key") == "sample-token",
                  request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01",
                  request.value(forHTTPHeaderField: "Authorization") == nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
                return
            }
            if cursor == nil {
                data = #"{"data":[{"id":"z"}],"last_id":"a/b?&x=2#end","has_more":true,"next":"https://other.invalid"}"#
            } else if cursor == "a/b?&x=2#end" {
                data = #"{"data":[{"id":"z"},{"id":"a"}],"last_id":"a","has_more":false}"#
            } else {
                data = #"{"error":"bad cursor"}"#
            }
        case "repeats.invalid":
            data = #"{"data":[{"id":"old"}],"has_more":true,"last_id":"old"}"#
        case "short.invalid":
            data = #"{"data":[{"id":"local-seek:8b"},{"id":"k"},{"id":"Bearer k"},{"id":"echo:k"}]}"#
        case "endless.invalid":
            let page = (Int(cursor ?? "0") ?? 0) + 1
            data = #"{"data":[{"id":"item"}],"has_more":\#(page < 100),"last_id":"\#(page)"}"#
        case "missing.invalid":
            data = #"{"data":[{"id":"first"}],"has_more":true}"#
        case "echo.invalid":
            data = #"{"data":[{"id":"first"}],"has_more":true,"last_id":"sample-token"}"#
        case "empty.invalid":
            data = #"{"data":[{"id":"nomic-embed-text"},{"id":" "}]}"#
        case "error.invalid":
            data = #"{"error":"sample-token","data":[{"id":"ignore"}]}"#
        case "denied.invalid":
            status = 401
            data = #"{"error":"sample-token"}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor struct ModelCatalogTests {
    private func engine(_ host: String, format: ModelService.Format = .anthropic, key: String = "sample-token") -> ModelEngine {
        let draft = ModelService(name: "Custom", format: format, baseURL: "https://\(host).invalid/proxy/v1/")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatalogProtocol.self]
        return ModelEngine(service: draft, key: key, configuration: config)
    }

    @Test func compatibleCatalogKeepsUnknownTextModelsAndTags() async throws {
        let names = try await engine("gateway", format: .openAI).models()
        #expect(names == ["future-language", "my-vision-chat", "namespace/custom.latest:8b", "新服务/译文:32b"])
        #expect(try await engine("short", format: .openAI, key: "k").models() == ["local-seek:8b"])
    }

    @Test func messagesPaginationUsesOnlyTheOriginalEndpoint() async throws {
        #expect(try await engine("messages").models() == ["a", "z"])
    }

    @Test func brokenPagesNeverBecomePartialSuccessesOrExposeSecrets() async {
        for host in ["repeats", "endless", "missing", "echo", "error"] {
            await #expect(throws: TranslationFailure.invalidResponse) { try await engine(host).models() }
        }
        await #expect(throws: TranslationFailure.missingModel) { try await engine("empty").models() }
        await #expect(throws: TranslationFailure.http(401)) { try await engine("denied").models() }
    }
}

/// A real HTTP peer on an ephemeral loopback port. Keep the response open until the
/// test deliberately finishes it, so streaming and cancellation can't rely on EOF.
@MainActor
private final class LocalModelServer {
    private let listener: Int32
    private var client: Int32 = -1
    let baseURL: String

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, listen(fd, 1) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw error
        }
        listener = fd
        baseURL = "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/proxy/v1/"
    }

    deinit {
        if client >= 0 { close(client) }
        close(listener)
    }

    func engine(_ service: ModelService) -> ModelEngine {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForResource = 45
        return ModelEngine(service: service, key: "fake-test-key", configuration: config)
    }

    // These functional checks share the main actor with Vision and first-window
    // setup. A cold hosted Mac can spend several seconds in either operation.
    func wait(_ phase: String, until condition: () throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Loopback timed out during \(phase)")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func readRequest(_ format: ModelService.Format, models: Bool = false) async throws -> Data {
        try await wait("accept") {
            client = accept(listener, nil, nil)
            return client >= 0
        }
        var one: Int32 = 1
        try #require(setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0)
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var header = ""
        var body = Data()
        try await wait("request body") {
            let size = recv(client, &buffer, buffer.count, MSG_DONTWAIT)
            if size < 0, errno == EWOULDBLOCK { return false }
            guard size > 0, bytes.count < 65536 else { throw URLError(.badServerResponse) }
            bytes.append(contentsOf: buffer.prefix(size))
            guard let boundary = bytes.range(of: Data("\r\n\r\n".utf8)) else { return false }
            header = String(decoding: bytes[..<boundary.lowerBound], as: UTF8.self).lowercased()
            body = bytes[boundary.upperBound...]
            let length = header.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length: ") }
            return body.count == (length.flatMap { Int($0.dropFirst("content-length: ".count)) } ?? 0)
        }
        let target = models ? "get /proxy/v1/models" : "post /proxy/v1/" + (format == .openAI ? "chat/completions" : "messages")
        #expect(header.hasPrefix(target + " http/1.1"))
        #expect(header.contains("authorization: bearer fake-test-key") == (format == .openAI))
        #expect(header.contains("x-api-key: fake-test-key") == (format == .anthropic))
        #expect(header.contains("anthropic-version: 2023-06-01") == (format == .anthropic))
        if !models {
            #expect(header.contains("accept: text/event-stream"))
            #expect(header.contains("content-type: application/json"))
        }
        return body
    }

    func send(_ data: Data) throws {
        let count = data.withUnsafeBytes { Darwin.send(client, $0.baseAddress, $0.count, 0) }
        try #require(count == data.count)
    }

    func send(_ text: String) throws { try send(Data(text.utf8)) }

    func finish() {
        close(client)
        client = -1
    }

    func expectDisconnect() async throws {
        try await wait("disconnect") {
            var byte: UInt8 = 0
            let count = recv(client, &byte, 1, MSG_DONTWAIT)
            return count == 0 || (count < 0 && errno == ECONNRESET)
        }
    }

    let streamHeaders = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
}

@MainActor @Test(arguments: ModelService.Format.allCases)
func loopbackModelDiscoveryAndTranslation(format: ModelService.Format) async throws {
    let server = try LocalModelServer()
    var draft = ModelService(name: "Test", format: format, baseURL: server.baseURL)
    let discovery = Task { try await server.engine(draft).models() }
    defer { discovery.cancel() }
    let body = try await server.readRequest(format, models: true)
    #expect(body.isEmpty)
    try server.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n" +
                    #"{"data":[{"id":"demo-2"},{"id":"demo-1"},{"id":"demo-1"}]}"#)
    server.finish()
    let names = try await discovery.value
    #expect(names == ["demo-1", "demo-2"])
    draft.model = try #require(names.first)
    draft.enabled = true

    // Save and reopen the settings in a unique domain. Inject only a synthetic
    // key at the network boundary instead of ever consulting the real Keychain.
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try TranslationPreferences(defaults: defaults).update(draft, key: nil)
    let preferences = TranslationPreferences(defaults: defaults)
    let service = try #require(preferences.options.services.first { $0.id == draft.id })
    let choice = try #require(preferences.choices.first { $0.id == draft.id })
    #expect(preferences.needsConsent(choice))
    preferences.approve(choice)
    #expect(!preferences.needsConsent(choice))
    let engine = server.engine(service)
    var chunks = [String]()
    let translation = Task { try await engine.translate(request) { chunks.append($0) } }
    defer { translation.cancel() }
    let payload = try await server.readRequest(format)
    let json = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
    #expect(json["model"] as? String == "demo-1")
    #expect(json["stream"] as? Bool == true)
    #expect((json["messages"] as? [[String: String]])?.last?["content"] == request.text)

    func event(_ text: String) -> String {
        let content = format == .openAI
            ? #"{"choices":[{"delta":{"content":"\#(text)"}}]}"#
            : #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(text)"}}"#
        return "data: " + content + "\r\n\r\n"
    }
    let first = Data(event("你").utf8)
    let split = try #require(first.range(of: Data("你".utf8))).lowerBound + 1
    try server.send(server.streamHeaders + ": heartbeat\r\n\r\n")
    try server.send(first.prefix(split))
    try await Task.sleep(for: .milliseconds(10))
    #expect(chunks.isEmpty)
    try server.send(first.suffix(from: split))
    try await server.wait("first streaming event") { chunks == ["你"] }
    let terminal = format == .openAI ? "[DONE]" : #"{"type":"message_stop"}"#
    try server.send(event("好") + "data: \(terminal)\r\n\r\n")
    try await translation.value
    #expect(chunks == ["你", "好"])
    try await server.expectDisconnect()
}

@MainActor @Test(arguments: ModelService.Format.allCases)
func loopbackModelDiscoveryStopsAtRedirects(format: ModelService.Format) async throws {
    let server = try LocalModelServer()
    let service = ModelService(name: "Test", format: format, baseURL: server.baseURL)
    let discovery = Task { try await server.engine(service).models() }
    defer { discovery.cancel() }
    _ = try await server.readRequest(format, models: true)
    try server.send("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(server.baseURL)other\r\nConnection: close\r\n\r\n")
    server.finish()
    await #expect(throws: TranslationFailure.http(307)) { try await discovery.value }
}

@MainActor @Test func loopbackRejectsFailedOrTruncatedTranslation() async throws {
    let server = try LocalModelServer()
    let service = ModelService(name: "Test", format: .openAI, baseURL: server.baseURL, model: "demo")
    let engine = server.engine(service)
    let partial = "data: {\"choices\":[{\"delta\":{\"content\":\"early\"}}]}\n\n"
    let cases: [(String, TranslationFailure)] = [
        ("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n", .http(401)),
        ("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(server.baseURL)other\r\nConnection: close\r\n\r\n", .http(307)),
        (server.streamHeaders + partial, .interrupted),
        (server.streamHeaders + partial + "data: {\"error\":{}}\n\n", .invalidResponse)
    ]
    for (response, failure) in cases {
        let translation = Task { try await engine.translate(request) { _ in } }
        defer { translation.cancel() }
        _ = try await server.readRequest(.openAI)
        try server.send(response)
        server.finish()
        await #expect(throws: failure) { try await translation.value }
    }
}

@MainActor @Test func loopbackCancelDisconnectsWhileWaitingForNextEvent() async throws {
    let server = try LocalModelServer()
    let service = ModelService(name: "Test", format: .openAI, baseURL: server.baseURL, model: "demo")
    let engine = server.engine(service)
    var received = ""
    let task = Task { try await engine.translate(request) { received += $0 } }
    defer { task.cancel() }
    _ = try await server.readRequest(.openAI)
    try server.send(server.streamHeaders + "data: {\"choices\":[{\"delta\":{\"content\":\"early\"}}]}\n\n")
    try await server.wait("first streaming event") { received == "early" }
    task.cancel()
    try await server.expectDisconnect()
    do {
        try await task.value
        Issue.record("A cancelled request must not report success")
    } catch is CancellationError {
        // AsyncBytes can surface cancellation as either a task or a transport error.
    } catch let error as URLError {
        #expect(error.code == .cancelled)
    }
    #expect(received == "early")
}
