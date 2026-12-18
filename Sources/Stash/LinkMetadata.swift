import Foundation
import ImageIO

struct LinkMetadata: Sendable, Equatable {
    var title: String?
    var summary: String?
    var image: Data?
    var icon: Data?
}

/// Only the opt-in UI initiates a load. Checking eligibility never touches the network.
enum LinkMetadataLoader {
    static func canLoad(_ url: URL) -> Bool {
        let raw = url.absoluteString
        guard raw.utf8.count <= 8192, raw.lowercased().hasPrefix("https://"),
              url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              host.utf8.count <= 253 else { return false }
        // Require an unambiguous authority. This rejects escaped hosts and empty or overflowing ports.
        let authority = raw.dropFirst(8).prefix { !"/?#".contains($0) }.lowercased()
        guard authority == host || authority == host + ":443" else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count > 1, let suffix = labels.last, suffix.count > 1,
              suffix.hasPrefix("xn--") || suffix.allSatisfy({ $0.isLetter }),
              !["localhost", "local", "localdomain", "lan", "home", "internal", "intranet",
                "corp", "arpa", "onion", "test", "invalid", "example"].contains(suffix) else { return false }
        // A DNS name with a non-numeric suffix excludes literal IP addresses (including legacy IPv4).
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    static func load(_ url: URL) async throws -> LinkMetadata {
        try await load(url, configuration: .ephemeral)
    }

    static func load(_ url: URL, configuration: URLSessionConfiguration,
                     timeout: Duration = .seconds(10)) async throws -> LinkMetadata {
        try Task.checkCancellation()
        guard canLoad(url) else { throw URLError(.unsupportedURL) }
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration, delegate: PreviewDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        enum Event: Sendable {
            case page(PreviewHead), image(Data?), icon(Data?), timeout
        }
        return try await withThrowingTaskGroup(of: Event.self) { group in
            group.addTask {
                let (data, response) = try await fetch(url, .page, in: session)
                try Task.checkCancellation()
                return .page(try PreviewHead(data: data, response: response))
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return .timeout
            }
            defer { group.cancelAll() }
            guard case let .page(head) = try await group.next() else { throw URLError(.timedOut) }
            try Task.checkCancellation()
            var result = LinkMetadata(title: head.title, summary: head.summary)
            group.addTask { .image(await thumbnail(head.image, .image, in: session)) }
            group.addTask { .icon(await favicon(head, in: session)) }
            // Do not discard completed fields just because one optional image is slow.
            for _ in 0..<2 {
                let event = try await group.next()
                try Task.checkCancellation()
                switch event {
                case .image(let data): result.image = data
                case .icon(let data): result.icon = data
                default: return result
                }
            }
            return result
        }
    }

    private enum Resource {
        case page, image, icon
        var limit: Int {
            switch self {
            case .page: return 384 << 10
            case .image: return 3 << 20
            case .icon: return 256 << 10
            }
        }
    }

    private static func fetch(_ url: URL, _ resource: Resource, in session: URLSession) async throws
        -> (Data, HTTPURLResponse) {
        var next = url
        for hop in 0...3 {
            try Task.checkCancellation()
            guard canLoad(next), var parts = URLComponents(url: next, resolvingAgainstBaseURL: true) else {
                throw URLError(.unsupportedURL)
            }
            parts.fragment = nil
            guard let target = parts.url, canLoad(target) else { throw URLError(.unsupportedURL) }
            var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpShouldHandleCookies = false
            request.setValue("Stash", forHTTPHeaderField: "User-Agent")
            request.setValue(resource == .page ? "text/html, application/xhtml+xml" : "image/*",
                             forHTTPHeaderField: "Accept")
            let (stream, response) = try await session.bytes(for: request)
            defer { stream.task.cancel() }
            guard let http = response as? HTTPURLResponse, http.url == target else { throw URLError(.badServerResponse) }
            if [301, 302, 303, 307, 308].contains(http.statusCode) {
                guard hop < 3, let location = http.value(forHTTPHeaderField: "Location"),
                      let destination = URL(string: location, relativeTo: target)?.absoluteURL else {
                    throw URLError(.httpTooManyRedirects)
                }
                next = destination
                continue
            }
            guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
            if resource == .page {
                guard ["text/html", "application/xhtml+xml"].contains(http.mimeType ?? "") else {
                    throw URLError(.cannotDecodeContentData)
                }
            } else if http.mimeType == "image/svg+xml" {
                throw URLError(.cannotDecodeContentData)
            } else if http.expectedContentLength > resource.limit {
                throw URLError(.dataLengthExceedsMaximum)
            }
            // Count actual bytes after decompression. A large HTML body can be discarded after the head.
            var data = Data()
            for try await byte in stream {
                if data.count % 8192 == 0 { try Task.checkCancellation() }
                guard data.count < resource.limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
                if resource == .page && data.count == resource.limit { break }
            }
            return (data, http)
        }
        throw URLError(.httpTooManyRedirects)
    }

    private static func favicon(_ head: PreviewHead, in session: URLSession) async -> Data? {
        if let icon = head.icon, icon != head.fallbackIcon,
           let image = await thumbnail(icon, .icon, in: session) { return image }
        return await thumbnail(head.fallbackIcon, .icon, in: session)
    }

    private static func thumbnail(_ url: URL?, _ resource: Resource, in session: URLSession) async -> Data? {
        guard let url, let (data, _) = try? await fetch(url, resource, in: session), !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp",
               "public.heic", "public.avif", "com.microsoft.ico"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_000_000 else { return nil }
        // Render only frame zero. Re-encode the thumbnail so the cache never holds the original file.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: resource == .icon ? 64 : 1024
        ]
        let png = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? png as Data : nil
    }
}

