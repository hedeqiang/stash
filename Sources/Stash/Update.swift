import AppKit
import CryptoKit
import Security
import SwiftUI

enum UpdateIssue: Error {
    case unavailable, invalidRelease, checksum, invalidApplication
}

/// Only a matching marker in the signed app bundle opts a build into preview discovery.
struct UpdateVersion: Comparable, Sendable {
    let text: String
    private let numbers: [Int]
    let beta: Int?

    init?(_ text: String) {
        let parts = text.components(separatedBy: "-beta.")
        guard parts.count <= 2, let numbers = try? UpdateRelease.numbers(parts[0]) else { return nil }
        if parts.count == 2 {
            guard let n = Int(parts[1]), n > 0, String(n) == parts[1] else { return nil }
            beta = n
        } else { beta = nil }
        self.text = text
        self.numbers = numbers
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers { return lhs.numbers.lexicographicallyPrecedes(rhs.numbers) }
        guard let beta = lhs.beta else { return false }
        return rhs.beta.map { beta < $0 } ?? true
    }

    static func preview(shortVersion: String, marker: String?) -> Self? {
        guard let marker else { return nil }
        let value = marker.hasSuffix("\n") ? String(marker.dropLast()) : marker
        guard value.hasPrefix(shortVersion + "-beta."), let version = Self(value), version.beta != nil else { return nil }
        return version
    }

    static let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    static let installedPreview: UpdateVersion? = {
        guard let shortVersion, let resources = Bundle.main.resourceURL else { return nil }
        let marker = try? String(contentsOf: resources.appendingPathComponent("PreviewVersion.txt"), encoding: .utf8)
        return preview(shortVersion: shortVersion, marker: marker)
    }()
    static var display: String { installedPreview?.text ?? shortVersion ?? "dev" }
}

struct UpdateRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let size: Int
    }
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]

    var version: String { String(tag_name.dropFirst()) }
    var name: String { "Stash-\(version).zip" }
    var page: URL { UpdateClient.releases.appendingPathComponent("tag/\(tag_name)") }

    func isNewer(than installed: String) throws -> Bool {
        guard !prerelease, !draft, tag_name.hasPrefix("v") else { throw UpdateIssue.invalidRelease }
        let current = try Self.numbers(installed)
        let latest = try Self.numbers(version)
        return current.lexicographicallyPrecedes(latest)
    }

    /// Stable downloads accept only published stable releases. Only the preview
    /// path accepts a prerelease, and only one whose tag is a strict beta version.
    func validate(preview: Bool) throws {
        if preview {
            guard !draft, prerelease, tag_name.hasPrefix("v"),
                  let version = UpdateVersion(version), version.beta != nil else { throw UpdateIssue.invalidRelease }
        } else {
            guard try isNewer(than: "0.0.0") else { throw UpdateIssue.invalidRelease }
        }
    }

    fileprivate static func numbers(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw UpdateIssue.invalidRelease }
        return try parts.map { part in
            guard let n = Int(part), n >= 0, String(n) == part else { throw UpdateIssue.invalidRelease }
            return n
        }
    }

    static func newest(afterPreview installed: UpdateVersion, in releases: [Self]) -> Self? {
        guard installed.beta != nil else { return nil }
        return releases.compactMap { release -> (UpdateVersion, Self)? in
            guard !release.draft, release.tag_name.hasPrefix("v"),
                  let version = UpdateVersion(release.version), installed < version,
                  release.prerelease == (version.beta != nil),
                  (try? release.size(of: release.name, maximum: 512 << 20)) != nil,
                  (try? release.size(of: "SHA256SUMS", maximum: 4096)) != nil else { return nil }
            return (version, release)
        }.max { $0.0 < $1.0 }?.1
    }

    func size(of name: String, maximum: Int) throws -> Int {
        let matches = assets.filter { $0.name == name }
        guard matches.count == 1, let size = matches.first?.size, size > 0, size <= maximum else {
            throw UpdateIssue.invalidRelease
        }
        return size
    }

    func verify(_ archive: URL, manifest: String) throws {
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        let checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard manifest.trimmingCharacters(in: .newlines) == checksum + "  " + name else { throw UpdateIssue.checksum }
    }
}

