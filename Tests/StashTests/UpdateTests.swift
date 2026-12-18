import Foundation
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
