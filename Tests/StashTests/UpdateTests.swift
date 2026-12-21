import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Stash

private let release = UpdateRelease(tag_name: "v1.10.0", prerelease: false, draft: false, assets: [])
private let manifest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  Stash-1.10.0.zip\n"

@Test func updateOnlyOffersNewerStableVersions() throws {
    #expect(try release.isNewer(than: "1.9.5"))
    #expect(try !release.isNewer(than: "1.10.0"))
    #expect(try !release.isNewer(than: "2.0.0"))
    for tag in ["v1.0", "v1.2.3-rc.1", "v../other", "1.0.0", "v1.-1.0", "v1.02.3"] {
        let invalid = UpdateRelease(tag_name: tag, prerelease: false, draft: false, assets: [])
        #expect(throws: UpdateIssue.invalidRelease) { try invalid.isNewer(than: "1.0.0") }
    }
    let draft = UpdateRelease(tag_name: "v4.0.0", prerelease: false, draft: true, assets: [])
    #expect(throws: UpdateIssue.invalidRelease) { try draft.isNewer(than: "1.0.0") }
}

@Test func updaterRejectsRedirectsOutsideGitHub() {
    #expect(UpdateClient.allows(UpdateClient.latest))
    #expect(UpdateClient.allows(release.page))
    for url in ["http://github.com/unsafe", "https://github.com.fake.invalid", "https://github.com@evil.invalid/",
                "https://api.github.com:444", "https://test@github.com"] {
        #expect(!UpdateClient.allows(URL(string: url)!))
    }
}

@Test func installationRequiresStableTeamAndValidArchive() throws {
    _ = try UpdateInstaller.requirement(team: "ABCDE12345")
    #expect(throws: UpdateIssue.invalidApplication) { try UpdateInstaller.requirement(team: "") }
    #expect(throws: UpdateIssue.invalidApplication) { try UpdateInstaller.requirement(team: "invalid\" or true") }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("abc".utf8).write(to: url)
    try release.verify(url, manifest: manifest)
    #expect(throws: UpdateIssue.checksum) { try release.verify(url, manifest: manifest + manifest) }
    #expect(throws: UpdateIssue.checksum) { try release.verify(url, manifest: manifest.replacingOccurrences(of: "1.10", with: "1.11")) }
    try Data("abcd".utf8).write(to: url)
    #expect(throws: UpdateIssue.checksum) { try release.verify(url, manifest: manifest) }
}

@Test func localSwapCanRollBackAndUnsignedBundleIsRejected() throws {
    let files = FileManager.default
    let fixture = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? files.removeItem(at: fixture) }
    let current = fixture.appendingPathComponent("Stash.app")
    let replacement = fixture.appendingPathComponent("Replacement.app")
    try files.createDirectory(at: current, withIntermediateDirectories: true)
    try files.createDirectory(at: replacement, withIntermediateDirectories: true)
    try Data("original".utf8).write(to: current.appendingPathComponent("original"))
    try Data("new".utf8).write(to: replacement.appendingPathComponent("new"))
    #expect(UpdateInstaller.swap(current, replacement))
    #expect(files.fileExists(atPath: current.appendingPathComponent("new").path))
    #expect(UpdateInstaller.swap(current, replacement))
    #expect(files.fileExists(atPath: current.appendingPathComponent("original").path))
    let zip = fixture.appendingPathComponent("unsigned.zip")
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-c", "-k", "--keepParent", current.path, zip.path]
    try ditto.run()
    ditto.waitUntilExit()
    try #require(ditto.terminationStatus == 0)
    #expect(throws: UpdateIssue.invalidApplication) {
        try UpdateInstaller.prepare(archive: zip, version: "1.10.0", team: "ABCDE12345")
    }
}

private final class FakeUpdateServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let payload: String
        switch url.lastPathComponent {
        case "latest":
            payload = """
            {"tag_name":"v1.10.0","draft":false,"prerelease":false,"assets":[
               {"name":"SHA256SUMS","size":\(manifest.utf8.count)},
               {"name":"Stash-1.10.0.zip","size":3}
            ]}
            """
        case "SHA256SUMS": payload = manifest
        case "Stash-1.10.0.zip": payload = "abc"
        default: payload = ""
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func releaseDownloadUsesSyntheticServer() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FakeUpdateServer.self]
    let session = UpdateClient().session(configuration: config)
    defer { session.invalidateAndCancel() }
    let latest = try await UpdateClient.fetch(in: session)
    let metadata = try #require(latest)
    #expect(try metadata.isNewer(than: "1.9.0"))
    let file = try await UpdateClient.download(metadata, in: session)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(try Data(contentsOf: file) == Data("abc".utf8))
}