/// No account, persisted cookies, app activity or local history are used for update checks.
final class UpdateClient: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let releases = URL(string: "https://github.com/hedeqiang/stash/releases")!
    static let latest = URL(string: "https://api.github.com/repos/hedeqiang/stash/releases/latest")!
    static let recent = URL(string: "https://api.github.com/repos/hedeqiang/stash/releases?per_page=30")!

    /// One archive download in flight. Guarded by `lock`; delegate callbacks arrive on the session queue.
    private final class Transfer {
        let expected: Int64
        let progress: @Sendable (Int64, Int64) -> Void
        let continuation: CheckedContinuation<URL, Error>
        var file: URL?
        var failure: Error?
        var reported: Int64 = -1

        init(expected: Int64, progress: @escaping @Sendable (Int64, Int64) -> Void,
             continuation: CheckedContinuation<URL, Error>) {
            self.expected = expected
            self.progress = progress
            self.continuation = continuation
        }
    }
    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]

    static func allows(_ url: URL) -> Bool {
        let hosts = ["api.github.com", "github.com", "release-assets.githubusercontent.com",
                     "objects.githubusercontent.com", "github-releases.githubusercontent.com"]
        return url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil
            && hosts.contains(url.host ?? "")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.map(Self.allows) == true ? request : nil)
    }

    func session(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 45
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = asset(url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Asset requests carry the same minimal User-Agent as API requests and nothing else.
    private static func asset(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Stash", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func fetch(in session: URLSession) async throws -> UpdateRelease? {
        let (data, response) = try await session.data(for: request(latest))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 404 { return nil }
        guard status == 200 else { throw UpdateIssue.unavailable }
        return try JSONDecoder().decode(UpdateRelease.self, from: data)
    }

    static func discover(afterPreview installed: UpdateVersion, in session: URLSession) async throws -> UpdateRelease? {
        guard installed.beta != nil else { throw UpdateIssue.invalidRelease }
        let (data, response) = try await session.data(for: request(recent))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateIssue.unavailable }
        // A malformed entry must not prevent discovery of another usable release.
        struct Entry: Decodable {
            let release: UpdateRelease?
            init(from decoder: Decoder) throws { release = try? UpdateRelease(from: decoder) }
        }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        return UpdateRelease.newest(afterPreview: installed, in: entries.compactMap(\.release))
    }

    /// Download and checksum the release archive. `progress` receives bytes written and
    /// the size declared by the release, never more often than about every half percent.
    static func download(_ release: UpdateRelease, preview: Bool = false, in session: URLSession,
                         progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> URL {
        try release.validate(preview: preview)
        guard let client = session.delegate as? UpdateClient else { throw UpdateIssue.unavailable }
        let expected = try release.size(of: release.name, maximum: 512 << 20)
        let length = try release.size(of: "SHA256SUMS", maximum: 4096)
        let base = releases.appendingPathComponent("download/\(release.tag_name)")
        let (data, status) = try await session.data(for: asset(base.appendingPathComponent("SHA256SUMS")))
        guard (status as? HTTPURLResponse)?.statusCode == 200, data.count == length,
              let checksum = String(data: data, encoding: .utf8) else { throw UpdateIssue.invalidRelease }
        try Task.checkCancellation()
        let url = try await client.transfer(base.appendingPathComponent(release.name), expected: Int64(expected),
                                            in: session, progress: progress)
        do {
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == expected else {
                throw UpdateIssue.invalidRelease
            }
            try release.verify(url, manifest: checksum)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private func transfer(_ url: URL, expected: Int64, in session: URLSession,
                          progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> URL {
        let task = session.downloadTask(with: Self.asset(url))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    transfers[task.taskIdentifier] = Transfer(expected: expected, progress: progress, continuation: continuation)
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let transfer = lock.withLock({ transfers[downloadTask.taskIdentifier] }) else { return }
        guard totalBytesWritten <= transfer.expected else {
            // Never keep reading past the size the release declared.
            lock.withLock { transfer.failure = UpdateIssue.invalidRelease }
            downloadTask.cancel()
            return
        }
        let step = max(transfer.expected / 200, 1)
        let report = lock.withLock { () -> Bool in
            guard totalBytesWritten - transfer.reported >= step || totalBytesWritten == transfer.expected else { return false }
            transfer.reported = totalBytesWritten
            return true
        }
        if report { transfer.progress(totalBytesWritten, transfer.expected) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let transfer = lock.withLock({ transfers[downloadTask.taskIdentifier] }) else { return }
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateIssue.invalidRelease }
            // The system removes `location` when this method returns.
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("Stash-Download-\(UUID().uuidString).zip")
            try FileManager.default.moveItem(at: location, to: file)
            lock.withLock { transfer.file = file }
        } catch {
            lock.withLock { transfer.failure = error }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: task.taskIdentifier) }) else { return }
        let (file, failure) = lock.withLock { (transfer.file, transfer.failure) }
        if let file, error == nil, failure == nil {
            transfer.continuation.resume(returning: file)
        } else {
            if let file { try? FileManager.default.removeItem(at: file) }
            transfer.continuation.resume(throwing: failure ?? error ?? UpdateIssue.unavailable)
        }
    }
}

/// The trust anchor for a downloaded app. Both cases come from the running app's own signature.
enum UpdateTrust: Sendable, Equatable {
    /// Notarized Developer ID builds: the candidate must be signed by the same team.
    case developer(team: String)
    /// Self-signed previews: the candidate must be signed by the very same leaf certificate (SHA-1).
    case preview(leaf: String)

    var isPreview: Bool { if case .preview = self { true } else { false } }
}

enum UpdateInstaller {
    static let identifier = "com.hedeqiang.stash"

    /// Obtain the trust anchor from the running process, never from release metadata.
    private static func signingInformation() -> [String: Any]? {
        var code: SecCode?
        var installed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &installed) == errSecSuccess, let installed,
              SecCodeCopySigningInformation(installed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], info[kSecCodeInfoIdentifier as String] as? String == identifier
        else { return nil }
        return info
    }

    static func team() -> String? {
        signingInformation()?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// SHA-1 of the running app's leaf signing certificate. Ad hoc builds have none.
    static func leaf() -> String? {
        guard let certificates = signingInformation()?[kSecCodeInfoCertificates as String] as? [AnyObject],
              let first = certificates.first, CFGetTypeID(first) == SecCertificateGetTypeID() else { return nil }
        return fingerprint(first as! SecCertificate)
    }

    /// The certificate hash form that code requirements use: SHA-1 of the DER encoding.
    static func fingerprint(_ certificate: SecCertificate) -> String {
        let der = SecCertificateCopyData(certificate) as Data
        return Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    static func requirementText(_ trust: UpdateTrust) throws -> String {
        switch trust {
        case .developer(let team):
            guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
                throw UpdateIssue.invalidApplication
            }
            return """
            anchor apple generic and identifier "\(identifier)" and certificate leaf[subject.OU] = "\(team)"
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
            """
        case .preview(let leaf):
            guard leaf.range(of: #"^[0-9A-F]{40}$"#, options: .regularExpression) != nil else {
                throw UpdateIssue.invalidApplication
            }
            return #"identifier "\#(identifier)" and certificate leaf = H"\#(leaf)""#
        }
    }

    static func requirement(_ trust: UpdateTrust) throws -> SecRequirement {
        let expression = try requirementText(trust)
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateIssue.invalidApplication }
        return requirement
    }

    static func requirement(team: String) throws -> SecRequirement { try requirement(.developer(team: team)) }

    /// The candidate's sealed marker must name exactly the release being installed.
    static func previewMarker(_ marker: String?, shortVersion: String?, matches version: String) -> Bool {
        guard let shortVersion else { return false }
        return UpdateVersion.preview(shortVersion: shortVersion, marker: marker)?.text == version
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: path)
        command.arguments = arguments
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { throw UpdateIssue.invalidApplication }
    }

    static func prepare(archive: URL, version: String, team: String) throws -> URL {
        try prepare(archive: archive, version: version, trust: .developer(team: team))
    }

    static func prepare(archive: URL, version: String, trust: UpdateTrust) throws -> URL {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("Stash-Update-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            // BSD tar's default path protections reject parent traversal and links to outside the directory.
            try run("/usr/bin/tar", ["-xkf", archive.path, "--no-same-owner", "-C", folder.path, "Stash.app"])
            let candidate = folder.appendingPathComponent("Stash.app")
            try validate(candidate, version: version, trust: trust)
            return candidate
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    // Recheck the staged bundle after the user has had time to finish other work.
    static func validate(_ candidate: URL, version: String, trust: UpdateTrust) throws {
        guard try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw UpdateIssue.invalidApplication
        }
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let requirement = try requirement(trust)
        guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              let bundle = Bundle(url: candidate), bundle.bundleIdentifier == identifier
        else { throw UpdateIssue.invalidApplication }
        let shortVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        switch trust {
        case .developer:
            guard shortVersion == version else { throw UpdateIssue.invalidApplication }
            try run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])
        case .preview:
            // Previews are not notarized, so Gatekeeper assessment cannot pass. The pinned
            // leaf certificate and the sealed marker stand in for it.
            let marker = try? String(contentsOf: candidate.appendingPathComponent("Contents/Resources/PreviewVersion.txt"),
                                     encoding: .utf8)
            guard previewMarker(marker, shortVersion: shortVersion, matches: version) else {
                throw UpdateIssue.invalidApplication
            }
        }
    }

    /// Exchange two directories atomically. Cross-volume or read-only installs
    /// fail without removing either application, leaving a manual installation path.
    static func swap(_ first: URL, _ second: URL) -> Bool {
        renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0
    }
}

