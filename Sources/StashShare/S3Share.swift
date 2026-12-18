import CryptoKit
import Darwin
import Foundation

func shareText(_ en: String, _ zh: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}

enum ShareFailure: LocalizedError, Equatable {
    case invalidDestination, invalidKeys, keychain, invalidFile, changedFile, expired, transfer
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidDestination:
            shareText("Check the HTTPS origin, bucket name, region and optional Worker origin. Use origins without paths or queries.",
                      "请检查 HTTPS 地址、桶名、区域和可选 Worker 地址。地址中请勿填写路径或查询参数。")
        case .invalidKeys: shareText("Enter both access and secret keys.", "请填写访问密钥和私有密钥。")
        case .keychain: shareText("Keychain is unavailable. Check your credentials.", "无法访问钥匙串，请检查凭据。")
        case .invalidFile: shareText("Choose an exported image or recording.", "请选择已导出的图像或录屏。")
        case .changedFile: shareText("The file changed. Review it and try sharing again.", "文件已更改。请确认内容后重新分享。")
        case .expired: shareText("The link expired during upload. Try a longer duration.", "链接在上传期间过期，请选择更长时限。")
        case .transfer: shareText("Upload failed. Check your connection.", "上传失败，请检查网络连接。")
        case let .http(status):
            shareText("Storage returned HTTP \(status). Check the region, credentials, clock and bucket permissions.",
                      "存储服务返回 HTTP \(status)。请检查区域、凭据、系统时间和存储桶权限。")
        }
    }
}

struct ShareConfiguration: Codable, Equatable {
    var enabled = false
    var endpoint = ""
    var bucket = ""
    var region = "auto"
    var worker = ""

    var account: String { [endpoint, bucket, region].joined(separator: "|") }

