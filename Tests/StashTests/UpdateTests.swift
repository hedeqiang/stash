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