/// What a check found, decided only from release metadata and the running app's own signature.
enum UpdatePlan {
    case current(String)
    case noStable
    case install(UpdateRelease, UpdateTrust)
    /// A newer release exists but cannot be verified in the app. The text explains why.
    case manual(UpdateRelease, String)

    var release: UpdateRelease? {
        switch self {
        case .install(let release, _), .manual(let release, _): release
        case .current, .noStable: nil
        }
    }

    static func preview(installed: UpdateVersion, newest: UpdateRelease?, leaf: String?) -> Self {
        guard let newest else { return .current(installed.text) }
        guard newest.prerelease else {
            return .manual(newest, L("Stable releases are signed with Apple Developer ID, a different signer than this preview, so Stash can’t verify it in the app. Install it from the release page.",
                                     "正式版使用 Apple Developer ID 签名，与当前预览版的签名者不同，无法在应用内验证。请从发布页安装。"))
        }
        guard let leaf else {
            return .manual(newest, L("This build isn’t signed with a certificate, so Stash can’t verify the update in the app. Install it from the release page.",
                                     "当前构建没有签名证书，无法在应用内验证更新。请从发布页安装。"))
        }
        return .install(newest, .preview(leaf: leaf))
    }

    static func stable(installed: String, latest: UpdateRelease?, team: String?) throws -> Self {
        guard let latest else { return .noStable }
        guard try latest.isNewer(than: installed) else { return .current(installed) }
        guard let team else {
            return .manual(latest, L("This build lacks a signing team. Install the signed release manually.",
                                     "当前构建缺少签名团队信息，请手动安装签名版。"))
        }
        return .install(latest, .developer(team: team))
    }

