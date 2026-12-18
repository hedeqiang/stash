import Foundation
import ImageIO
import Testing
@testable import Stash

@Test func previewURLPolicyAllowsOnlyUncredentialedHTTPSDomains() throws {
    for raw in ["https://example.org", "https://www.example.org:443/page?a=1#ref", "https://例子.中国/页面"] {
        let url = try #require(URL(string: raw))
        #expect(LinkMetadataLoader.canLoad(url))
    }
    for raw in ["http://example.org", "file:///tmp/page", "https://u:p@example.org", "https://@example.org",
                "https://localhost", "https://example.localhost", "https://printer.local", "https://router.lan",
                "https://office.internal", "https://home.arpa", "https://server", "https://10.1.2.3",
                "https://127.1", "https://[::1]", "https://2130706433", "https://0x7f.0x01",
                "https://abc..org", "https://%61bc.org", "https://example.org:8080", "https://example.org:",
                "https://example.org:9999999999999999999999", "https://example.org/" + String(repeating: "a", count: 8200)] {
        let url = try #require(URL(string: raw))
        #expect(!LinkMetadataLoader.canLoad(url))
    }
}

/// Only synthetic responses. Handle all schemes so a regression cannot contact any real site.
private final class PreviewStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        #expect(url.fragment == nil)
        #expect(request.httpMethod == "GET")
        #expect(!request.httpShouldHandleCookies)
        for key in ["Authorization", "Cookie", "Referer"] { #expect(request.value(forHTTPHeaderField: key) == nil) }
        func send(_ data: Data, type: String = "text/html", status: Int = 200, headers: [String: String] = [:]) {
            var headers = headers
            headers["Content-Type"] = type
            headers["Set-Cookie"] = "mock=value; Path=/"
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        func redirect(_ to: String) { send(Data(), status: 302, headers: ["Location": to]) }
        switch url.path {
        case "/start":
            #expect(url.query == "id=1")
            redirect("/posts/entry")
        case "/posts/entry":
            send(Data("""
                <!doctype html><html><head><base href="../static/">
                <title>Fallback</title><meta charset="utf-8">
                <script>const junk = '<meta property="og:title" content="script">'</script>
                <!-- <meta name="description" content="comment"> -->
                <meta name="twitter:title" content="Twitter">
                <Meta content="  中文 &amp;   English &#x1F600; " property="og:title">
                <meta name="description" content="plain">
                <meta name="twitter:description" content="Two   lines&#10;of text &gt; one">
                <meta property="og:image" content="//cdn.example.org/cover.png">
                <link rel="shortcut icon" href="icon.png">
                </head><body>Not included</body></html>
                """.utf8))
        case "/cover.png":
            #expect(url.host == "cdn.example.org")
            redirect("/cover-final.png")
        case "/cover-final.png", "/static/icon.png", "/apple", "/preferred":
            send(Self.png(), type: "image/png")
        case "/legacy":
            let text = "<html><head><meta charset=gb18030><title>简体中文</title><meta name=description content='介绍'></head>"
            let encoding = CFStringConvertIANACharSetNameToEncoding("gb18030" as CFString)
            send(text.data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))!)
        case "/apple-pref", "/png-pref":
            let apple = url.path == "/apple-pref" ? "<link rel='apple-touch-icon' href='/apple'>" : ""
            let png = apple.isEmpty ? "/preferred" : "/unused"
            send(Data("""
                <title>Priority</title>\(apple)
                <link rel="icon" type="image/png" href="\(png)">
                <link rel="icon" href="/unused.ico">
                <link rel="icon" type="image/svg+xml" href="/unused.svg">
                """.utf8))
        case "/svg-only":
            send(Data("<title>SVG</title><link rel='icon' type='image/svg+xml' href='/unused.svg'>".utf8))
        case "/bad-icon":
            send(Data("<title>SVG</title><link rel='icon' href='/icon-content'>".utf8))
        case "/icon-content":
            send(Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), type: "image/svg+xml")
        case "/favicon.ico":
            #expect(url.host == "example.org")
            send(Self.ico(), type: "image/x-icon")
        case "/blocked": redirect("https://host.local/login")
        case "/downgrade": redirect("http://example.org/page")
        case "/loop": redirect("/loop")
        case "/bad-resources":
            send(Data("""
                <title>Keep me</title><meta property="og:image" content="https://192.168.0.1/image">
                <link rel="icon" href="/downgrade">
                """.utf8))
        case "/oversize":
            send(Data("""
                <title>Size limit</title><meta property="og:image" content="/large-pixels">
                <link rel="icon" href="/large-stream">
                """.utf8))
        case "/large-pixels": send(Self.png(width: 8193), type: "image/png")
        case "/large-stream": send(Self.png() + Data(count: 256 << 10), type: "image/png")
        case "/missing": send(Data(), status: 404)
        case "/not-html": send(Data("<title>wrong type</title>".utf8), type: "text/plain")
        case "/slow-cover":
            send(Data("<title>Instant</title><meta property='og:image' content='/stalled'>".utf8))
        case "/stalled":
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data([0x89]))
        case "/waiting": break
        default:
            Issue.record("Unexpected request to \(url)")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        }
    }

    private static func png(width: Int = 1600) -> Data {
        let context = CGContext(data: nil, width: width, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func ico() -> Data {
        let png = png(width: 32)
        var size = UInt32(png.count).littleEndian
        var directory = Data([0, 0, 1, 0, 1, 0, 32, 32, 0, 0, 1, 0, 32, 0])
        withUnsafeBytes(of: &size) { directory.append(contentsOf: $0) }
        return directory + Data([22, 0, 0, 0]) + png
    }

    static func load(_ path: String, timeout: Duration = .seconds(10)) async throws -> LinkMetadata {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewStub.self]
        let result = try await LinkMetadataLoader.load(URL(string: "https://example.org" + path)!,
                                                       configuration: configuration, timeout: timeout)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        return result
    }
}