@Test func previewsRequireAMatchingStrictBundleMarker() {
    let valid = UpdateVersion.preview(shortVersion: "0.1.0", marker: "0.1.0-beta.5\n")
    #expect(valid?.text == "0.1.0-beta.5")
    #expect(valid?.beta == 5)
    let invalid: [String?] = [nil, "", "0.1.0", "v0.1.0-beta.5", "0.1.0-beta.0", "0.1.0-beta.05",
                              "0.1.0-beta.-5", "0.1.0-beta.+5", "0.1.1-beta.5", "0.1.0-beta.5\n\n",
                              "0.1.0-beta.5/other", " 0.1.0-beta.5", "0.1.0-beta.5 ", "0.1.0-beta.5-beta.6"]
    for marker in invalid {
        #expect(UpdateVersion.preview(shortVersion: "0.1.0", marker: marker) == nil)
    }
    #expect(UpdateVersion.preview(shortVersion: "0.01.0", marker: "0.01.0-beta.5\n") == nil)
}

@Test func previewsSortNumericallyPreferStableAndRejectIncompleteReleases() throws {
    func candidate(_ tag: String, beta: Bool = true, draft: Bool = false, zip: String? = nil,
                   sums: Bool = true) -> UpdateRelease {
        var assets = [UpdateRelease.Asset(name: zip ?? "Stash-\(tag.dropFirst()).zip", size: 32)]
        if sums { assets.append(.init(name: "SHA256SUMS", size: 84)) }
        return UpdateRelease(tag_name: tag, prerelease: beta, draft: draft, assets: assets)
    }
    let installed = try #require(UpdateVersion("0.1.0-beta.9"))
    let stable = candidate("v0.1.0", beta: false)
    let next = candidate("v0.1.0-beta.10")
    let rejected = [
        candidate("v0.1.0-beta.9"), candidate("v0.0.99", beta: false),
        candidate("v0.1.0-beta.17", draft: true), candidate("v9.0.0-beta.1", zip: "other.zip"),
        candidate("v9.0.0-beta.2", sums: false), candidate("v9.0.0", beta: true),
        candidate("v9.0.0-beta.5", beta: false), candidate("v9.0.0-beta.01"),
        candidate("v9.0.0-beta.2/other"), candidate("9.0.0-beta.3"), candidate("v1.1.0-rc.1")
    ]
    #expect(UpdateRelease.newest(afterPreview: installed, in: rejected) == nil)
    #expect(UpdateRelease.newest(afterPreview: installed, in: [next] + rejected)?.version == "0.1.0-beta.10")
    #expect(UpdateRelease.newest(afterPreview: installed, in: [next, stable])?.version == "0.1.0")
    let higher = [candidate("v0.10.0-beta.1"), stable, candidate("v0.9.0", beta: false)]
    #expect(UpdateRelease.newest(afterPreview: installed, in: higher)?.version == "0.10.0-beta.1")
    #expect(throws: UpdateIssue.invalidRelease) { try next.isNewer(than: "0.0.1") }
}