    static func resolve(in session: URLSession) async throws -> Self {
        if let preview = UpdateVersion.installedPreview {
            let newest = try await UpdateClient.discover(afterPreview: preview, in: session)
            return Self.preview(installed: preview, newest: newest, leaf: UpdateInstaller.leaf())
        }
        let latest = try await UpdateClient.fetch(in: session)
        return try stable(installed: UpdateVersion.shortVersion ?? "", latest: latest, team: UpdateInstaller.team())
    }
}

/// Persisted update preferences. Nothing here leaves the Mac.
struct UpdateSettings {
    static let automaticKey = "updates.automatic"
    static let lastCheckedKey = "updates.lastChecked"
    static let skippedKey = "updates.skippedVersion"
    static let interval: TimeInterval = 24 * 60 * 60

    let defaults: UserDefaults

    var automatic: Bool {
        get { defaults.object(forKey: Self.automaticKey) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Self.automaticKey) }
    }

    var lastChecked: Date? {
        get {
            let value = defaults.double(forKey: Self.lastCheckedKey)
            return value > 0 ? Date(timeIntervalSince1970: value) : nil
        }
        nonmutating set { defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Self.lastCheckedKey) }
    }

    var skipped: String? {
        get { defaults.string(forKey: Self.skippedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.skippedKey) }
    }

    /// A clock that moved backwards makes the check due rather than postponing it indefinitely.
    static func isDue(lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        let elapsed = now.timeIntervalSince(lastChecked)
        return elapsed >= interval || elapsed < 0
    }

    func isDue(now: Date = .now) -> Bool { automatic && Self.isDue(lastChecked: lastChecked, now: now) }

    /// Automatic checks stay quiet about a skipped version. Manual checks always report it.
    func shouldAnnounce(_ plan: UpdatePlan) -> Bool {
        guard let release = plan.release else { return false }
        return release.version != skipped
    }
}

