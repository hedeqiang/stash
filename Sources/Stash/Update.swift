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
            return candidate
        } catch {
            try? files.removeItem(at: folder)
            throw error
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

@MainActor
final class UpdateProgress: ObservableObject {
    @Published var title = ""
    @Published var fraction: Double?
    var downloading = false

    func downloaded(_ received: Int64, of total: Int64) {
        guard downloading, total > 0 else { return }
        title = UpdateProgressText.downloading(received, of: total)
        fraction = Double(min(received, total)) / Double(total)
    }
}

struct UpdateProgressView: View {
    @ObservedObject var progress: UpdateProgress
    let cancel: () -> Void

    var body: some View {
        // Same card as the update notice, so checking, downloading and installing read as one flow.
        HStack(alignment: .center, spacing: 12) {
            StashBadge(size: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(progress.title).font(Ink.bodyFont.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                }.tint(Ink.accent).accessibilityLabel(progress.title)
            }
            Button(L("Cancel", "取消"), action: cancel).keyboardShortcut(.cancelAction)
        }.padding(16).frame(width: 420).background(Ink.card)
    }
}

struct UpdateNoticeView: View {
    let title: String
    let detail: String
    let primary: String
    let install: () -> Void
    let later: () -> Void
    let skip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                StashBadge(size: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Ink.bodyFont.weight(.semibold))
                    Text(detail).font(Ink.detailFont).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button(L("Skip this version", "跳过此版本"), action: skip)
                Spacer()
                Button(L("Later", "稍后"), action: later).keyboardShortcut(.cancelAction)
                Button(primary, action: install).keyboardShortcut(.defaultAction).buttonStyle(Primary(height: 24))
            }
        }.padding(16).frame(width: 420).background(Ink.card)
            .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// General settings rows: automatic checks, the last successful check and the manual entry.
struct UpdateSettingsRows: View {
    @AppStorage(UpdateSettings.automaticKey) private var automatic = true
    @AppStorage(UpdateSettings.lastCheckedKey) private var lastChecked = 0.0

    var body: some View {
        Toggle(L("Check for updates automatically", "自动检查更新"), isOn: $automatic)
            .onChange(of: automatic) { _, enabled in if enabled { Updater.checkAutomatically() } }
        LabeledContent(L("Last checked", "上次检查")) {
            HStack(spacing: 12) {
                Text(lastChecked > 0 ? Date(timeIntervalSince1970: lastChecked).formatted(date: .abbreviated, time: .shortened)
                                     : L("Never", "从未检查")).foregroundStyle(Ink.muted)
                Button(L("Check now", "立即检查")) { Updater.check() }
            }
        }
    }
}

/// The automatic update notice. Esc chooses Later even without a focused button.
final class NoticePanel: FloatingPanel {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor
enum Updater {
    private static var checkTask: Task<Void, Never>?
    private static var automaticTask: Task<Void, Never>?
    private static var automaticGeneration: UUID?
    private static var progressPanel: NSPanel?
    private static let progress = UpdateProgress()
    private static var notice: NSPanel?
    private static var pendingNotice: UpdatePlan?
    private static var noticeRetry: Task<Void, Never>?
    private static var noticeTimeout: Task<Void, Never>?
    /// An untouched notice hides itself, like "Later". It shows again on a later daily check.
    static let noticeLifetime: Duration = .seconds(15)
    private static var timer: Timer?
    private static let settings = UpdateSettings(defaults: .standard)