@Test func previewLoadsMultilingualHeadAndDownsamplesImages() async throws {
    let result = try await PreviewStub.load("/start?id=1#private")
    #expect(result.title == "中文 & English 😀")
    #expect(result.summary == "Two lines of text > one")
    for (file, width) in [(result.image, 1024), (result.icon, 64)] {
        let data = try #require(file)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width)
    }
}

@Test func previewUsesPlainTitleLegacyChineseAndFavicon() async throws {
    let result = try await PreviewStub.load("/legacy")
    #expect(result.title == "简体中文")
    #expect(result.summary == "介绍")
    #expect(result.icon != nil)
    #expect(result.image == nil)
}

@Test func previewRejectsDisallowedRedirectsAndNonHTMLResponses() async {
    for path in ["/blocked", "/downgrade", "/loop", "/missing", "/not-html"] {
        await #expect(throws: URLError.self) { try await PreviewStub.load(path) }
    }
}

@Test func previewRejectsUnsafeAndOversizedImagesWhileKeepingText() async throws {
    let fallback = try #require(try await PreviewStub.load("/legacy").icon)
    #expect(try await PreviewStub.load("/bad-resources") == LinkMetadata(title: "Keep me", icon: fallback))
    #expect(try await PreviewStub.load("/oversize") == LinkMetadata(title: "Size limit", icon: fallback))
}

@Test func previewPrefersAppleThenPNGAndFallsBackToSameSiteICO() async throws {
    for path in ["/apple-pref", "/png-pref", "/svg-only", "/bad-icon"] {
        let result = try await PreviewStub.load(path)
        let data = try #require(result.icon)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == (result.title == "Priority" ? 64 : 32))
    }
}

@Test func previewCanCancelWhileAwaitingResponse() async throws {
    let load = Task { try await PreviewStub.load("/waiting") }
    try await Task.sleep(for: .milliseconds(50))
    load.cancel()
    do {
        _ = try await load.value
        Issue.record("Cancelled preview unexpectedly finished")
    } catch {
        #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
    }
}

@Test func previewTimeoutKeepsCompletedFieldsAndCancelsIncompleteStreams() async throws {
    let result = try await PreviewStub.load("/slow-cover", timeout: .milliseconds(500))
    #expect(result.title == "Instant")
    #expect(result.image == nil)
    #expect(result.icon != nil)
    await #expect(throws: URLError(.timedOut)) {
        try await PreviewStub.load("/waiting", timeout: .milliseconds(30))
    }
}