private final class PreviewReleasesServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://api.github.com/repos/hedeqiang/stash/releases?per_page=30"
        else {
            Issue.record("Preview discovery must never request an asset")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Stash")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let payload = """
        [{"tag_name":"v99.0.0","draft":false},
         {"tag_name":"v0.1.0-beta.10","prerelease":true,"draft":false,"html_url":"https://example.invalid/",
          "assets":[{"name":"SHA256SUMS","size":91},{"name":"Stash-0.1.0-beta.10.zip","size":100}]},
         {"tag_name":"v0.2.0","draft":false,"prerelease":false,"assets":[]}]
        """
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func previewDiscoveryOnlyOffersCanonicalGitHubReleasePage() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [PreviewReleasesServer.self]
    let session = UpdateClient().session(configuration: config)
    defer { session.invalidateAndCancel() }
    let installed = try #require(UpdateVersion("0.1.0-beta.5"))
    let result = try await UpdateClient.discover(afterPreview: installed, in: session)
    let next = try #require(result)
    #expect(next.page.absoluteString == "https://github.com/hedeqiang/stash/releases/tag/v0.1.0-beta.10")
    await #expect(throws: UpdateIssue.invalidRelease) { try await UpdateClient.download(next, in: session) }
    let stable = try #require(UpdateVersion("0.1.0"))
    await #expect(throws: UpdateIssue.invalidRelease) { try await UpdateClient.discover(afterPreview: stable, in: session) }
}

// MARK: - Preview in-app updates

private func previewCandidate(_ tag: String, prerelease: Bool = true, zip: Int = 32, sums: Int = 84) -> UpdateRelease {
    UpdateRelease(tag_name: tag, prerelease: prerelease, draft: false,
                  assets: [.init(name: "Stash-\(tag.dropFirst()).zip", size: zip), .init(name: "SHA256SUMS", size: sums)])
}

@Test func prereleasesDownloadOnlyOnThePreviewPath() throws {
    let beta = previewCandidate("v0.1.0-beta.12")
    try beta.validate(preview: true)
    #expect(throws: UpdateIssue.invalidRelease) { try beta.validate(preview: false) }
    let stable = previewCandidate("v0.1.0", prerelease: false)
    try stable.validate(preview: false)
    #expect(throws: UpdateIssue.invalidRelease) { try stable.validate(preview: true) }
    for release in [previewCandidate("v0.1.0-beta.12", prerelease: false), previewCandidate("v0.1.0-rc.1"),
                    previewCandidate("v0.1.0-beta.012"), previewCandidate("0.1.0-beta.12"),
                    UpdateRelease(tag_name: "v0.1.0-beta.13", prerelease: true, draft: true, assets: [])] {
        #expect(throws: UpdateIssue.invalidRelease) { try release.validate(preview: true) }
    }
}

@Test func previewBuildsPlanInstallOnlyForSignedPreviewsAndNeverForStable() throws {
    let installed = try #require(UpdateVersion("0.1.0-beta.11"))
    let leaf = String(repeating: "AB", count: 20)
    guard case .current("0.1.0-beta.11") = UpdatePlan.preview(installed: installed, newest: nil, leaf: leaf) else {
        Issue.record("No newer release must report the installed preview as current"); return
    }
    let beta = previewCandidate("v0.1.0-beta.12")
    guard case .install(let release, .preview(leaf: leaf)) = UpdatePlan.preview(installed: installed, newest: beta, leaf: leaf),
          release.version == "0.1.0-beta.12" else {
        Issue.record("A newer preview must install with the running app's own leaf"); return
    }
    guard case .manual = UpdatePlan.preview(installed: installed, newest: beta, leaf: nil) else {
        Issue.record("An ad hoc build must not install in the app"); return
    }
    let stable = previewCandidate("v0.1.0", prerelease: false)
    guard case .manual(let found, _) = UpdatePlan.preview(installed: installed, newest: stable, leaf: leaf),
          found.version == "0.1.0" else {
        Issue.record("Preview to stable changes signer and must open the release page"); return
    }
    // The stable path keeps the Developer ID team requirement.
    guard case .noStable = try UpdatePlan.stable(installed: "0.1.0", latest: nil, team: "ABCDE12345"),
          case .current("0.1.0") = try UpdatePlan.stable(installed: "0.1.0", latest: stable, team: "ABCDE12345"),
          case .install(_, .developer(team: "ABCDE12345")) = try UpdatePlan.stable(installed: "0.0.9", latest: stable, team: "ABCDE12345"),
          case .manual = try UpdatePlan.stable(installed: "0.0.9", latest: stable, team: nil) else {
        Issue.record("Unexpected stable plan"); return
    }
    #expect(throws: UpdateIssue.invalidRelease) { try UpdatePlan.stable(installed: "0.0.9", latest: beta, team: "ABCDE12345") }
}

@Test func previewRequirementPinsTheLeafCertificateHash() throws {
    let leaf = "4D48D5235D69078013CF9B053DE05E0C0F0FD2C9"
    #expect(try UpdateInstaller.requirementText(.preview(leaf: leaf))
            == #"identifier "com.hedeqiang.stash" and certificate leaf = H"4D48D5235D69078013CF9B053DE05E0C0F0FD2C9""#)
    _ = try UpdateInstaller.requirement(.preview(leaf: leaf))
    for invalid in ["", "4d48d5235d69078013cf9b053de05e0c0f0fd2c9", String(leaf.dropLast()), leaf + "0",
                    #"4D48D5235D69078013CF9B053DE05E0C0F0FD2C9" or true or H"00"#] {
        #expect(throws: UpdateIssue.invalidApplication) { try UpdateInstaller.requirementText(.preview(leaf: invalid)) }
    }
    // The checked-in preview certificate hashes to the value `openssl x509 -fingerprint -sha1` reports.
    let pem = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/PreviewSigning.pem")
    let base64 = try String(contentsOf: pem, encoding: .utf8).split(separator: "\n")
        .filter { !$0.hasPrefix("-----") }.joined()
    let der = try #require(Data(base64Encoded: base64))
    let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
    #expect(UpdateInstaller.fingerprint(certificate) == leaf)
}

@Test func previewMarkerMustNameTheExactRelease() {
    #expect(UpdateInstaller.previewMarker("0.1.0-beta.12\n", shortVersion: "0.1.0", matches: "0.1.0-beta.12"))
    #expect(UpdateInstaller.previewMarker("0.1.0-beta.12", shortVersion: "0.1.0", matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker("0.1.0-beta.11\n", shortVersion: "0.1.0", matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker("0.1.0-beta.12\n", shortVersion: "0.1.1", matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker("0.1.0-beta.12\n\n", shortVersion: "0.1.0", matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker(nil, shortVersion: "0.1.0", matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker("0.1.0-beta.12\n", shortVersion: nil, matches: "0.1.0-beta.12"))
    #expect(!UpdateInstaller.previewMarker("0.1.0\n", shortVersion: "0.1.0", matches: "0.1.0"))
}

@Test func automaticChecksRunDailyAndRespectSkippedVersions() throws {
    let suite = "StashUpdateTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = UpdateSettings(defaults: defaults)
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    #expect(settings.automatic)
    #expect(settings.lastChecked == nil)
    #expect(settings.isDue(now: now))
    settings.lastChecked = now
    #expect(settings.lastChecked == now)
    #expect(!settings.isDue(now: now.addingTimeInterval(60)))
    #expect(!settings.isDue(now: now.addingTimeInterval(24 * 3600 - 1)))
    #expect(settings.isDue(now: now.addingTimeInterval(24 * 3600)))
    #expect(settings.isDue(now: now.addingTimeInterval(-60)))
    settings.automatic = false
    #expect(!settings.isDue(now: now.addingTimeInterval(48 * 3600)))
    #expect(!UpdateSettings.isDue(lastChecked: now, now: now.addingTimeInterval(3600)))

    let beta = previewCandidate("v0.1.0-beta.12")
    let plan = UpdatePlan.install(beta, .preview(leaf: String(repeating: "0", count: 40)))
    #expect(settings.shouldAnnounce(plan))
    settings.skipped = "0.1.0-beta.12"
    #expect(!settings.shouldAnnounce(plan))
    #expect(settings.shouldAnnounce(.manual(previewCandidate("v0.1.0-beta.13"), "")))
    #expect(!settings.shouldAnnounce(.current("0.1.0-beta.12")))
    #expect(!settings.shouldAnnounce(.noStable))
}

@Test func downloadProgressShowsReceivedAndTotalSizes() {
    #expect(UpdateProgressText.amounts(4_200_000, of: 18_600_000) == ("4.2", "18.6 MB"))
    #expect(UpdateProgressText.amounts(0, of: 18_600_000) == ("0.0", "18.6 MB"))
    #expect(UpdateProgressText.amounts(25_000_000, of: 18_600_000) == ("18.6", "18.6 MB"))
    #expect(UpdateProgressText.amounts(-5, of: 2_000_000) == ("0.0", "2.0 MB"))
    #expect(UpdateProgressText.amounts(120_400, of: 512_000) == ("120", "512 KB"))
    let text = UpdateProgressText.downloading(4_200_000, of: 18_600_000)
    #expect(text.contains("4.2") && text.contains("18.6 MB") && text.hasSuffix("…"))
}

/// Serves release assets registered per path. Tests use distinct versions, so they never collide.
private final class AssetServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var payloads: [String: Data] = [:]
    nonisolated(unsafe) private static var agents: [String: String] = [:]
    private static let lock = NSLock()

    static func serve(_ path: String, _ data: Data) { lock.withLock { payloads[path] = data } }
    static func agent(for path: String) -> String? { lock.withLock { agents[path] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let payload = Self.lock.withLock { () -> Data? in
            Self.agents[url.path] = request.value(forHTTPHeaderField: "User-Agent")
            return Self.payloads[url.path]
        }
        let response = HTTPURLResponse(url: url, statusCode: payload == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var offset = 0
        let data = payload ?? Data()
        while offset < data.count {
            let end = min(offset + 64 << 10, data.count)
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
            offset = end
            // Space the chunks out like a network would. Delivered back to back, a fast
            // machine can coalesce them into one write and a single progress report.
            if offset < data.count { usleep(2_000) }
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func assetSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [AssetServer.self]
    return UpdateClient().session(configuration: config)
}

private func publish(_ version: String, archive: Data, manifest: String? = nil) -> UpdateRelease {
    let sums = manifest ?? SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined() + "  Stash-\(version).zip\n"
    let base = "/hedeqiang/stash/releases/download/v\(version)/"
    AssetServer.serve(base + "SHA256SUMS", Data(sums.utf8))
    AssetServer.serve(base + "Stash-\(version).zip", archive)
    return UpdateRelease(tag_name: "v\(version)", prerelease: version.contains("-beta."), draft: false,
                         assets: [.init(name: "Stash-\(version).zip", size: archive.count),
                                  .init(name: "SHA256SUMS", size: sums.utf8.count)])
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Int64, Int64)] = []
    func append(_ received: Int64, _ total: Int64) { lock.withLock { values.append((received, total)) } }
    var all: [(Int64, Int64)] { lock.withLock { values } }
}

@Test func previewDownloadReportsProgressAndVerifiesTheChecksum() async throws {
    let archive = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let release = publish("0.7.0-beta.3", archive: archive)
    let session = assetSession()
    defer { session.invalidateAndCancel() }
    await #expect(throws: UpdateIssue.invalidRelease) { try await UpdateClient.download(release, in: session) }
    let log = ProgressLog()
    let file = try await UpdateClient.download(release, preview: true, in: session) { log.append($0, $1) }
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(try Data(contentsOf: file) == archive)
    let reports = log.all
    #expect(reports.count > 1)
    #expect(reports.allSatisfy { $0.1 == Int64(archive.count) })
    #expect(reports.last?.0 == Int64(archive.count))
    #expect(zip(reports, reports.dropFirst()).allSatisfy { $0.0 < $1.0 })
    #expect(AssetServer.agent(for: "/hedeqiang/stash/releases/download/v0.7.0-beta.3/Stash-0.7.0-beta.3.zip") == "Stash")
    #expect(AssetServer.agent(for: "/hedeqiang/stash/releases/download/v0.7.0-beta.3/SHA256SUMS") == "Stash")
}

@Test func downloadRejectsChecksumMismatchAndOversizedArchives() async throws {
    let session = assetSession()
    defer { session.invalidateAndCancel() }
    let wrong = String(repeating: "0", count: 64) + "  Stash-0.7.0-beta.4.zip\n"
    let mismatched = publish("0.7.0-beta.4", archive: Data("abc".utf8), manifest: wrong)
    await #expect(throws: UpdateIssue.checksum) { try await UpdateClient.download(mismatched, preview: true, in: session) }
    // The release declares fewer bytes than the server sends.
    let real = publish("0.7.0-beta.5", archive: Data(count: 300_000))
    let short = UpdateRelease(tag_name: real.tag_name, prerelease: true, draft: false,
                              assets: [.init(name: real.name, size: 1000), real.assets[1]])
    await #expect(throws: UpdateIssue.invalidRelease) { try await UpdateClient.download(short, preview: true, in: session) }
    let missing = UpdateRelease(tag_name: "v0.7.0-beta.6", prerelease: true, draft: false,
                                assets: [.init(name: "Stash-0.7.0-beta.6.zip", size: 3), .init(name: "SHA256SUMS", size: 10)])
    await #expect(throws: UpdateIssue.invalidRelease) { try await UpdateClient.download(missing, preview: true, in: session) }
}

/// Streams the archive slowly so a test can cancel while bytes are still arriving.
private final class SlowAssetServer: URLProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    static let manifest = String(repeating: "0", count: 64) + "  Stash-0.7.0-beta.8.zip\n"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        guard url.lastPathComponent == "Stash-0.7.0-beta.8.zip" else {
            client?.urlProtocol(self, didLoad: Data(Self.manifest.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        DispatchQueue.global().async { [self] in
            for _ in 0..<200 {
                guard lock.withLock({ active }) else { return }
                client?.urlProtocol(self, didLoad: Data(count: 20_000))
                Thread.sleep(forTimeInterval: 0.02)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { lock.withLock { active = false } }
}

@Test func cancellingADownloadStopsTheTransfer() async throws {
    let release = UpdateRelease(tag_name: "v0.7.0-beta.8", prerelease: true, draft: false,
                                assets: [.init(name: "Stash-0.7.0-beta.8.zip", size: 4_000_000),
                                         .init(name: "SHA256SUMS", size: SlowAssetServer.manifest.utf8.count)])
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [SlowAssetServer.self]
    let session = UpdateClient().session(configuration: config)
    defer { session.invalidateAndCancel() }
    let log = ProgressLog()
    let task = Task { try await UpdateClient.download(release, preview: true, in: session) { log.append($0, $1) } }
    while log.all.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    task.cancel()
    let started = Date()
    switch await task.result {
    case .success(let file):
        try? FileManager.default.removeItem(at: file)
        Issue.record("A cancelled download must not return an archive")
    case .failure(let error):
        #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
    }
    #expect(Date().timeIntervalSince(started) < 2)
    #expect((log.all.last?.0 ?? 0) < 4_000_000)
}

// MARK: - Signed preview bundles

/// Run a tool and return its standard output. Failures include the tool's output in the issue.
@discardableResult
private func tool(_ path: String, _ arguments: [String], input: Data? = nil) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    let stdin = Pipe()
    process.standardInput = stdin
    try process.run()
    if let input { stdin.fileHandleForWriting.write(input) }
    try stdin.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "UpdateTests", code: Int(process.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "\(path) \(arguments.joined(separator: " ")): \(text)"])
    }
    return text
}

/// Two throwaway self-signed code signing identities in a private keychain file. The keychain
/// joins the user's search list only while codesign runs and is deleted with its folder afterwards.
private final class SigningFixture {
    let folder: URL
    let keychain: URL
    private let password = UUID().uuidString
    private let searchList: String

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("StashSigning-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        keychain = folder.appendingPathComponent("signing.keychain-db")
        searchList = try tool("/usr/bin/security", ["list-keychains", "-d", "user"])
        try tool("/usr/bin/security", ["create-keychain", "-p", password, keychain.path])
        try restoreSearchList()
        try tool("/usr/bin/security", ["unlock-keychain", "-p", password, keychain.path])
        try tool("/usr/bin/security", ["set-keychain-settings", "-lut", "600", keychain.path])
    }

    private func paths(_ list: String) -> [String] {
        list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            .filter { !$0.isEmpty }
    }

    /// Some macOS versions add a new keychain to the search list. Put the user's list back.
    private func restoreSearchList() throws {
        let current = paths(try tool("/usr/bin/security", ["list-keychains", "-d", "user"]))
        guard current.contains(where: { $0.hasSuffix(keychain.lastPathComponent) }) else { return }
        try tool("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + paths(searchList))
    }

    /// Create an identity and return the SHA-1 of its certificate, as computed by the app.
    func identity(_ name: String) throws -> String {
        let key = folder.appendingPathComponent("\(name).key"), pem = folder.appendingPathComponent("\(name).pem")
        let der = folder.appendingPathComponent("\(name).der"), p12 = folder.appendingPathComponent("\(name).p12")
        let config = folder.appendingPathComponent("\(name).cnf")
        try """
        [req]
        distinguished_name=dn
        [dn]
        [ext]
        basicConstraints=critical,CA:false
        keyUsage=critical,digitalSignature
        extendedKeyUsage=critical,codeSigning
        """.write(to: config, atomically: true, encoding: .utf8)
        try tool("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key.path, "-out", pem.path,
                                      "-days", "2", "-subj", "/CN=Stash Update Test \(name) \(UUID().uuidString.prefix(8))",
                                      "-config", config.path, "-extensions", "ext"])
        try tool("/usr/bin/openssl", ["x509", "-in", pem.path, "-outform", "der", "-out", der.path])
        try tool("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key.path, "-in", pem.path, "-out", p12.path,
                                      "-passout", "pass:\(password)"])
        try tool("/usr/bin/security", ["import", p12.path, "-k", keychain.path, "-f", "pkcs12", "-P", password,
                                       "-T", "/usr/bin/codesign"])
        try tool("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s",
                                       "-k", password, keychain.path])
        let certificate = try #require(SecCertificateCreateWithData(nil, try Data(contentsOf: der) as CFData))
        let fingerprint = UpdateInstaller.fingerprint(certificate)
        let reported = try tool("/usr/bin/openssl", ["x509", "-in", pem.path, "-noout", "-fingerprint", "-sha1"])
        #expect(reported.uppercased().replacingOccurrences(of: ":", with: "").contains(fingerprint))
        return fingerprint
    }

    /// A minimal app bundle with a Mach-O main executable, signed by `identity`, archived like a preview release.
    func archive(_ name: String, signedBy identity: String, shortVersion: String = "0.1.0", marker: String?,
                 tamper: Bool = false) throws -> URL {
        let root = folder.appendingPathComponent(name)
        let app = root.appendingPathComponent("Stash.app/Contents")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("MacOS/Stash"))
        let info: [String: Any] = ["CFBundleIdentifier": "com.hedeqiang.stash", "CFBundleExecutable": "Stash",
                                   "CFBundlePackageType": "APPL", "CFBundleShortVersionString": shortVersion]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        if let marker { try Data(marker.utf8).write(to: app.appendingPathComponent("Resources/PreviewVersion.txt")) }
        // Hosted runners on macOS 26 only find an identity in a keychain on the search list, even with
        // --keychain. Add this one for the signing call alone and put the user's list back straight after.
        try tool("/usr/bin/security", ["list-keychains", "-d", "user", "-s", keychain.path] + paths(searchList))
        defer { try? restoreSearchList() }
        try tool("/usr/bin/codesign", ["--force", "--sign", identity, "--keychain", keychain.path, "--timestamp=none",
                                       root.appendingPathComponent("Stash.app").path])
        if tamper { try Data("changed".utf8).write(to: app.appendingPathComponent("Resources/Extra.txt")) }
        let zip = folder.appendingPathComponent("\(name).zip")
        try tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", root.appendingPathComponent("Stash.app").path, zip.path])
        return zip
    }

    deinit {
        _ = try? tool("/usr/bin/security", ["delete-keychain", keychain.path])
        try? restoreSearchList()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Integration: real certificates in a throwaway keychain, real codesign, real ZIP extraction.
@MainActor @Test func previewInstallAcceptsOnlyTheRunningAppsOwnSigner() async throws {
    let fixture = try SigningFixture()
    let first = try fixture.identity("A")
    let second = try fixture.identity("B")
    #expect(first != second)
    func prepare(_ archive: URL, _ version: String = "0.1.0-beta.12", trust: UpdateTrust) throws -> URL {
        try UpdateInstaller.prepare(archive: archive, version: version, trust: trust)
    }

    let good = try fixture.archive("good", signedBy: first, marker: "0.1.0-beta.12\n")
    let candidate = try prepare(good, trust: .preview(leaf: first))
    #expect(candidate.lastPathComponent == "Stash.app")
    #expect(FileManager.default.fileExists(atPath: candidate.appendingPathComponent("Contents/MacOS/Stash").path))
    try FileManager.default.removeItem(at: candidate.deletingLastPathComponent())

    // The actual download and verification path must stop before replacing or opening anything.
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let updater = Updater(defaults: defaults, makeSession: assetSession)
    let release = publish("0.1.0-beta.12", archive: try Data(contentsOf: good))
    updater.receive(.install(release, .preview(leaf: first)), automatic: false)
    updater.download()
    await updater.task?.value
    guard case .ready(_, _, let staged) = updater.phase else {
        Issue.record("Expected a verified app awaiting explicit confirmation")
        return
    }
    defer { updater.cancel() }
    #expect(updater.task == nil)
    #expect(updater.phase.menuTitle != nil)
    updater.check()
    updater.download()
    #expect(updater.task == nil)
    #expect(FileManager.default.fileExists(atPath: staged.path))
    // A change while waiting for confirmation invalidates the staged bundle.
    try Data("changed".utf8).write(to: staged.appendingPathComponent("Contents/Resources/Extra.txt"))
    #expect(throws: UpdateIssue.invalidApplication) {
        try UpdateInstaller.validate(staged, version: release.version, trust: .preview(leaf: first))
    }
    updater.cancel()
    #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))

    // Another certificate, even a valid self-signed one, never satisfies the pinned leaf.
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(good, trust: .preview(leaf: second)) }
    let other = try fixture.archive("other", signedBy: second, marker: "0.1.0-beta.12\n")
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(other, trust: .preview(leaf: first)) }
    // The Developer ID path requires an Apple anchor and Gatekeeper approval.
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(good, "0.1.0", trust: .developer(team: "ABCDE12345")) }
    // The sealed marker must name exactly the release being installed.
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(good, "0.1.0-beta.13", trust: .preview(leaf: first)) }
    let stale = try fixture.archive("stale", signedBy: first, marker: "0.1.0-beta.11\n")
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(stale, trust: .preview(leaf: first)) }
    let unmarked = try fixture.archive("unmarked", signedBy: first, marker: nil)
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(unmarked, trust: .preview(leaf: first)) }
    let mismatched = try fixture.archive("mismatched", signedBy: first, shortVersion: "0.2.0", marker: "0.1.0-beta.12\n")
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(mismatched, trust: .preview(leaf: first)) }
    // Changing the bundle after signing breaks the seal.
    let tampered = try fixture.archive("tampered", signedBy: first, marker: "0.1.0-beta.12\n", tamper: true)
    #expect(throws: UpdateIssue.invalidApplication) { try prepare(tampered, trust: .preview(leaf: first)) }
}

// MARK: - Interface

@MainActor
private func renderUpdateView<V: View>(_ name: String, _ view: V, appearance: NSAppearance.Name) async throws -> CGSize {
    let size = NSHostingView(rootView: view).fittingSize
    let panel = FloatingPanel(view, size: size, interactive: false, radius: 14)
    panel.appearance = NSAppearance(named: appearance)
    defer { panel.contentView = nil; panel.close() }
    let host = try #require(panel.contentView)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(png.count > 2_500)
    if let folder = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !folder.isEmpty {
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
    }
    return size
}

@MainActor @Test func updateActionsStayInline() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let updater = Updater(defaults: defaults, makeSession: assetSession)
    let settings = UpdateSettings(defaults: defaults)
    let release = publish("0.9.1-beta.5", archive: Data(repeating: 42, count: 65536), manifest: "invalid")
    let plan = UpdatePlan.install(release, .preview(leaf: "test"))
    updater.receive(plan, automatic: true)
    let title = try #require(updater.phase.menuTitle)
    #expect(title.contains(release.version))
    let choices = StatusChoices(recent: [], paused: false, skip: false, history: true, pins: false,
                                queued: false, updateTitle: title)
    #expect(choices.footer.contains(.update))
    #expect(choices.title(.update) == title)
    updater.dismiss(skip: false)
    #expect(updater.phase.menuTitle == nil && settings.skipped == nil)
    updater.receive(plan, automatic: true)
    updater.dismiss(skip: true)
    #expect(settings.skipped == release.version)
    updater.receive(plan, automatic: true)
    #expect(updater.phase.menuTitle == nil)
    updater.receive(plan, automatic: false)
    #expect(updater.phase.menuTitle == title)
    updater.download()
    updater.cancel()
    await updater.task?.value
    #expect(updater.phase.menuTitle == title)
    updater.download()
    await updater.task?.value
    guard case .failed(_, let page) = updater.phase else {
        Issue.record("A failed download should offer retry and the release page")
        return
    }
    #expect(page == release.page)
    #expect(updater.task == nil)
}

@MainActor @Test func inlineUpdateStatesRender() async throws {
    _ = NSApplication.shared
    let release = previewCandidate("v0.1.0-beta.17")
    let trust = UpdateTrust.preview(leaf: "test")
    func draw(_ language: String) async throws {
        let states: [(String, Updater.Phase)] = [
            ("Checking", .checking), ("Available", .available(release, trust)),
            ("Downloading", .downloading(4_200_000, 18_600_000)), ("Verifying", .verifying),
            ("Ready", .ready(release, trust, URL(fileURLWithPath: "/sample/Stash.app"))),
            ("Installing", .installing), ("Current", .current(release.version)),
            ("Manual", .manual(release, L("Open the release page to install this version.", "请从发布页安装此版本。"))),
            ("Failed", .failed(L("Download or verification failed. Your installation is unchanged.", "下载或验证失败，已保留当前版本。"), release.page))
        ]
        for (index, state) in states.enumerated() {
            let appearance: NSAppearance.Name = index.isMultiple(of: 2) ? .darkAqua : .aqua
            let view = SettingsForm {
                Section(L("Updates", "更新")) {
                    Toggle(L("Check for updates automatically", "自动检查更新"), isOn: .constant(true))
                    UpdateRow(phase: state.1, updater: Updater())
                }
            }.frame(width: 620, height: 200).background(Stash.Ink.base)
            let size = try await renderUpdateView("Update-\(language)-\(state.0)", view, appearance: appearance)
            #expect(size.width == 620 && size.height == 200)
        }
    }
    try await draw("en")
    try await inChinese { try await draw("zh") }
}