    /// Start automatic checks: shortly after launch, then hourly ticks that check at most once a day.
    static func scheduleAutomaticChecks() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in Updater.checkAutomatically() }
        }
        timer.tolerance = 10 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task {
            try? await Task.sleep(for: .seconds(30))
            checkAutomatically()
        }
    }

    /// Quiet when up to date or offline. Only a successful check counts toward the daily limit.
    static func checkAutomatically() {
        guard settings.isDue(), checkTask == nil, automaticTask == nil, notice == nil, pendingNotice == nil else { return }
        let generation = UUID()
        automaticGeneration = generation
        automaticTask = Task {
            let session = UpdateClient().session()
            defer {
                session.invalidateAndCancel()
                if automaticGeneration == generation { automaticTask = nil }
            }
            guard let plan = try? await UpdatePlan.resolve(in: session), !Task.isCancelled else { return }
            settings.lastChecked = .now
            if settings.shouldAnnounce(plan) {
                pendingNotice = plan
                showNoticeWhenIdle()
            }
        }
    }

    static func check() {
        guard checkTask == nil else { progressPanel?.makeKeyAndOrderFront(nil); return }
        automaticTask?.cancel()
        automaticTask = nil
        automaticGeneration = nil
        dismissNotice()
        checkTask = Task {
            let session = UpdateClient().session()
            defer {
                session.invalidateAndCancel()
                closeProgress()
                checkTask = nil
            }
            showProgress(L("Checking GitHub…", "正在检查 GitHub…"))
            let plan: UpdatePlan
            do {
                plan = try await UpdatePlan.resolve(in: session)
                try Task.checkCancellation()
            } catch {
                hideProgress()
                if !Task.isCancelled { alert(L("Could not check GitHub. Try again later.", "无法检查 GitHub 更新，请稍后重试。")) }
                return
            }
            settings.lastChecked = .now
            hideProgress()
            switch plan {
            case .current(let installed):
                alert(L("Stash \(installed) is up to date.", "Stash \(installed) 已是最新版本。"))
            case .noStable:
                alert(L("No stable release is available yet.", "目前还没有稳定版。"))
            case .manual(let release, let reason):
                if alert(L("Stash \(release.version) is available.", "Stash \(release.version) 已发布。"), detail: reason,
                         accept: L("Open release page", "打开发布页")) {
                    NSWorkspace.shared.open(release.page)
                }
            case .install(let release, let trust):
                let installed = UpdateVersion.display
                let title = L("Update Stash \(installed) to \(release.version)?", "将 Stash \(installed) 更新至 \(release.version)？")
                guard alert(title, detail: L("Save your work and finish recording first. Stash will verify the download and restart.",
                                             "请先保存工作并结束录制。Stash 会验证下载的应用并重启。"),
                            accept: L("Download and restart", "下载并重启")) else { return }
                await perform(release, trust: trust, in: session)
            }
        }
    }

    private static func perform(_ release: UpdateRelease, trust: UpdateTrust, in session: URLSession) async {
        do {
            showProgress(L("Downloading Stash \(release.version)…", "正在下载 Stash \(release.version)…"), fraction: 0)
            let archive = try await UpdateClient.download(release, preview: trust.isPreview, in: session) { received, total in
                Task { @MainActor in Updater.progress.downloaded(received, of: total) }
            }
            defer { try? FileManager.default.removeItem(at: archive) }
            try Task.checkCancellation()
            showProgress(L("Verifying the download…", "正在验证下载内容…"))
            let candidate = try await Task.detached(priority: .userInitiated) {
                try UpdateInstaller.prepare(archive: archive, version: release.version, trust: trust)
            }.value
            hideProgress()
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
                return
            }
            settings.skipped = nil
            await install(candidate)
        } catch {
            hideProgress()
            guard !Task.isCancelled else { return }
            offerRelease(L("The update could not be downloaded or verified. Your installation is unchanged.",
                           "无法下载或验证更新，已保留当前版本。"), url: release.page)
        }
    }

    private static func install(_ candidate: URL) async {
        // Recheck after the download. A cancelled quit after swapping would
        // leave two copies running, each monitoring the same pasteboard.
        guard let app = NSApp.delegate as? App, app.canEndSession(forUpdate: true) else {
            try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
            return
        }
        let current = Bundle.main.bundleURL
        guard current.lastPathComponent == "Stash.app",
              (try? current.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              UpdateInstaller.swap(current, candidate) else {
            reveal(candidate)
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
                reveal(candidate)
            } else {
                alert(L("Could not restart Stash. The previous copy is in the folder shown.",
                        "无法重启 Stash。原版本已保留在所示目录。"))
                NSWorkspace.shared.activateFileViewerSelecting([candidate])
            }
        }
    }

    private static func reveal(_ candidate: URL) {
        alert(L("Quit Stash, then drag the verified app from Finder into Applications.",
                "请退出 Stash，然后将访达中已验证的应用拖到“应用程序”中。"))
        NSWorkspace.shared.activateFileViewerSelecting([candidate])
    }

    // MARK: - Automatic notice

    /// Wait until no capture interface is on screen, so the notice never interrupts or
    /// appears in a screenshot or recording.
    private static func showNoticeWhenIdle() {
        guard let plan = pendingNotice, let release = plan.release, notice == nil else { return }
        guard checkTask == nil else { pendingNotice = nil; return }
        if let app = NSApp.delegate as? App, app.capture.isBusy {
            guard noticeRetry == nil else { return }
            noticeRetry = Task {
                try? await Task.sleep(for: .seconds(30))
                noticeRetry = nil
                showNoticeWhenIdle()
            }
            return
        }
        let installed = UpdateVersion.display
        var detail = L("You have \(installed).", "当前版本为 \(installed)。")
        let primary: String
        switch plan {
        case .install:
            detail += " " + L("Stash will verify the download and restart.", "Stash 会验证下载的应用并重启。")
            primary = L("Install and restart", "安装并重启")
        case .manual(_, let reason):
            detail += " " + reason
            primary = L("Open release page", "打开发布页")
        case .current, .noStable:
            pendingNotice = nil
            return
        }
        let view = UpdateNoticeView(
            title: L("Stash \(release.version) is available", "Stash \(release.version) 已发布"),
            detail: detail, primary: primary,
            install: { acceptNotice(plan) },
            later: { dismissNotice() },
            skip: {
                settings.skipped = release.version
                dismissNotice()
            })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let panel = NoticePanel(view, size: size, radius: 14)
        panel.onCancel = { dismissNotice() }
        panel.sharingType = .none
        // Stay on the Space where it appeared, above normal windows, instead of following every Space.
        panel.collectionBehavior = [.fullScreenAuxiliary]
        let frame = FloatingPanel.screen
        panel.setFrameOrigin(CGPoint(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 16))
        panel.orderFrontRegardless()
        // Take the keyboard only when Stash is already in front. Otherwise a click makes it key, then Esc means Later.
        if NSApp.isActive { panel.makeKey() }
        notice = panel
        noticeTimeout = Task {
            // Keep it while the pointer rests on it.
            repeat {
                do { try await Task.sleep(for: noticeLifetime) } catch { return }
            } while panel.frame.contains(NSEvent.mouseLocation)
            if notice === panel { dismissNotice() }
        }
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: L("Stash \(release.version) is available", "Stash \(release.version) 已发布"),
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private static func acceptNotice(_ plan: UpdatePlan) {
        dismissNotice()
        switch plan {
        case .install(let release, let trust):
            guard checkTask == nil else { return }
            checkTask = Task {
                let session = UpdateClient().session()
                defer {
                    session.invalidateAndCancel()
                    closeProgress()
                    checkTask = nil
                }
                await perform(release, trust: trust, in: session)
            }
        case .manual(let release, _):
            NSWorkspace.shared.open(release.page)
        case .current, .noStable:
            break
        }
    }

    private static func dismissNotice() {
        noticeRetry?.cancel()
        noticeRetry = nil
        noticeTimeout?.cancel()
        noticeTimeout = nil
        pendingNotice = nil
        notice?.orderOut(nil)
        notice = nil
    }

    // MARK: - Progress and alerts

    private static func showProgress(_ title: String, fraction: Double? = nil) {
        progress.title = title
        progress.fraction = fraction
        progress.downloading = fraction != nil
        if let progressPanel {
            progressPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = L("Software Update", "软件更新")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: UpdateProgressView(progress: progress) { checkTask?.cancel() })
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        panel.center()
        progressPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private static func hideProgress() {
        progress.downloading = false
        progressPanel?.orderOut(nil)
    }

    private static func closeProgress() {
        progress.downloading = false
        progressPanel?.close()
        progressPanel = nil
    }

    private static func offerRelease(_ title: String, url: URL) {
        if alert(title, accept: L("Open GitHub Releases", "打开 GitHub 发布页")) { NSWorkspace.shared.open(url) }
    }

    @discardableResult private static func alert(_ title: String, detail: String = "", accept: String? = nil) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        if let accept {
            alert.addButton(withTitle: accept)
            alert.addButton(withTitle: L("Cancel", "取消"))
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