/// Never let URLSession issue a redirect automatically or offer credentials to a site.
private final class PreviewDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

private struct PreviewHead {
    let title: String?
    let summary: String?
    let image: URL?
    let icon: URL?
    let fallbackIcon: URL?

    init(data: Data, response: HTTPURLResponse) throws {
        let html = Self.decode(data, charset: response.textEncodingName)
        guard let page = response.url, html.range(of: "<!entity", options: .caseInsensitive) == nil else {
            throw URLError(.cannotDecodeContentData)
        }
        // Foundation's HTML tidy parser decodes entities without a web view, scripts or subresource loads.
        let document = try XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let nodes = document.rootElement()?.elements(forName: "head").first?.children ?? []
        var fields = [String: String]()
        var base = page
        var appleIcon: String?
        var pngIcon: String?
        var ordinaryIcon: String?
        for case let element as XMLElement in nodes {
            func attr(_ name: String) -> String? {
                element.attribute(forName: name)?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            switch element.name {
            case "base":
                if let href = attr("href"), let url = URL(string: href, relativeTo: page)?.absoluteURL { base = url }
            case "title":
                fields["title"] = element.stringValue
            case "meta":
                guard let key = (attr("property") ?? attr("name"))?.lowercased(),
                      let value = attr("content"), !value.isEmpty, fields[key] == nil else { continue }
                fields[key] = value
            case "link":
                guard let rel = attr("rel"), let href = attr("href"), !href.isEmpty else { continue }
                let tokens = rel.lowercased().split(whereSeparator: \.isWhitespace)
                if tokens.contains("apple-touch-icon") || tokens.contains("apple-touch-icon-precomposed") {
                    appleIcon = href
                } else if tokens.contains("icon") {
                    let type = attr("type")?.lowercased()
                    let ext = URL(string: href)?.pathExtension.lowercased()
                    if type == "image/png" || ext == "png" {
                        pngIcon = href
                    } else if type != "image/svg+xml" && ext != "svg" {
                        ordinaryIcon = href
                    }
                }
            default: break
            }
        }
        func resolve(_ path: String?) -> URL? {
            guard let path, let url = URL(string: path, relativeTo: base)?.absoluteURL,
                  LinkMetadataLoader.canLoad(url) else { return nil }
            return url
        }
        title = Self.clean(fields["og:title"] ?? fields["twitter:title"] ?? fields["title"], limit: 160)
        summary = Self.clean(fields["og:description"] ?? fields["twitter:description"] ?? fields["description"], limit: 400)
        image = ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"]
            .lazy.compactMap { resolve(fields[$0]) }.first
        icon = resolve(appleIcon) ?? resolve(pngIcon) ?? resolve(ordinaryIcon)
        fallbackIcon = URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL
    }

    private static func clean(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let value = text.unicodeScalars.prefix(limit * 4).map { scalar in
            scalar.properties.isWhitespace || scalar.properties.isBidiControl || scalar.value < 32 ? " " : String(scalar)
        }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return value.isEmpty ? nil : String(value.prefix(limit))
    }

    private static func decode(_ data: Data, charset: String?) -> String {
        let prefix = String(decoding: data.prefix(4096), as: UTF8.self)
        let hint = prefix.firstMatch(of: #/<meta\b[^>]*?\bcharset\s*=\s*["']?([a-zA-Z0-9_-]+)/#.ignoresCase())?.1
        if let name = charset ?? hint.map(String.init) {
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if encoding != kCFStringEncodingInvalidId, encoding != CFStringBuiltInEncodings.UTF8.rawValue {
                let value = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
                if let result = String(data: data, encoding: value) { return result }
            }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
