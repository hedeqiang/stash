import Foundation
import Testing
@testable import Stash

@MainActor
@Test func diagnosticsOptInAndRevocation() throws {
    let domain = "Stash.DiagnosticTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = Diagnostics(defaults: defaults, subscribe: false)
    #expect(!store.enabled)
    store.count(.capture)
    #expect(store.totals == DiagnosticTotals())
    #expect(defaults.persistentDomain(forName: domain)?.isEmpty != false)
    store.setEnabled(true)
    for event: Diagnostics.Event in [.launch, .capture, .recording, .translation, .paste, .capture] {
        store.count(event)
    }
    let expected = DiagnosticTotals(launches: 1, captures: 2, recordings: 1, translations: 1, pastes: 1)
    let restarted = Diagnostics(defaults: defaults, subscribe: false)
    #expect(restarted.totals == expected)
    #expect(restarted.enabled)
    restarted.setEnabled(false)
    restarted.count(.paste)
    #expect(restarted.totals == DiagnosticTotals())
    let saved = defaults.persistentDomain(forName: domain) ?? [:]
    #expect(Set(saved.keys) == ["diagnostics.enabled"])
}

@MainActor
@Test func crashSummariesSkipHistoricalDuplicateAndLateDelivery() throws {
    let domain = "Stash.DiagnosticTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let store = Diagnostics(defaults: defaults, subscribe: false)
    let past = Date().addingTimeInterval(-86400)
    store.setEnabled(true)
    let start = Date().addingTimeInterval(10)
    let end = start.addingTimeInterval(60)
    store.addCrashes(3, from: past, to: start)
    #expect(store.totals.crashes == 0)
    store.addCrashes(2, from: start, to: end)
    store.addCrashes(2, from: start, to: end)
    #expect(store.totals.crashes == 2)
    let restarted = Diagnostics(defaults: defaults, subscribe: false)
    restarted.addCrashes(2, from: start, to: end)
    #expect(restarted.totals.crashes == 2)
    restarted.clear()
    #expect(restarted.totals == DiagnosticTotals())
    restarted.setEnabled(false)
    restarted.addCrashes(4, from: start, to: end)
    #expect(restarted.totals == DiagnosticTotals())
}

@Test func reportContainsOnlyCounts() throws {
    let data = try DiagnosticTotals(launches: 2, translations: 9, crashes: 1).data()
    let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
    #expect(fields == ["launches": 2, "translations": 9, "captures": 0, "pastes": 0, "recordings": 0, "crashes": 1])
    #expect(try JSONDecoder().decode(DiagnosticTotals.self, from: data).data() == data)
}

@Test func diagnosticEndpointRequiresUncredentialedHTTPS() {
    for url in ["", "http://localhost", "https://", "https://user:pass@example.invalid",
                "https://example.invalid?q=token", "https://example.invalid#fragment",
                "https://example.invalid:99999/path", "file:///tmp/report.json"] {
        #expect(DiagnosticDelivery.destination(url) == nil)
    }
    #expect(DiagnosticDelivery.destination("https://example.invalid/reports") != nil)
}

private final class DiagnosticStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Stash")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        #expect(body == (try? DiagnosticTotals(captures: 3).data()))
        let response = HTTPURLResponse(url: url, statusCode: url.lastPathComponent == "ok" ? 204 : 403,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func sendsOnlyTheReviewedCountersToMockEndpoint() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [DiagnosticStub.self]
    let report = DiagnosticTotals(captures: 3)
    let url = try #require(DiagnosticDelivery.destination("https://example.invalid"))
    try await DiagnosticDelivery.send(report, to: url.appendingPathComponent("ok"), configuration: configuration)
    await #expect(throws: URLError.self) {
        try await DiagnosticDelivery.send(report, to: url.appendingPathComponent("denied"), configuration: configuration)
    }
}
