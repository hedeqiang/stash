import Foundation
import Testing
import SwiftUI
@testable import StashShare

private let configuration = ShareConfiguration(enabled: true, endpoint: "https://storage.example.invalid", bucket: "demo")
private let keys = StorageKeys(access: "sample", secret: "test-only")

@Test func signatureMatchesPublicAWSExample() throws {
    // https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sigv4-query-string-auth.html
    let sample = StorageKeys(access: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/" + "bPxRfiCYEXAMPLEKEY")
    let signer = S3Signer(keys: sample, region: "us-east-1")
    let date = try #require(ISO8601DateFormatter().date(from: "2013-05-24T00:00:00Z"))
    let object = try #require(URL(string: "https://examplebucket.s3.amazonaws.com/test.txt"))
    let url = try signer.sign(object, method: "GET", date: date, duration: 86400)
    #expect(url.absoluteString.hasSuffix("X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404"))
}

@Test func newSharesArePrivateAndBounded() throws {
    #expect(!ShareConfiguration().enabled)
    let item = try S3Share(configuration: configuration, keys: keys, extension: "png", duration: 3600)
    let upload = try #require(item.upload.url)
    #expect(item.upload.httpMethod == "PUT")
    #expect(item.upload.value(forHTTPHeaderField: "Content-Type") == "image/png")
    #expect(item.upload.value(forHTTPHeaderField: "Cache-Control") == "private, no-store")
    #expect(upload.host == "storage.example.invalid")
    #expect(upload.path == item.download.path)
    #expect(upload.path.hasPrefix("/demo/stash/"))
    #expect(upload.query?.contains("X-Amz-Expires=900") == true)
    #expect(item.download.query?.contains("X-Amz-Expires=3600") == true)
    #expect(upload.query != item.download.query)
    #expect(!item.download.absoluteString.contains(keys.secret))
    #expect(throws: ShareFailure.expired) {
        try S3Share(configuration: configuration, keys: keys, extension: "png", duration: 604801)
    }
    #expect(throws: ShareFailure.invalidFile) {
        try S3Share(configuration: configuration, keys: keys, extension: "json", duration: 3600)
    }
}

@Test func linkTokenPointsToOneExpiringObject() throws {
    var config = configuration
    config.worker = "https://links.example.invalid"
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let share = try S3Share(configuration: config, keys: keys, extension: "mp4", duration: 3600, now: now)
    #expect(share.download.query == nil)
    #expect(share.download.host == "links.example.invalid")
    #expect(share.download.path.hasPrefix("/1800003600-"))
    #expect(share.upload.url?.lastPathComponent == share.download.lastPathComponent)
    #expect(share.download.lastPathComponent.count == 47)
}

@Test func changedEndpointCannotReuseKeys() throws {
    var config = configuration
    config.endpoint = "https://new.example.invalid"
    #expect(config.account != configuration.account)
    for origin in ["file:///tmp/x", "http://test.invalid", "https://invalid?apiKey=key", "https://user:pass@host", "https://host/path"] {
        config.endpoint = origin
        #expect(throws: ShareFailure.invalidDestination) { try config.validate() }
    }
    config = configuration
    config.bucket = "../escape"
    #expect(throws: ShareFailure.invalidDestination) { try config.validate() }
    config = configuration
    config.enabled = false
    #expect(throws: ShareFailure.invalidDestination) { try S3Share(configuration: config, keys: keys, extension: "png", duration: 60) }
}

private final class StubStorage: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let status = request.url?.pathExtension == "mp4" ? 403 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func onlySuccessfulUploadsReturnLinks() async throws {
    let directory = FileManager.default.temporaryDirectory
    let file = directory.appendingPathComponent(UUID().uuidString + ".png")
    try Data("synthetic".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let session = URLSessionConfiguration.ephemeral
    session.protocolClasses = [StubStorage.self]
    let picture = try S3Share(configuration: configuration, keys: keys, extension: "png", duration: 3600)
    #expect(try await picture.send(file: ShareFile(file), configuration: session) == picture.download)
    let video = file.deletingPathExtension().appendingPathExtension("mp4")
    try FileManager.default.copyItem(at: file, to: video)
    defer { try? FileManager.default.removeItem(at: video) }
    let movie = try S3Share(configuration: configuration, keys: keys, extension: "mp4", duration: 3600)
    await #expect(throws: ShareFailure.http(403)) { try await movie.send(file: ShareFile(video), configuration: session) }
}

@Test func storageOriginCanonicalizesTLSAndRejectsInvalidPorts() throws {
    let canonical = try configuration.origin("https://storage.example.invalid:443")
    #expect(canonical.host == "storage.example.invalid")
    #expect(canonical.port == nil)
    for value in ["https://storage.example.invalid:0", "https://storage.example.invalid:99999"] {
        #expect(throws: ShareFailure.invalidDestination) { try configuration.origin(value) }
    }
}

@Test func expiredAndRedirectedFilesNeverUpload() async throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    let real = folder.appendingPathComponent("real.mp4")
    let link = folder.appendingPathComponent("link.mp4")
    try Data("synthetic".utf8).write(to: real)
    try files.createSymbolicLink(at: link, withDestinationURL: real)
    let session = URLSessionConfiguration.ephemeral
    session.protocolClasses = [StubStorage.self]
    let expired = try S3Share(configuration: configuration, keys: keys, extension: "mp4", duration: 60, now: Date(timeIntervalSince1970: 1_600_000_000))
    await #expect(throws: ShareFailure.expired) { try await expired.send(file: ShareFile(real), configuration: session) }
    let current = try S3Share(configuration: configuration, keys: keys, extension: "mp4", duration: 3600)
    await #expect(throws: ShareFailure.invalidFile) { try await current.send(file: ShareFile(link), configuration: session) }
    let approved = try ShareFile(real)
    try Data("changed!!".utf8).write(to: real, options: .atomic)
    await #expect(throws: ShareFailure.changedFile) { try await current.send(file: approved, configuration: session) }
}

@MainActor
@Test func sharingToggleSavesImmediatelyOnlyForASavedDestination() throws {
    let suite = "Stash.ShareTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let empty = SharePreferences(defaults: defaults)
    #expect(try !empty.setEnabled(true))
    #expect(!empty.saved.enabled)
    var stored = configuration
    stored.enabled = false
    defaults.set(try JSONEncoder().encode(stored), forKey: "Stash.Share.Configuration.v1")
    let preferences = SharePreferences(defaults: defaults)
    #expect(try preferences.setEnabled(true))
    #expect(preferences.saved.enabled)
    #expect(SharePreferences(defaults: defaults).saved == configuration)
    try preferences.setEnabled(false)
    #expect(!SharePreferences(defaults: defaults).saved.enabled)
}

@MainActor @Test func shareProgressPreview() async throws {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: ShareProgress { Issue.record("Unexpected cancellation") })
    #expect(host.fittingSize == ShareProgress.size)
    guard let folder = ProcessInfo.processInfo.environment["STASH_SNAPSHOTS"], !folder.isEmpty else { return }
    let panel = NSPanel(contentRect: CGRect(origin: .zero, size: ShareProgress.size), styleMask: .borderless,
                        backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    defer { panel.contentView = nil; panel.close() }
    panel.contentView = host
    panel.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(60))
    host.layoutSubtreeIfNeeded()
    #expect(!panel.isVisible)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try #require(bitmap.representation(using: .png, properties: [:]))
        .write(to: directory.appendingPathComponent("ShareProgress.png"))
}
