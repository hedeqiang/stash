import Foundation
import Testing
@testable import StashSync

private actor MemoryCloud: SyncService {
    var account = "test-account"
    var log = [RemoteChange]()
    var expireCursor = false
    var race: SyncItem?
    var records = [String: RemoteChange]()
    var writeCount: Int { log.count }
    func expire() { expireCursor = true }
    func switchAccount() { account = "another-account" }
    func interrupt(with item: SyncItem) { race = item }
    func connect(previousAccount: String?) async throws -> String { account }

    func changes(after cursor: Data?, known: [String: Data], staging: URL) async throws -> ChangePage {
        if expireCursor, cursor != nil {
            expireCursor = false
            throw SyncError.staleCursor
        }
        let start = cursor.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        let end = min(log.count, start + 2)
        let delta = log[start..<end].filter { remote in
            let name = remote.key.name
            return records[name]?.revision == remote.revision && known[name] != remote.revision
        }
        return ChangePage(cursor: Data(String(end).utf8), changes: Array(delta), more: end < log.count)
    }

    func save(_ batch: [PendingWrite], staging: URL) async throws -> [String: Data] {
        if let race {
            self.race = nil
            _ = append(race.key, race)
        }
        for write in batch where records[write.key.name]?.revision != write.expected { throw SyncError.conflict }
        var versions = [String: Data]()
        for write in batch { versions[write.key.name] = append(write.key, write.item) }
        return versions
    }

    private func append(_ key: SyncKey, _ item: SyncItem?) -> Data {
        let revision = Data(String(log.count + 1).utf8)
        let change = RemoteChange(key: key, revision: revision, item: item)
        log.append(change)
        records[key.name] = change
        return revision
    }
}

@MainActor
private final class Mac {
    let directory: URL
    let cloud: MemoryCloud
    var items = [UUID: SyncItem]()
    var applications = 0
    var failApply = false

    init(_ cloud: MemoryCloud) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        self.cloud = cloud
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func put(_ id: UUID, _ value: String, kind: SyncKind = .entry) {
        items[id] = SyncItem(id: id, kind: kind, data: Data(value.utf8))
    }

    func read(_ id: UUID) -> String? { items[id].map { String(decoding: $0.data, as: UTF8.self) } }

    @discardableResult
    func sync() async throws -> Int {
        // Recreate the engine every time to verify cursors and locks survive restarts.
        let engine = ShelfSync(directory: directory, service: cloud)
        return try await engine.synchronize(snapshot: { Array(self.items.values) }, apply: { change in
            if self.failApply { throw SyncError.invalid }
            self.applications += 1
            switch change {
            case .put(let item): self.items[item.id] = item
            case .remove(_, let id): self.items.removeValue(forKey: id)
            }
        })
    }
}

@MainActor
@Test func twoDevicesIncrementalSyncAndDeletes() async throws {
    let service = MemoryCloud(), board = UUID(), id = UUID()
    let a = Mac(service), b = Mac(service)
    a.put(board, "Board", kind: .board)
    a.put(id, "Note")
    for index in 1...5 { a.put(UUID(), String(index)) }
    let written = try await a.sync()
    #expect(written == 7)
    try await b.sync()
    #expect(b.read(board) == "Board")
    #expect(b.items.count == 7)
    #expect(b.applications == 7)
    let unchanged = try await b.sync()
    #expect(unchanged == 0)
    b.put(id, "Update")
    b.items.removeValue(forKey: board)
    try await b.sync()
    try await a.sync()
    #expect(a.read(id) == "Update")
    #expect(a.items[board] == nil)
    #expect(a.applications == 2)
    await service.expire()
    try await a.sync()
    #expect(a.applications == 2)
    #expect(await service.writeCount == 9)
}

@MainActor
@Test func removalBeatsOfflineUpdate() async throws {
    let service = MemoryCloud(), first = UUID(), second = UUID()
    let a = Mac(service), b = Mac(service)
    a.put(first, "A")
    a.put(second, "B")
    try await a.sync()
    try await b.sync()
    a.items.removeValue(forKey: first)
    a.put(second, "Offline update")
    b.items.removeValue(forKey: second)
    b.put(first, "Updated first")
    try await b.sync()
    try await a.sync()
    try await b.sync()
    #expect(a.items.isEmpty)
    #expect(b.items.isEmpty)
}

@MainActor
@Test func concurrentWriterAndFailedApplyAreRetried() async throws {
    let service = MemoryCloud(), id = UUID()
    let a = Mac(service), b = Mac(service)
    a.put(id, "A")
    try await a.sync()
    b.failApply = true
    do { try await b.sync(); Issue.record("Apply failure was swallowed") }
    catch SyncError.invalid {}
    b.failApply = false
    try await b.sync()
    #expect(b.read(id) == "A")
    b.put(id, "Local")
    await service.interrupt(with: SyncItem(id: id, kind: .entry, data: Data("Concurrent".utf8)))
    try await b.sync()
    #expect(b.read(id) == "Concurrent")
    await service.switchAccount()
    do { try await b.sync(); Issue.record("Switched accounts without confirmation") }
    catch SyncError.accountChanged {}
}

@Test func multiPartAssetRoundTripAndCorruption() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let payload = Data(repeating: 19, count: 1_250_500)
    let metadata = Data(repeating: 25, count: 200_001)
    let movie = root.appendingPathComponent("clip.mp4")
    try payload.write(to: movie)
    let item = SyncItem(id: UUID(), kind: .entry, data: metadata, files: ["clip.mp4": movie])
    let pack = try AssetPack.pack(item, at: root, chunkSize: 128_000)
    #expect(pack.urls.count == 12)
    let decoded = try pack.unpack(item.key, at: root)
    #expect(decoded.data == metadata)
    let url = try #require(decoded.files["clip.mp4"])
    #expect(try Data(contentsOf: url) == payload)
    try Data([1, 2, 3]).write(to: pack.urls[0])
    #expect(throws: SyncError.self) { try pack.unpack(item.key, at: root) }
    let bad = SyncItem(id: UUID(), kind: .entry, data: metadata, files: ["../outside": movie])
    #expect(throws: SyncError.self) { try AssetPack.pack(bad, at: root) }
}

@Test func unsignedBuildStopsBeforeCloudKit() async throws {
    let privateCloud = PrivateCloud(containerIdentifier: "iCloud.invalid.stash.synthetic-test")
    do {
        _ = try await privateCloud.connect(previousAccount: nil)
        Issue.record("Invalid container accepted")
    } catch SyncError.entitlement {}
}