    func validate() throws {
        _ = try origin(endpoint)
        if !worker.isEmpty { _ = try origin(worker) }
        guard bucket.range(of: #"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z"#, options: .regularExpression) != nil,
              !bucket.contains(".."),
              region.range(of: #"^[a-z0-9-]{1,64}\z"#, options: .regularExpression) != nil
        else { throw ShareFailure.invalidDestination }
    }

    func origin(_ value: String) throws -> URL {
        guard value.range(of: #"^https://[a-z0-9.-]+(:[0-9]{1,5})?/?\z"#, options: .regularExpression) != nil,
              var parts = URLComponents(string: value), let host = parts.host, !host.isEmpty,
              (1...65535).contains(parts.port ?? 443) else { throw ShareFailure.invalidDestination }
        if parts.port == 443 { parts.port = nil }
        guard let url = parts.url else { throw ShareFailure.invalidDestination }
        return url
    }
}

struct StorageKeys: Codable {
    let access: String
    let secret: String

    func validate() throws {
        guard !access.isEmpty, !secret.isEmpty, access.utf8.allSatisfy({ (33...126).contains($0) }),
              secret.utf8.allSatisfy({ (33...126).contains($0) }) else { throw ShareFailure.invalidKeys }
    }
}

struct S3Signer {
    let keys: StorageKeys
    let region: String

    /// Signature V4 query authentication. Only generated, unreserved object keys are
    /// passed here. Sorting and percent encoding happen before the signature is added.
    func sign(_ url: URL, method: String, date: Date, duration: Int) throws -> URL {
        try keys.validate()
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = url.host, url.query == nil, 1...604800 ~= duration else {
            throw ShareFailure.invalidDestination
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let instant = formatter.string(from: date)
        let day = String(instant.prefix(8))
        let scope = day + "/" + region + "/s3/aws4_request"
        let credential = (keys.access + "/" + scope).utf8.map { byte in
            switch byte {
            case 48...57, 65...90, 97...122, 45, 46, 95, 126: String(UnicodeScalar(byte))
            default: String(format: "%%%02X", byte)
            }
        }.joined()
        let query = [
            "X-Amz-Algorithm=AWS4-HMAC-SHA256",
            "X-Amz-Credential=" + credential,
            "X-Amz-Date=" + instant,
            "X-Amz-Expires=\(duration)",
            "X-Amz-SignedHeaders=host"
        ].joined(separator: "&")
        let authority = host + (url.port.map { ":\($0)" } ?? "")
        let canonical = [method, components.percentEncodedPath, query, "host:\(authority)\n", "host", "UNSIGNED-PAYLOAD"]
            .joined(separator: "\n")
        let hash = SHA256.hash(data: Data(canonical.utf8))
        let message = ["AWS4-HMAC-SHA256", instant, scope, hex(hash)].joined(separator: "\n")
        var key = SymmetricKey(data: Data(("AWS4" + keys.secret).utf8))
        for string in [day, region, "s3", "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(string.utf8), using: key)))
        }
        let signature = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        components.percentEncodedQuery = query + "&X-Amz-Signature=" + hex(signature)
        guard let result = components.url else { throw ShareFailure.invalidDestination }
        return result
    }

    private func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Remember the identity shown in the confirmation prompt. A later edit,
/// replacement or symlink must never silently change what gets uploaded.
struct ShareFile: Equatable {
    let url: URL
    let bytes: Int64
    private let device: dev_t
    private let inode: ino_t
    private let modified: Int
    private let nanoseconds: Int

    init(_ url: URL) throws {
        var info = stat()
        guard url.isFileURL, S3Share.formats[url.pathExtension.lowercased()] != nil,
              lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0 else { throw ShareFailure.invalidFile }
        self.url = url
        bytes = info.st_size
        device = info.st_dev
        inode = info.st_ino
        modified = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    func snapshot(at destination: URL) throws {
        guard try ShareFile(url) == self else { throw ShareFailure.changedFile }
        try FileManager.default.copyItem(at: url, to: destination)
        guard try ShareFile(url) == self, try ShareFile(destination).bytes == bytes else {
            throw ShareFailure.changedFile
        }
    }
}

struct S3Share {
    static let formats = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "heic": "image/heic",
        "webp": "image/webp", "gif": "image/gif", "mp4": "video/mp4", "mov": "video/quicktime"
    ]
    let upload: URLRequest
    let download: URL
    let expires: Date
    let uploadDeadline: Date

    init(configuration: ShareConfiguration, keys: StorageKeys, extension ext: String,
         duration: Int, now: Date = Date()) throws {
        try configuration.validate()
        guard configuration.enabled else { throw ShareFailure.invalidDestination }
        guard let contentType = Self.formats[ext] else { throw ShareFailure.invalidFile }
        guard 1...604800 ~= duration else { throw ShareFailure.expired }
        expires = now.addingTimeInterval(Double(duration))
        uploadDeadline = now.addingTimeInterval(Double(min(900, duration)))
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let name = "\(Int(expires.timeIntervalSince1970))-\(token).\(ext)"
        let object = try configuration.origin(configuration.endpoint)
            .appendingPathComponent(configuration.bucket).appendingPathComponent("stash").appendingPathComponent(name)
        let signer = S3Signer(keys: keys, region: configuration.region)
        var request = URLRequest(url: try signer.sign(object, method: "PUT", date: now, duration: min(900, duration)))
        request.httpMethod = "PUT"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("private, no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("attachment", forHTTPHeaderField: "Content-Disposition")
        upload = request
        if configuration.worker.isEmpty {
            download = try signer.sign(object, method: "GET", date: now, duration: duration)
        } else {
            download = try configuration.origin(configuration.worker).appendingPathComponent(name)
        }
    }

    func send(file: ShareFile, configuration: URLSessionConfiguration = .ephemeral) async throws -> URL {
        try Task.checkCancellation()
        guard Date() < uploadDeadline else { throw ShareFailure.expired }
        guard file.url.pathExtension.lowercased() == upload.url?.pathExtension else { throw ShareFailure.invalidFile }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let snapshot = folder.appendingPathComponent("Stash").appendingPathExtension(file.url.pathExtension)
        try file.snapshot(at: snapshot)
        try Task.checkCancellation()
        guard Date() < uploadDeadline else { throw ShareFailure.expired }
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: PreventRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.upload(for: upload, fromFile: snapshot)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ShareFailure.transfer }
        guard 200..<300 ~= http.statusCode else { throw ShareFailure.http(http.statusCode) }
        guard Date() < expires else { throw ShareFailure.expired }
        return download
    }
}

private final class PreventRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
