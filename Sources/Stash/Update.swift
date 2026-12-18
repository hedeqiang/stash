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
final class UpdateClient: NSObject, URLSessionTaskDelegate {
    static let releases = URL(string: "https://github.com/hedeqiang/stash/releases")!
    static let latest = URL(string: "https://api.github.com/repos/hedeqiang/stash/releases/latest")!
    static let recent = URL(string: "https://api.github.com/repos/hedeqiang/stash/releases?per_page=30")!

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
        var request = URLRequest(url: url)
        request.setValue("Stash", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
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

    static func download(_ release: UpdateRelease, in session: URLSession) async throws -> URL {
        guard try release.isNewer(than: "0.0.0") else { throw UpdateIssue.invalidRelease }
        let expected = try release.size(of: release.name, maximum: 512 << 20)
        let length = try release.size(of: "SHA256SUMS", maximum: 4096)
        let base = releases.appendingPathComponent("download/\(release.tag_name)")
        let (data, status) = try await session.data(from: base.appendingPathComponent("SHA256SUMS"))
        guard (status as? HTTPURLResponse)?.statusCode == 200, data.count == length,
              let checksum = String(data: data, encoding: .utf8) else { throw UpdateIssue.invalidRelease }
        let (url, response) = try await session.download(from: base.appendingPathComponent(release.name))
        do {
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == expected else {
                throw UpdateIssue.invalidRelease
            }
            try release.verify(url, manifest: checksum)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}

enum UpdateInstaller {
    static let identifier = "com.hedeqiang.stash"

    /// Obtain the trust anchor from the running process, never from release metadata.
    static func team() -> String? {
        var code: SecCode?
        var installed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &installed) == errSecSuccess, let installed,
              SecCodeCopySigningInformation(installed, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], info[kSecCodeInfoIdentifier as String] as? String == identifier
        else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func requirement(team: String) throws -> SecRequirement {
        guard team.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil else {
            throw UpdateIssue.invalidApplication
        }
        let expression = """
        anchor apple generic and identifier "\(identifier)" and certificate leaf[subject.OU] = "\(team)"
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw UpdateIssue.invalidApplication }
        return requirement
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
            let trust = try requirement(team: team)
            guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, trust) == errSecSuccess,
                  let bundle = Bundle(url: candidate), bundle.bundleIdentifier == identifier,
                  bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version
            else { throw UpdateIssue.invalidApplication }
            try run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])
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

@MainActor
enum Updater {
    private static var checkTask: Task<Void, Never>?
    private static var progress: NSPanel?

    static func check() {
        guard checkTask == nil else { progress?.makeKeyAndOrderFront(nil); return }
        checkTask = Task {
            let session = UpdateClient().session()
            defer {
                session.invalidateAndCancel()
                progress?.close()
                progress = nil
                checkTask = nil
            }
            showProgress(L("Checking GitHub…", "正在检查 GitHub…"))
            if let preview = UpdateVersion.installedPreview {
                // Preview builds never enter the stable download or installation flow.
                await checkPreview(preview, in: session)
                return
            }
            do {
                let release = try await UpdateClient.fetch(in: session)
                try Task.checkCancellation()
                progress?.orderOut(nil)
                guard let release else {
                    alert(L("No stable release is available yet.", "目前还没有稳定版。"))
                    return
                }
                let installed = UpdateVersion.shortVersion ?? ""
                guard try release.isNewer(than: installed) else {
                    alert(L("Stash \(installed) is up to date.", "Stash \(installed) 已是最新版本。"))
                    return
                }
                guard let team = UpdateInstaller.team() else {
                    offerRelease(L("This build lacks a signing team. Install the signed release manually.",
                                   "当前构建缺少签名团队信息，请手动安装签名版。"), url: release.page)
                    return
                }
                let title = L("Update Stash \(installed) to \(release.version)?", "将 Stash \(installed) 更新至 \(release.version)？")
                guard alert(title, detail: L("Save your work and finish recording first. Stash will verify the download and restart.",
                                             "请先保存工作并结束录制。Stash 会验证下载的应用并重启。"),
                            accept: L("Download and restart", "下载并重启")) else { return }
                showProgress(L("Downloading and verifying…", "正在下载并验证…"))
                let archive = try await UpdateClient.download(release, in: session)
                defer { try? FileManager.default.removeItem(at: archive) }
                try Task.checkCancellation()
                let candidate = try await Task.detached(priority: .userInitiated) {
                    try UpdateInstaller.prepare(archive: archive, version: release.version, team: team)
                }.value
                progress?.orderOut(nil)
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: candidate.deletingLastPathComponent())
                    return
                }
                await install(candidate)
            } catch {
                progress?.orderOut(nil)
                guard !Task.isCancelled else { return }
                offerRelease(L("The update could not be downloaded or verified. Your installation is unchanged.",
                               "无法下载或验证更新，已保留当前版本。"), url: UpdateClient.releases)
            }
        }
    }

    private static func checkPreview(_ installed: UpdateVersion, in session: URLSession) async {
        do {
            let release = try await UpdateClient.discover(afterPreview: installed, in: session)
            try Task.checkCancellation()
            progress?.orderOut(nil)
            guard let release else {
                alert(L("No newer release was found for Stash \(installed.text).",
                        "未找到比 Stash \(installed.text) 更新的版本。"))
                return
            }
            let title = L("Stash \(release.version) is available.", "Stash \(release.version) 已发布。")
            let detail = L("You’re using \(installed.text). Open GitHub to review the release and install it manually?",
                           "当前版本为 \(installed.text)。要打开 GitHub 发布页查看详情并手动安装吗？")
            if alert(title, detail: detail, accept: L("Open release page", "打开发布页")) {
                NSWorkspace.shared.open(release.page)
            }
        } catch {
            progress?.orderOut(nil)
            if !Task.isCancelled { alert(L("Could not check GitHub. Try again later.", "无法检查 GitHub 更新，请稍后重试。")) }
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

    private static func showProgress(_ title: String) {
        let panel = progress ?? NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = L("Software Update", "软件更新")
        panel.contentView = NSHostingView(rootView: HStack {
            ProgressView().controlSize(.small)
            Text(title)
            Spacer()
            Button(L("Cancel", "取消")) { checkTask?.cancel() }
        }.padding(18).frame(width: 370, height: 72))
        panel.setContentSize(NSSize(width: 370, height: 72))
        panel.center()
        progress = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private static func offerRelease(_ title: String, url: URL) {
        if alert(title, accept: L("Open GitHub Releases", "打开 GitHub 发布页")) { NSWorkspace.shared.open(url) }
    }

    @discardableResult private static func alert(_ title: String, detail: String = "", accept: String? = nil) -> Bool {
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