enum UpdateProgressText {
    /// Received and total sizes in decimal units, with the unit chosen by the total.
    static func amounts(_ received: Int64, of total: Int64) -> (received: String, total: String) {
        let total = max(total, 0)
        let received = min(max(received, 0), total)
        if total >= 1_000_000 {
            func mb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1_000_000) }
            return (mb(received), mb(total) + " MB")
        }
        func kb(_ bytes: Int64) -> String { String(Int((Double(bytes) / 1000).rounded())) }
        return (kb(received), kb(total) + " KB")
    }

    static func downloading(_ received: Int64, of total: Int64) -> String {
        let (done, size) = amounts(received, of: total)
        return L("Downloading \(done) of \(size)…", "正在下载 \(done) / \(size)…")
    }
}

/// The Settings row and both menus share the same task, even if Settings closes.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Phase {
        case idle, checking, current(String), noStable
        case available(UpdateRelease, UpdateTrust)
        case manual(UpdateRelease, String)
        case downloading(Int64, Int64), verifying
        case ready(UpdateRelease, UpdateTrust, URL), installing
        case failed(String, URL?), reveal(String, URL)

        var menuTitle: String? {
            switch self {
            case .available(let release, _), .manual(let release, _):
                L("Stash \(release.version) available", "发现新版本 \(release.version)")
            case .downloading: L("Downloading update…", "正在下载更新…")
            case .verifying: L("Verifying update…", "正在验证更新…")
            case .ready: L("Update ready to install", "更新已就绪")
            case .installing: L("Restarting Stash…", "正在重启 Stash…")
            case .reveal: L("Finish installing Stash", "完成 Stash 安装")
            default: nil
            }
        }
    }

    @Published private(set) var phase = Phase.idle
    private(set) var task: Task<Void, Never>?
    private var backgroundCheck = false
    private var timer: Timer?
    // Reject delayed callbacks from a cancelled transfer or superseded daily lookup.
    private var operationID: UUID?
    private let settings: UpdateSettings
    private let makeSession: () -> URLSession

    init(defaults: UserDefaults = .standard, makeSession: @escaping () -> URLSession = { UpdateClient().session() }) {
        settings = UpdateSettings(defaults: defaults)
        self.makeSession = makeSession
    }

    func scheduleAutomaticChecks() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(automatic: true) }
        }
        timer.tolerance = 600
        timer.fireDate = Date(timeIntervalSinceNow: 30)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func check(automatic: Bool = false) {
        guard task == nil else {
            // An explicit check can adopt an in-flight daily lookup without a second request.
            if !automatic && backgroundCheck {
                backgroundCheck = false
                phase = .checking
            }
            return
        }
        switch phase {
        case .ready, .installing, .reveal: return
        default: break
        }
        if automatic && !settings.isDue() { return }
        let id = UUID()
        operationID = id
        backgroundCheck = automatic
        if !automatic { phase = .checking }
        task = Task {
            let session = makeSession()
            defer {
                session.invalidateAndCancel()
                if operationID == id {
                    operationID = nil
                    task = nil
                    backgroundCheck = false
                }
            }
            do {
                let plan = try await UpdatePlan.resolve(in: session)
                try Task.checkCancellation()
                receive(plan, automatic: backgroundCheck)
            } catch {
                if operationID == id && !backgroundCheck {
                    phase = Task.isCancelled ? .idle : .failed(L("Could not check for updates.", "无法检查更新，请稍后重试。"), nil)
                }
            }
        }
    }

    func receive(_ plan: UpdatePlan, automatic: Bool) {
        settings.lastChecked = .now
        if automatic && (!settings.automatic || !settings.shouldAnnounce(plan)) {
            phase = .idle
            return
        }
        switch plan {
        case .current(let installed): phase = .current(installed)
        case .noStable: phase = .noStable
        case .manual(let release, let reason): phase = .manual(release, reason)
        case .install(let release, let trust): phase = .available(release, trust)
        }
    }

    func dismiss(skip: Bool) {
        switch phase {
        case .available(let release, _), .manual(let release, _):
            if skip { settings.skipped = release.version }
            if backgroundCheck { task?.cancel() }
            phase = .idle
        default: break
        }
    }

    func cancel() {
        switch phase {
        case .checking, .downloading, .verifying: task?.cancel()
        case .ready(_, _, let candidate):
            try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
            phase = .idle
        default: break
        }
    }

    func download() {
        guard case .available(let release, let trust) = phase else { return }
        if backgroundCheck {
            task?.cancel()
            backgroundCheck = false
        } else if task != nil { return }
        let id = UUID()
        operationID = id
        phase = .downloading(0, 0)
        task = Task {
            let session = makeSession()
            defer {
                session.invalidateAndCancel()
                task = nil
                operationID = nil
            }
            do {
                let archive = try await UpdateClient.download(release, preview: trust.isPreview, in: session) { [self] done, total in
                    Task { @MainActor in
                        guard self.operationID == id, case .downloading(let previous, _) = self.phase,
                              done >= previous, total > 0 else { return }
                        self.phase = .downloading(min(done, total), total)
                    }
                }
                defer { try? FileManager.default.removeItem(at: archive) }
                try Task.checkCancellation()
                phase = .verifying
                let candidate = try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.prepare(archive: archive, version: release.version, trust: trust)
                }.value
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
                    throw CancellationError()
                }
                settings.skipped = nil
                phase = .ready(release, trust, candidate)
            } catch {
                phase = Task.isCancelled ? .available(release, trust)
                    : .failed(L("Download or verification failed. Your installation is unchanged.",
                                "下载或验证失败，已保留当前版本。"), release.page)
            }
        }
    }

    func install() {
        guard task == nil, case .ready(let release, let trust, let candidate) = phase else { return }
        phase = .installing
        task = Task {
            defer { task = nil }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.validate(candidate, version: release.version, trust: trust)
                }.value
            } catch {
                try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
                phase = .failed(L("Update verification failed. Download it again.", "更新验证失败，请重新下载。"), release.page)
                return
            }
            // Never replace the running copy while a recording or unsaved edit prevents quitting.
            guard let app = NSApp.delegate as? App, app.canEndSession(forUpdate: true) else {
                phase = .ready(release, trust, candidate)
                return
            }
            await restart(with: candidate)
        }
    }

    private func restart(with candidate: URL) async {
        let current = Bundle.main.bundleURL
        let manual = Phase.reveal(L("Quit Stash and drag the verified app into Applications.",
                                    "请退出 Stash，将已验证的应用拖到“应用程序”中。"), candidate)
        guard current.lastPathComponent == "Stash.app",
              (try? current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              UpdateInstaller.swap(current, candidate) else {
            phase = manual
            return
        }
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        do {
            let new = try await NSWorkspace.shared.openApplication(at: current, configuration: options)
            guard new.processIdentifier != ProcessInfo.processInfo.processIdentifier else { throw UpdateIssue.invalidApplication }
            try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
            NSApp.terminate(nil)
        } catch {
            if UpdateInstaller.swap(current, candidate) {
                phase = manual
            } else {
                phase = .reveal(L("Restart failed. Show the previous copy in Finder.", "无法重启，请在访达中查看保留的原版本。"), candidate)
            }
        }
    }
}

struct UpdateSettingsRows: View {
    @AppStorage(UpdateSettings.automaticKey) private var automatic = true
    @AppStorage(UpdateSettings.lastCheckedKey) private var lastChecked = 0.0
    @ObservedObject var updater: Updater = .shared

    var body: some View {
        Toggle(L("Check for updates automatically", "自动检查更新"), isOn: $automatic)
            .onChange(of: automatic) { _, enabled in if enabled { updater.check(automatic: true) } }
        UpdateRow(phase: updater.phase, updater: updater, lastChecked: lastChecked)
    }
}

struct UpdateRow: View {
    let phase: Updater.Phase
    let updater: Updater
    var lastChecked = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            switch phase {
            case .idle:
                Text(L("Last checked", "上次检查"))
                Spacer()
                Text(lastChecked > 0 ? Date(timeIntervalSince1970: lastChecked).interfaceString(.init(date: .abbreviated, time: .shortened))
                                     : L("Never", "从未检查")).foregroundStyle(Ink.muted)
                check
            case .checking:
                busy(L("Checking for updates…", "正在检查更新…"))
                cancel
            case .current(let installed):
                Text(L("Stash \(installed) is up to date.", "Stash \(installed) 已是最新版本"))
                Spacer()
                check
            case .noStable:
                Text(L("No stable release available.", "目前还没有稳定版"))
                Spacer()
                check
            case .available(let release, _):
                Text(L("Stash \(release.version) available", "发现新版本 \(release.version)"))
                Spacer()
                options
                Button(L("Download update", "下载更新")) { updater.download() }.buttonStyle(Primary(height: 30))
            case .manual(let release, let reason):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Stash \(release.version)")
                    Text(reason).font(Ink.detailFont).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                options
                releasePage(release.page)
            case .downloading(let done, let total):
                let fraction = total > 0 ? Double(done) / Double(total) : 0
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(total > 0 ? UpdateProgressText.downloading(done, of: total) : L("Downloading…", "正在下载…"))
                        Spacer()
                        Text(fraction, format: .percent.precision(.fractionLength(0))).foregroundStyle(Ink.muted)
                    }.monospacedDigit()
                    Capsule().fill(Ink.line)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Ink.accent)
                                .scaleEffect(x: fraction, y: 1, anchor: .leading)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: fraction)
                        }
                        .frame(height: 5).accessibilityHidden(true)
                }.accessibilityElement(children: .combine)
                cancel
            case .verifying:
                busy(L("Verifying update…", "正在验证更新…"))
                cancel
            case .ready(let release, _, _):
                Label(L("Stash \(release.version) verified", "Stash \(release.version) 已验证"), systemImage: "checkmark.circle")
                Spacer()
                Button(L("Discard", "移除下载")) { updater.cancel() }.fixedSize()
                Button(L("Install and restart", "安装并重启")) { updater.install() }.buttonStyle(Primary(height: 30))
            case .installing:
                busy(L("Installing and restarting…", "正在安装并重启…"))
            case .failed(let message, let url):
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let url { releasePage(url) }
                Button(L("Retry", "重试")) { updater.check() }
            case .reveal(let message, let url):
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L("Show in Finder", "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    private var check: some View {
        Button(L("Check now", "立即检查")) { updater.check() }
    }

    private var cancel: some View {
        Button(L("Cancel", "取消")) { updater.cancel() }
    }

    private var options: some View {
        Menu {
            Button(L("Later", "稍后提醒")) { updater.dismiss(skip: false) }
            Button(L("Skip this version", "跳过此版本")) { updater.dismiss(skip: true) }
        } label: {
            Label(L("Update options", "更新选项"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    private func releasePage(_ url: URL) -> some View {
        Button(L("Open release page", "打开发布页")) { NSWorkspace.shared.open(url) }
    }

    @ViewBuilder private func busy(_ message: String) -> some View {
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text(message)
        Spacer()
    }
}
